#!/usr/bin/env bash
# Cut a hotshot release from the CHANGELOG and bump the Homebrew tap.
#
# The release trigger is the merge of a release-notes PR: entries move from
# [Unreleased] into a new `## [X.Y.Z] - YYYY-MM-DD` section and the compare
# links at the bottom of the file are updated. This script turns that merged
# section into the artifacts users install, so a release no longer depends on
# someone noticing the lag and tagging by hand (issue #405):
#
#   cut  tag vX.Y.Z at the commit that introduced the section (not HEAD, so
#        fixes merged after the release-notes PR stay out of the release),
#        push the tag (retrying through the Git Data API when GitHub
#        refuses the App token's tag push over the workflows restriction),
#        and publish the GitHub Release with the section text as its notes.
#   tap  open the Formula/hotshot.rb bump PR on the Homebrew tap, following
#        the hand-maintained-formula checklist in the tap's Formula/README.md
#        (pin the new tag's tarball url and sha256). The tap's own CI then
#        builds and audits the formula on the PR.
#
# Both commands are idempotent: an existing tag, release, pinned formula or
# open PR makes them succeed without changing anything, so re-running the
# workflow after any CHANGELOG-touching merge is safe. One deliberate
# exception: on a release that already exists, `cut` replaces a body that is
# still the generated "What's Changed" notes with the CHANGELOG section (see
# repair_generated_notes below) — on any published release, not only the
# newest.
#
# `tap` needs a credential for the tap repository (the hotshot GITHUB_TOKEN
# cannot write cross-repo), one of:
#   HOTSHOT_TAP_DEPLOY_KEY  the private half of a write deploy key on the tap.
#        `tap` pushes the bump branch over SSH and stops there: a deploy key
#        cannot call the API, so the tap's hotshot-bump.yml workflow opens
#        the PR for the pushed branch. This is what release.yml uses.
#   HOTSHOT_TAP_TOKEN       a token that can push branches and open PRs on
#        the tap; `tap` then opens the PR itself. Wins when both are set.
# Without either the command skips with a notice, and the tap's weekly
# upstream check files its tracking issue as before.
#
# Environment overrides (set by .github/workflows/release.yml and by
# scripts/tests/release.test.sh):
#   HOTSHOT_REPO        repository for releases and PRs
#   HOTSHOT_TAP_REPO    tap repository for the bump PR
#   HOTSHOT_TAP_REMOTE  git remote to clone the tap from (tests use a path)
#   HOTSHOT_TAP_TOKEN   token for tap writes (see above)
#   HOTSHOT_TAP_DEPLOY_KEY   private deploy key for tap pushes (see above)
#   HOTSHOT_TAP_PUSH_REMOTE  where the deploy key pushes (tests use a path)
#   HOTSHOT_GIT_NAME    tagger/committer identity for the automation
#   HOTSHOT_GIT_EMAIL
#   GITHUB_OUTPUT       when set (GitHub Actions), `cut` appends tag=vX.Y.Z
#                       after publishing a release, so the workflow can call
#                       release-windows.yml for that tag
#
# Usage: scripts/release.sh <cut|tap>
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
CHANGELOG="CHANGELOG.md"
REPO="${HOTSHOT_REPO:-hivecommons/hotshot}"
TAP_REPO="${HOTSHOT_TAP_REPO:-hivecommons/homebrew-hive}"
TAP_REMOTE="${HOTSHOT_TAP_REMOTE:-https://github.com/${TAP_REPO}.git}"
TAP_PUSH_REMOTE="${HOTSHOT_TAP_PUSH_REMOTE:-git@github.com:${TAP_REPO}.git}"
# github.com's published Ed25519 host key
# (https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints),
# pinned so the deploy-key push never trusts a host key on first use.
GITHUB_HOST_KEY="github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
TARBALL_URL_BASE="https://github.com/${REPO}/archive/refs/tags"
GIT_NAME="${HOTSHOT_GIT_NAME:-github-actions[bot]}"
GIT_EMAIL="${HOTSHOT_GIT_EMAIL:-41898282+github-actions[bot]@users.noreply.github.com}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Prints the X.Y.Z of the newest released section. [Unreleased] never matches
# (its heading carries no date), and the anchored pattern rejects a malformed
# version heading, which bad_headings below then fails on instead of letting
# it silently never release.
newest_version() {
    sed -nE 's/^## \[([0-9]+\.[0-9]+\.[0-9]+)\] - [0-9]{4}-[0-9]{2}-[0-9]{2}[[:space:]]*$/\1/p' "$CHANGELOG" | head -1
}

# Prints version-like headings that are not `## [X.Y.Z] - YYYY-MM-DD`; a
# heading like `## [0.3.0]` (date missing) would otherwise be skipped by
# newest_version forever and the release would never be cut.
bad_headings() {
    grep -nE '^## \[[0-9]' "$CHANGELOG" | grep -vE ':[[:space:]]*## \[[0-9]+\.[0-9]+\.[0-9]+\] - [0-9]{4}-[0-9]{2}-[0-9]{2}[[:space:]]*$' || true
}

# Prints the body of the `## [<version>] - <date>` section: everything from
# its heading to the next `## ` heading, without the heading itself.
section_body() { # $1 = version
    awk -v want="## [$1] - " 'index($0, want) == 1 { in_section = 1; next } in_section && /^## / { exit } in_section { print }' "$CHANGELOG"
}

require_released_section() {
    local bad
    bad="$(bad_headings)"
    if [ -n "$bad" ]; then
        echo "FAIL: malformed version heading in $CHANGELOG (expected '## [X.Y.Z] - YYYY-MM-DD'):" >&2
        printf '%s\n' "$bad" >&2
        exit 1
    fi
    if [ -z "$(newest_version)" ]; then
        echo "no released section in $CHANGELOG; nothing to do"
        return 1
    fi
    return 0
}

# Publish the release tag on origin: git push first, then, when GitHub
# refuses the push with the App-token workflows restriction, the Git Data
# API as a fallback. The default GITHUB_TOKEN is a GitHub App installation
# token, and GitHub refuses a tag push by one whenever the tagged commit's
# .github/workflows/ tree differs from any branch tip ("refusing to allow a
# GitHub App to create or update workflow ... without workflows
# permission") — a permission GITHUB_TOKEN can never hold. That is not an
# exotic case here: the tag deliberately lands on the release-notes commit,
# not HEAD, so any workflow change merged after the notes (the automation's
# own introducing PR, for instance) leaves the trees different and the push
# refused. The API creates the same annotated tag object and ref without
# going through the git receive path that applies the check.
push_tag() { # $1 = tag, $2 = commit sha, $3 = version
    local push_err="$WORK/push.err" tag_obj
    if git push origin "refs/tags/$1" 2>"$push_err"; then
        return 0
    fi
    cat "$push_err" >&2
    # One '.' on each side of "workflows": GitHub quotes the permission
    # name in backticks; a plain grep dot keeps the match working if the
    # quoting ever changes.
    if ! grep -q 'without .workflows. permission' "$push_err"; then
        return 1
    fi
    echo "push of $1 refused (the App token cannot push a tag whose workflow files differ from a branch tip); retrying through the Git Data API" >&2
    tag_obj="$(gh api "repos/$REPO/git/tags" -f tag="$1" -f message="hotshot $3" -f object="$2" -f type=commit --jq .sha)" || return 1
    gh api "repos/$REPO/git/refs" -f ref="refs/tags/$1" -f sha="$tag_obj" || return 1
}

# A release created by the Windows MSI job's `gh release create --generate-notes`
# fallback (it wins the race when the tag is pushed by hand before `cut` runs)
# carries the generated "What's Changed" PR list instead of the CHANGELOG
# section. Replace such a body with the section text; a body that is not
# generated (a person edited it, or it already matches) is left alone. Both
# the "What's Changed" heading and the "**Full Changelog**" compare link that
# `--generate-notes` always appends are required, so a curated body that
# merely starts with the heading is not clobbered.
repair_generated_notes() { # $1 = tag, $2 = version
    local body
    if ! body="$(gh release view "$1" --repo "$REPO" --json body --jq .body 2>/dev/null)"; then
        echo "WARN: could not read the $1 release body; leaving its notes alone (runbooks/release-rollback.md, When a release did not cut)" >&2
        return 0
    fi
    case "$body" in
        "## What's Changed"*) ;;
        *) return 0 ;;
    esac
    case "$body" in
        *"**Full Changelog**"*) ;;
        *) return 0 ;;
    esac
    section_body "$2" >"$WORK/repair-notes.md"
    if [ ! -s "$WORK/repair-notes.md" ]; then
        echo "WARN: $1 has generated release notes but $CHANGELOG has no '## [$2]' section to repair them from; leaving its notes alone" >&2
        return 0
    fi
    if ! gh release edit "$1" --repo "$REPO" --notes-file "$WORK/repair-notes.md"; then
        echo "WARN: $1 has generated release notes and the repair failed; run 'gh release edit $1 --repo $REPO --notes-file <CHANGELOG section>' (runbooks/release-rollback.md, When a release did not cut)" >&2
        return 0
    fi
    echo "replaced the generated release notes of $1 with its CHANGELOG section"
}

# The repair must reach every published release, not only the newest one:
# v0.3.0's body stayed generated precisely because the MSI job won its race
# and every later `cut` inspected only the then-newest version (issue #516).
# Walking the release list makes a re-run of `cut` self-healing for any
# release the race stranded, whenever it happened.
repair_all_generated_notes() {
    local tags tag version
    if ! tags="$(gh release list --repo "$REPO" --json tagName --jq '.[].tagName' 2>/dev/null)"; then
        echo "WARN: could not list the releases of $REPO; generated release notes, if any, were left alone (runbooks/release-rollback.md, When a release did not cut)" >&2
        return 0
    fi
    while IFS= read -r tag; do
        case "$tag" in
            # Only vX.Y.Z tags can have a CHANGELOG section to repair from.
            v[0-9]*.[0-9]*.[0-9]*) version="${tag#v}" ;;
            *) continue ;;
        esac
        repair_generated_notes "$tag" "$version"
    done <<<"$tags"
}

cmd_cut() {
    local version tag sha notes="$WORK/notes.md"
    require_released_section || return 0
    version="$(newest_version)"
    tag="v$version"
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
        if gh release view "$tag" --repo "$REPO" >/dev/null 2>&1; then
            echo "$tag is already tagged and released; nothing to cut"
            repair_all_generated_notes
            return 0
        fi
        # An earlier run pushed the tag but failed to publish the release:
        # repair it instead of reporting success with no release.
        sha="$(git rev-parse "$tag^{commit}")"
        section_body "$version" >"$notes"
        echo "$tag is tagged but has no GitHub Release; publishing it"
    else
        # Tag the commit that introduced the section, not HEAD: fixes merged
        # after the release-notes PR belong to the next release.
        sha="$(git log -1 --format=%H -S "## [$version]" -- "$CHANGELOG")"
        if [ -z "$sha" ]; then
            echo "FAIL: no commit in history introduced '## [$version]' in $CHANGELOG" >&2
            exit 1
        fi
        section_body "$version" >"$notes"
        git -c user.name="$GIT_NAME" -c user.email="$GIT_EMAIL" tag -a "$tag" -m "hotshot $version" "$sha"
        if ! push_tag "$tag" "$sha" "$version"; then
            echo "FAIL: could not publish the $tag tag from CI (see the push error above)" >&2
            echo "Cut the release by hand instead (runbooks/release-rollback.md, When a release did not cut):" >&2
            echo "  git checkout main && git pull" >&2
            echo "  git tag -s $tag -m 'hotshot $version' $sha && git push origin $tag" >&2
            echo "The tag push starts only the Windows MSI and macOS app builds, not this workflow, so right away also run:" >&2
            echo "  bash scripts/release.sh cut   # publishes the GitHub Release with the CHANGELOG notes, before the MSI job creates it with generated ones" >&2
            echo "  bash scripts/release.sh tap   # opens the Homebrew bump PR; needs HOTSHOT_TAP_TOKEN exported (write access to $TAP_REPO)" >&2
            exit 1
        fi
        if gh release view "$tag" --repo "$REPO" >/dev/null 2>&1; then
            # The MSI job won the race and created the release with generated
            # notes; repair them instead of keeping them.
            echo "GitHub Release for $tag already exists; repairing its notes if they are generated"
            repair_generated_notes "$tag" "$version"
            return 0
        fi
    fi
    gh release create "$tag" --repo "$REPO" --title "$tag" --verify-tag --notes-file "$notes"
    echo "released $tag at ${sha:0:10} with the CHANGELOG section as notes"
    # Hand the new tag to the workflow so it can build the Windows MSI: a tag
    # published with the default GITHUB_TOKEN never starts release-windows.yml's
    # own `push: tags` trigger.
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
        echo "tag=$tag" >>"$GITHUB_OUTPUT"
    fi
}

cmd_tap() {
    local version tag tarball sha formula branch open_prs
    if [ -z "${HOTSHOT_TAP_TOKEN:-}" ] && [ -z "${HOTSHOT_TAP_DEPLOY_KEY:-}" ]; then
        echo "neither HOTSHOT_TAP_DEPLOY_KEY nor HOTSHOT_TAP_TOKEN is set; skipping the Homebrew tap bump"
        echo "(the tap's weekly upstream check files its tracking issue as before)"
        return 0
    fi
    require_released_section || return 0
    version="$(newest_version)"
    tag="v$version"
    tarball="$TARBALL_URL_BASE/$tag.tar.gz"
    if ! sha="$(curl -fsSL "$tarball" | shasum -a 256 | cut -d' ' -f1)"; then
        echo "FAIL: could not fetch $tarball to compute its sha256" >&2
        exit 1
    fi
    git clone --quiet "$TAP_REMOTE" "$WORK/tap"
    formula="$WORK/tap/Formula/hotshot.rb"
    if grep -qF "refs/tags/$tag.tar.gz" "$formula"; then
        echo "tap formula already pins $tag; nothing to bump"
        return 0
    fi
    branch="hotshot-$tag"
    git -C "$WORK/tap" checkout -q -b "$branch"
    # Rewrite via a temp file rather than `sed -i`: its argument shape differs
    # between GNU and BSD sed, and the suites must run on both.
    sed -E -e "s|^([[:space:]]*url[[:space:]]+)[\"'][^\"']*[\"']|\1\"$tarball\"|" -e "s|^([[:space:]]*sha256[[:space:]]+)[\"'][^\"']*[\"']|\1\"$sha\"|" "$formula" >"$WORK/formula.rb"
    mv "$WORK/formula.rb" "$formula"
    # The sed above is a shape assumption about the hand-maintained formula;
    # verify it applied rather than shipping a no-op bump.
    grep -qF "\"$tarball\"" "$formula" || {
        echo "FAIL: no url line updated in $formula" >&2
        exit 1
    }
    grep -qF "\"$sha\"" "$formula" || {
        echo "FAIL: no sha256 line updated in $formula" >&2
        exit 1
    }
    git -C "$WORK/tap" add Formula/hotshot.rb
    git -C "$WORK/tap" -c user.name="$GIT_NAME" -c user.email="$GIT_EMAIL" commit -q -s -m "hotshot $version" -m "Bump Formula/hotshot.rb to the $tag source tarball, released from the hotshot CHANGELOG."
    if [ -z "${HOTSHOT_TAP_TOKEN:-}" ]; then
        # Deploy key: the key goes to a 0600 file under $WORK (removed on
        # exit), never into argv or the remote URL. The tap opens the PR.
        (umask 077 && printf '%s\n' "$HOTSHOT_TAP_DEPLOY_KEY" >"$WORK/tap-key")
        printf '%s\n' "$GITHUB_HOST_KEY" >"$WORK/known_hosts"
        git -C "$WORK/tap" remote set-url --push origin "$TAP_PUSH_REMOTE"
        GIT_SSH_COMMAND="ssh -i $WORK/tap-key -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$WORK/known_hosts" \
            git -C "$WORK/tap" push -q --force-with-lease origin "$branch"
        echo "pushed $branch to $TAP_REPO with the deploy key; the tap's hotshot-bump.yml workflow opens the $tag bump PR"
        return 0
    fi
    # Push with the tap token through a one-shot credential helper so the
    # token never appears in argv, the remote URL or the printed git output.
    # shellcheck disable=SC2016  # the token must expand in git's helper
    # shell, not here; expanding it in this script would put it in argv.
    git -C "$WORK/tap" -c credential.helper= -c credential.helper='!f() { echo "username=x-access-token"; echo "password=$HOTSHOT_TAP_TOKEN"; }; f' push -q --force-with-lease origin "$branch"
    # Assign before comparing so a failing gh (network, bad token) fails the
    # job instead of reading as "PR already open".
    open_prs="$(GH_TOKEN="$HOTSHOT_TAP_TOKEN" gh pr list --repo "$TAP_REPO" --head "$branch" --state open --json number --jq 'length')"
    if [ "$open_prs" != "0" ]; then
        echo "tap bump PR for $branch is already open on $TAP_REPO"
        return 0
    fi
    cat >"$WORK/pr-body.md" <<EOF
Bumps \`Formula/hotshot.rb\` to the
[$tag](https://github.com/$REPO/releases/tag/$tag) source tarball,
released automatically from the hotshot CHANGELOG.

- url: \`$tarball\`
- sha256: \`$sha\`

This is step 3 of the hand-maintained-formula checklist in
\`Formula/README.md\`; the tap's \`hotshot.yml\` workflow runs the style,
audit, build-from-source and test steps (4) on this PR. If
\`Package.swift\` raised its tools version or platform floor since the
last bump, adjust \`depends_on\` here before merging.

Closes the tap's "hotshot formula behind upstream" tracking issue if one is open.
EOF
    GH_TOKEN="$HOTSHOT_TAP_TOKEN" gh pr create --repo "$TAP_REPO" --base main --head "$branch" --title "hotshot $version" --body-file "$WORK/pr-body.md"
    echo "opened the $tag tap bump PR on $TAP_REPO"
}

case "${1:-}" in
    cut) cmd_cut ;;
    tap) cmd_tap ;;
    *)
        echo "usage: scripts/release.sh <cut|tap>" >&2
        exit 2
        ;;
esac
