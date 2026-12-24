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
#        push the tag, and publish the GitHub Release with the section text
#        as its notes.
#   tap  open the Formula/hotshot.rb bump PR on the Homebrew tap, following
#        the hand-maintained-formula checklist in the tap's Formula/README.md
#        (pin the new tag's tarball url and sha256). The tap's own CI then
#        builds and audits the formula on the PR.
#
# Both commands are idempotent: an existing tag, release, pinned formula or
# open PR makes them succeed without changing anything, so re-running the
# workflow after any CHANGELOG-touching merge is safe.
#
# `tap` needs HOTSHOT_TAP_TOKEN, a token that can push branches and open PRs
# on the tap repository (the hotshot GITHUB_TOKEN cannot write cross-repo).
# Without it the command skips with a notice, and the tap's weekly upstream
# check files its tracking issue as before.
#
# Environment overrides (set by .github/workflows/release.yml and by
# scripts/tests/release.test.sh):
#   HOTSHOT_REPO        repository for releases and PRs
#   HOTSHOT_TAP_REPO    tap repository for the bump PR
#   HOTSHOT_TAP_REMOTE  git remote to clone the tap from (tests use a path)
#   HOTSHOT_TAP_TOKEN   token for tap writes; empty skips the tap command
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

cmd_cut() {
    local version tag sha notes="$WORK/notes.md"
    require_released_section || return 0
    version="$(newest_version)"
    tag="v$version"
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
        if gh release view "$tag" --repo "$REPO" >/dev/null 2>&1; then
            echo "$tag is already tagged and released; nothing to cut"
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
        git push origin "refs/tags/$tag"
        if gh release view "$tag" --repo "$REPO" >/dev/null 2>&1; then
            echo "GitHub Release for $tag already exists; keeping its notes"
            return 0
        fi
    fi
    gh release create "$tag" --repo "$REPO" --title "$tag" --verify-tag --notes-file "$notes"
    echo "released $tag at ${sha:0:10} with the CHANGELOG section as notes"
    # Hand the new tag to the workflow so it can build the Windows MSI: a tag
    # pushed with the default GITHUB_TOKEN never starts release-windows.yml's
    # own `push: tags` trigger.
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
        echo "tag=$tag" >>"$GITHUB_OUTPUT"
    fi
}

cmd_tap() {
    local version tag tarball sha formula branch open_prs
    if [ -z "${HOTSHOT_TAP_TOKEN:-}" ]; then
        echo "HOTSHOT_TAP_TOKEN is not set; skipping the Homebrew tap bump"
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
    git -C "$WORK/tap" -c user.name="$GIT_NAME" -c user.email="$GIT_EMAIL" commit -q -m "hotshot $version" -m "Bump Formula/hotshot.rb to the $tag source tarball, released from the hotshot CHANGELOG."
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
