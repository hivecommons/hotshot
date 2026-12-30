#!/usr/bin/env bash
# Test suite for scripts/release.sh.
#
# Hermetic: no network, no GitHub and no real tap are touched. The hotshot
# checkout is a temp git repository whose origin is a local bare repository,
# so the pushed release tag lands somewhere assertable; the tap is a local
# git repository standing in for hivecommons/homebrew-hive. gh, curl and
# shasum are stubbed on PATH: gh records its arguments and the notes/PR-body
# files it was handed into a log, and simulates "release exists" and "PR
# already open" states through files the tests touch.
#
# Usage: bash scripts/tests/release.test.sh
set -u

RELEASER="$(cd "$(dirname "$0")/.." && pwd)/release.sh"
PASS=0
FAIL=0

check() { # $1 = description, $2 = condition result ($?)
    if [ "$2" -eq 0 ]; then
        PASS=$((PASS + 1))
        echo "ok - $1"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL - $1"
    fi
}

assert_eq() { # $1 = description, $2 = expected, $3 = actual
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1))
        echo "ok - $1"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL - $1"
        echo "    expected: $(printf '%q' "$2")"
        echo "    actual:   $(printf '%q' "$3")"
    fi
}

assert_contains() { # $1 = description, $2 = needle, $3 = haystack
    case "$3" in
        *"$2"*) check "$1" 0 ;;
        *)
            check "$1" 1
            echo "    expected to contain: $(printf '%q' "$2")"
            ;;
    esac
}

assert_not_contains() { # $1 = description, $2 = needle, $3 = haystack
    case "$3" in
        *"$2"*)
            check "$1" 1
            echo "    expected not to contain: $(printf '%q' "$2")"
            ;;
        *) check "$1" 0 ;;
    esac
}

TMP="$(mktemp -d /tmp/hotshot-release-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

STUBS="$TMP/stubs"
LOG="$TMP/calls.log"
STATE="$TMP/state"
mkdir -p "$STUBS" "$STATE"
: >"$LOG"
echo 0 >"$STATE/pr-count"

# gh stub: records arguments plus the contents of any --notes-file /
# --body-file it was handed. "release view" succeeds only once
# "release create" (or a test) has touched $STATE/release-exists; "pr list"
# prints the count in $STATE/pr-count. A --json body read serves
# $STATE/bodies/<tag> when present (per-release bodies), else
# $STATE/release-body (every tag), else "curated notes". "release list"
# prints $STATE/releases when present, else just v0.2.2 once a release
# exists.
cat >"$STUBS/gh" <<EOF
#!/usr/bin/env bash
echo "gh \$*" >>"$LOG"
notes=""
prev=""
for a in "\$@"; do
    if [ "\$prev" = "--notes-file" ] || [ "\$prev" = "--body-file" ]; then notes="\$a"; fi
    prev="\$a"
done
if [ -n "\$notes" ]; then
    { echo "--- file \$notes ---"; cat "\$notes"; echo "--- end file ---"; } >>"$LOG"
fi
case "\$1 \$2" in
    "release view")
        if [ -e "$STATE/release-exists" ]; then
            case "\$*" in
                *"--json body"*)
                    if [ -e "$STATE/body-fails" ]; then exit 1; fi
                    if [ -e "$STATE/bodies/\$3" ]; then cat "$STATE/bodies/\$3"
                    elif [ -e "$STATE/release-body" ]; then cat "$STATE/release-body"
                    else echo "curated notes"; fi
                    exit 0
                    ;;
            esac
            echo "existing release"
            exit 0
        fi
        echo "release not found" >&2
        exit 1
        ;;
    "release list")
        if [ -e "$STATE/list-fails" ]; then exit 1; fi
        if [ -e "$STATE/releases" ]; then cat "$STATE/releases"
        elif [ -e "$STATE/release-exists" ]; then echo "v0.2.2"
        fi
        exit 0
        ;;
    "release edit")
        if [ -e "$STATE/edit-fails" ]; then exit 1; fi
        exit 0
        ;;
    "release create")
        touch "$STATE/release-exists"
        echo "created"
        exit 0
        ;;
    "api repos/hivecommons/hotshot/git/tags")
        if [ -e "$STATE/api-ref-fails" ]; then
            echo "gh: stubbed api failure" >&2
            exit 1
        fi
        echo "0000000000000000000000000000000000000001"
        exit 0
        ;;
    "api repos/hivecommons/hotshot/git/refs")
        if [ -e "$STATE/api-ref-fails" ]; then
            echo "gh: stubbed api failure" >&2
            exit 1
        fi
        echo "created-ref"
        exit 0
        ;;
    "pr list")
        cat "$STATE/pr-count"
        exit 0
        ;;
    "pr create")
        echo "created-pr"
        exit 0
        ;;
esac
exit 0
EOF

# curl stub: emits the tarball bytes, or fails when CURL_FAIL=1.
cat >"$STUBS/curl" <<EOF
#!/usr/bin/env bash
echo "curl \$*" >>"$LOG"
if [ "\${CURL_FAIL:-0}" = 1 ]; then
    echo "curl: stubbed fetch failure" >&2
    exit 1
fi
printf 'TARBALL-BYTES'
EOF

# shasum stub: fixed digest for the stubbed tarball. It drains stdin first, as
# the real shasum does, so the curl writing into the pipe cannot die of SIGPIPE
# under pipefail when the stub is scheduled first.
cat >"$STUBS/shasum" <<EOF
#!/usr/bin/env bash
cat >/dev/null
echo "shasum \$*" >>"$LOG"
echo "cafebabe000000000000000000000000000000000000000000000000000000beef  -"
EOF
chmod +x "$STUBS"/*

BASHENV="$TMP/bashenv"
: >"$BASHENV"
[ -n "${HOTSHOT_COVERAGE_RC:-}" ] && cat "$HOTSHOT_COVERAGE_RC" >>"$BASHENV"

git_in() { # $1 = dir; remaining args run as git there with a fixed identity
    local dir="$1"
    shift
    git -C "$dir" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false -c tag.gpgsign=false "$@"
}

run_release() { # $1 = project dir; remaining args passed to release.sh
    local proj="$1"
    shift
    (cd "$proj" && env -i HOME="$TMP" PATH="$STUBS:/usr/bin:/bin" \
        BASH_ENV="$BASHENV" \
        HOTSHOT_TAP_TOKEN="${HOTSHOT_TAP_TOKEN:-}" \
        HOTSHOT_TAP_DEPLOY_KEY="${HOTSHOT_TAP_DEPLOY_KEY:-}" \
        HOTSHOT_TAP_PUSH_REMOTE="${HOTSHOT_TAP_PUSH_REMOTE:-}" \
        HOTSHOT_TAP_REMOTE="${HOTSHOT_TAP_REMOTE:-}" \
        GITHUB_OUTPUT="${TEST_GITHUB_OUTPUT:-}" \
        CURL_FAIL="${CURL_FAIL:-0}" \
        bash scripts/release.sh "$@")
}

# The suite itself may run under GitHub Actions: release.sh only ever sees
# this file as GITHUB_OUTPUT, never the job's real one.
TEST_GITHUB_OUTPUT="$TMP/github-output"
: >"$TEST_GITHUB_OUTPUT"

# ==============================================================================
# cut: tags the release-notes commit, pushes, and creates the release
# ==============================================================================
PROJ="$TMP/proj"
ORIGIN="$TMP/origin.git"
git init --bare -q "$ORIGIN"
# A pre-receive hook lets the tests refuse tag pushes with the same message
# GitHub emits when an App token without the workflows permission pushes a
# tag whose workflow files differ from a branch tip: cut must then fall
# back to the Git Data API. $STATE expands at write time (the hook runs
# without the suite's environment); refuse-tag-push-generic fails pushes
# with an unrelated message, which must NOT trigger the fallback.
mkdir -p "$ORIGIN/hooks"
cat >"$ORIGIN/hooks/pre-receive" <<EOF
#!/usr/bin/env bash
if [ -e "$STATE/refuse-tag-push" ]; then
    echo "refusing to allow a GitHub App to create or update workflow .github/workflows/ci.yml without 'workflows' permission" >&2
    exit 1
fi
if [ -e "$STATE/refuse-tag-push-generic" ]; then
    echo "remote error: connection reset by peer" >&2
    exit 1
fi
exit 0
EOF
chmod +x "$ORIGIN/hooks/pre-receive"
mkdir -p "$PROJ/scripts"
cp "$RELEASER" "$PROJ/scripts/release.sh"
git_in "$PROJ" init -q
git_in "$PROJ" remote add origin "$ORIGIN"

cat >"$PROJ/CHANGELOG.md" <<'EOF'
# Changelog

preamble

## [Unreleased]

### Fixed

- unreleased entry

## [0.2.1] - 2026-12-01

### Fixed

- older fix

[Unreleased]: https://github.com/hivecommons/hotshot/compare/v0.2.1...HEAD
[0.2.1]: https://github.com/hivecommons/hotshot/compare/v0.2.0...v0.2.1
EOF
git_in "$PROJ" add -A
git_in "$PROJ" commit -q -m "history before the release notes"

cat >"$PROJ/CHANGELOG.md" <<'EOF'
# Changelog

preamble

## [Unreleased]

### Fixed

- unreleased entry

## [0.2.2] - 2026-12-22

### Fixed

- released fix one

## [0.2.1] - 2026-12-01

### Fixed

- older fix

[Unreleased]: https://github.com/hivecommons/hotshot/compare/v0.2.2...HEAD
[0.2.2]: https://github.com/hivecommons/hotshot/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/hivecommons/hotshot/compare/v0.2.0...v0.2.1
EOF
git_in "$PROJ" add -A
git_in "$PROJ" commit -q -m "docs: prepare v0.2.2 release notes (#420)"
NOTES_SHA="$(git_in "$PROJ" rev-parse HEAD)"

# A fix merged after the release notes; it must stay out of the release.
printf '%s\n' '- unreleased entry two' >>"$PROJ/CHANGELOG.md"
git_in "$PROJ" add -A
git_in "$PROJ" commit -q -m "fix: merged after the release notes"

: >"$LOG"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut: exit 0" "0" "$rc"
assert_contains "cut: reports the release" "released v0.2.2" "$out"
assert_eq "cut: tag is annotated" "tag" "$(git_in "$PROJ" cat-file -t v0.2.2)"
assert_eq "cut: tag points at the release-notes commit" "$NOTES_SHA" "$(git_in "$PROJ" rev-parse 'v0.2.2^{commit}')"
assert_eq "cut: tag pushed to origin" "$NOTES_SHA" "$(git --git-dir="$ORIGIN" rev-parse 'refs/tags/v0.2.2^{commit}')"
log="$(cat "$LOG")"
assert_contains "cut: gh asked to create the release" "release create v0.2.2" "$log"
assert_contains "cut: release notes are the section body" "- released fix one" "$log"
assert_not_contains "cut: notes exclude [Unreleased] entries" "unreleased entry" "$log"
assert_not_contains "cut: notes exclude older sections" "older fix" "$log"
assert_eq "cut: outputs the tag for the Windows MSI job" "tag=v0.2.2" "$(cat "$TEST_GITHUB_OUTPUT")"

# ==============================================================================
# cut: re-run is a no-op once the tag exists
# ==============================================================================
: >"$LOG"
: >"$TEST_GITHUB_OUTPUT"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (re-run): exit 0" "0" "$rc"
assert_contains "cut (re-run): reports the existing tag" "already tagged and released" "$out"
if grep -q "release create" "$LOG"; then check "cut (re-run): no second release created" 1; else check "cut (re-run): no second release created" 0; fi
assert_eq "cut (re-run): no tag output" "" "$(cat "$TEST_GITHUB_OUTPUT")"

# a curated (not generated) body is left alone
: >"$LOG"
out="$(run_release "$PROJ" cut 2>&1)"
if grep -q "release edit" "$LOG"; then check "cut (re-run): curated body not edited" 1; else check "cut (re-run): curated body not edited" 0; fi

# generated notes get replaced by the CHANGELOG section
printf "## What's Changed\n\n* a PR\n\n\n**Full Changelog**: https://github.com/hivecommons/hotshot/compare/v0.2.1...v0.2.2\n" >"$STATE/release-body"
: >"$LOG"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (generated notes): exit 0" "0" "$rc"
assert_contains "cut (generated notes): reports the repair" "replaced the generated release notes of v0.2.2" "$out"
log="$(cat "$LOG")"
assert_contains "cut (generated notes): release edited" "release edit v0.2.2" "$log"
assert_contains "cut (generated notes): notes are the section body" "- released fix one" "$log"

# a curated body that starts with the same heading but carries no
# "**Full Changelog**" link is not generated notes and is left alone
printf "## What's Changed\n\ncurated words about the release\n" >"$STATE/release-body"
: >"$LOG"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (curated heading): exit 0" "0" "$rc"
if grep -q "release edit" "$LOG"; then check "cut (curated heading): body not edited" 1; else check "cut (curated heading): body not edited" 0; fi

# a failed repair warns but does not fail the run
printf "## What's Changed\n\n* a PR\n\n\n**Full Changelog**: https://github.com/hivecommons/hotshot/compare/v0.2.1...v0.2.2\n" >"$STATE/release-body"
touch "$STATE/edit-fails"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (repair fails): exit 0" "0" "$rc"
assert_contains "cut (repair fails): points at the runbook" "WARN: v0.2.2 has generated release notes" "$out"
rm "$STATE/edit-fails"

# an unreadable body is left alone
touch "$STATE/body-fails"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (body unreadable): exit 0" "0" "$rc"
assert_contains "cut (body unreadable): warns with the runbook" "WARN: could not read the v0.2.2 release body" "$out"
rm "$STATE/body-fails" "$STATE/release-body"

# an older release stranded with generated notes is repaired too: the repair
# walks every published release, not only the newest (v0.3.0's body stayed
# generated because every later cut inspected only the then-newest version,
# issue #516). The nightly tag is not a vX.Y.Z tag and must be skipped.
mkdir -p "$STATE/bodies"
printf "v0.2.2\nv0.2.1\nnightly\n" >"$STATE/releases"
printf "## What's Changed\n\n* an older PR\n\n\n**Full Changelog**: https://github.com/hivecommons/hotshot/compare/v0.2.0...v0.2.1\n" >"$STATE/bodies/v0.2.1"
: >"$LOG"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (older stranded): exit 0" "0" "$rc"
assert_contains "cut (older stranded): reports the repair" "replaced the generated release notes of v0.2.1" "$out"
log="$(cat "$LOG")"
assert_contains "cut (older stranded): older release edited" "release edit v0.2.1" "$log"
assert_contains "cut (older stranded): notes are the older section body" "- older fix" "$log"
if grep -q "release edit v0.2.2" "$log"; then check "cut (older stranded): curated newest body not edited" 1; else check "cut (older stranded): curated newest body not edited" 0; fi

# a generated body on a version with no CHANGELOG section is left alone (the
# repair would have nothing to replace the notes with)
printf "v0.2.2\nv0.2.1\nv0.1.0\n" >"$STATE/releases"
printf "## What's Changed\n\n* the first PR\n\n\n**Full Changelog**: https://github.com/hivecommons/hotshot/compare/v0.0.9...v0.1.0\n" >"$STATE/bodies/v0.1.0"
: >"$LOG"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (sectionless version): exit 0" "0" "$rc"
assert_contains "cut (sectionless version): warns about the unrepaired body" "WARN: v0.1.0 has generated release notes but" "$out"
if grep -q "release edit v0.1.0" "$LOG"; then check "cut (sectionless version): body without a section not edited" 1; else check "cut (sectionless version): body without a section not edited" 0; fi

# a failed release listing warns and leaves every body alone
touch "$STATE/list-fails"
: >"$LOG"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (list fails): exit 0" "0" "$rc"
assert_contains "cut (list fails): warns" "WARN: could not list the releases" "$out"
if grep -q "release edit" "$LOG"; then check "cut (list fails): nothing edited" 1; else check "cut (list fails): nothing edited" 0; fi
rm "$STATE/list-fails" "$STATE/releases" "$STATE/bodies/v0.2.1" "$STATE/bodies/v0.1.0"

# ==============================================================================
# cut: a pushed tag whose release is missing gets its release published
# ==============================================================================
rm "$STATE/release-exists"
: >"$LOG"
: >"$TEST_GITHUB_OUTPUT"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (tag, no release): exit 0" "0" "$rc"
assert_contains "cut (tag, no release): reports the repair" "has no GitHub Release" "$out"
log="$(cat "$LOG")"
assert_contains "cut (tag, no release): release created" "release create v0.2.2" "$log"
assert_contains "cut (tag, no release): notes are the section body" "- released fix one" "$log"
assert_eq "cut (tag, no release): tag unchanged" "$NOTES_SHA" "$(git_in "$PROJ" rev-parse 'v0.2.2^{commit}')"
assert_eq "cut (tag, no release): outputs the tag" "tag=v0.2.2" "$(cat "$TEST_GITHUB_OUTPUT")"

# ==============================================================================
# cut: a missing tag with an existing release repairs generated notes
# ==============================================================================
# The tag is missing both locally and on origin (the by-hand recovery pushes
# it, or an earlier run's push reached origin but not this clone), while the
# release exists: cut must re-create the tag at the same commit and, when the
# MSI job won the race and left generated notes, repair them instead of
# keeping them.
git_in "$PROJ" tag -d v0.2.2 >/dev/null
git --git-dir="$ORIGIN" tag -d v0.2.2 >/dev/null
: >"$LOG"
: >"$TEST_GITHUB_OUTPUT"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (release exists): exit 0" "0" "$rc"
assert_contains "cut (release exists): reports the found release" "GitHub Release for v0.2.2 already exists" "$out"
assert_eq "cut (release exists): tag recreated at the same commit" "$NOTES_SHA" "$(git_in "$PROJ" rev-parse 'v0.2.2^{commit}')"
if grep -q "release create" "$LOG"; then check "cut (release exists): release not recreated" 1; else check "cut (release exists): release not recreated" 0; fi
if grep -q "release edit" "$LOG"; then check "cut (release exists): curated notes kept" 1; else check "cut (release exists): curated notes kept" 0; fi
assert_eq "cut (release exists): no tag output" "" "$(cat "$TEST_GITHUB_OUTPUT")"

# with generated notes on the raced release, they are repaired
git_in "$PROJ" tag -d v0.2.2 >/dev/null
git --git-dir="$ORIGIN" tag -d v0.2.2 >/dev/null
printf "## What's Changed\n\n* raced PR\n\n\n**Full Changelog**: https://github.com/hivecommons/hotshot/compare/v0.2.1...v0.2.2\n" >"$STATE/release-body"
: >"$LOG"
: >"$TEST_GITHUB_OUTPUT"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (race, generated): exit 0" "0" "$rc"
assert_contains "cut (race, generated): reports the repair" "replaced the generated release notes of v0.2.2" "$out"
log="$(cat "$LOG")"
assert_contains "cut (race, generated): release edited" "release edit v0.2.2" "$log"
assert_contains "cut (race, generated): notes are the section body" "- released fix one" "$log"
if grep -q "release create" "$log"; then check "cut (race, generated): release not recreated" 1; else check "cut (race, generated): release not recreated" 0; fi
assert_eq "cut (race, generated): no tag output" "" "$(cat "$TEST_GITHUB_OUTPUT")"
rm -f "$STATE/release-body"

# ==============================================================================
# cut: a workflows-permission refusal of the tag push falls back to the API
# ==============================================================================
# The previous cut recreated the tag locally and pushed it to origin, so
# delete it from both: cut must take the new-tag path and actually push (a
# tag already on origin at the same commit makes git push a no-op that never
# reaches the pre-receive hook). The hook then refuses the push with
# GitHub's App-token workflows message, and cut must publish the tag through
# the Git Data API instead and still release.
git_in "$PROJ" tag -d v0.2.2 >/dev/null
git --git-dir="$ORIGIN" tag -d v0.2.2 >/dev/null
rm -f "$STATE/release-exists"
touch "$STATE/refuse-tag-push"
: >"$LOG"
: >"$TEST_GITHUB_OUTPUT"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
assert_eq "cut (api fallback): exit 0" "0" "$rc"
assert_contains "cut (api fallback): reports the refusal" "refused (the App token" "$out"
assert_contains "cut (api fallback): reports the retry" "Git Data API" "$out"
assert_contains "cut (api fallback): reports the release" "released v0.2.2" "$out"
log="$(cat "$LOG")"
assert_contains "cut (api fallback): tag object created via the API" "api repos/hivecommons/hotshot/git/tags -f tag=v0.2.2" "$log"
assert_contains "cut (api fallback): tag object points at the notes commit" "-f object=$NOTES_SHA" "$log"
assert_contains "cut (api fallback): ref created via the API" "api repos/hivecommons/hotshot/git/refs -f ref=refs/tags/v0.2.2" "$log"
assert_contains "cut (api fallback): release created after the fallback" "release create v0.2.2" "$log"
assert_eq "cut (api fallback): tag is annotated" "tag" "$(git_in "$PROJ" cat-file -t v0.2.2)"
assert_eq "cut (api fallback): tag points at the release-notes commit" "$NOTES_SHA" "$(git_in "$PROJ" rev-parse 'v0.2.2^{commit}')"
assert_eq "cut (api fallback): outputs the tag for the Windows MSI job" "tag=v0.2.2" "$(cat "$TEST_GITHUB_OUTPUT")"

# ==============================================================================
# cut: when the API refuses the ref too, cut fails with the manual recovery
# ==============================================================================
# The refused push left origin without the tag (the API fallback above was
# the gh stub, not a real push), and the preceding cut recreated it locally,
# so deleting the local tag alone puts cut back on the push path.
git_in "$PROJ" tag -d v0.2.2 >/dev/null
rm -f "$STATE/release-exists"
touch "$STATE/api-ref-fails"
: >"$LOG"
: >"$TEST_GITHUB_OUTPUT"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "cut (api refused): non-zero exit" 0; else check "cut (api refused): non-zero exit" 1; fi
assert_contains "cut (api refused): names the failure" "FAIL: could not publish the v0.2.2 tag" "$out"
assert_contains "cut (api refused): gives the by-hand recovery" "git tag -s v0.2.2 -m 'hotshot 0.2.2' $NOTES_SHA && git push origin v0.2.2" "$out"
assert_contains "cut (api refused): recovery publishes the CHANGELOG notes" "bash scripts/release.sh cut" "$out"
assert_contains "cut (api refused): recovery opens the tap bump" "bash scripts/release.sh tap" "$out"
assert_contains "cut (api refused): recovery names the tap token" "HOTSHOT_TAP_TOKEN" "$out"
if grep -q "release create" "$LOG"; then check "cut (api refused): no release created" 1; else check "cut (api refused): no release created" 0; fi
assert_eq "cut (api refused): no tag output" "" "$(cat "$TEST_GITHUB_OUTPUT")"

# ==============================================================================
# cut: an unrelated push failure fails loudly without trying the API
# ==============================================================================
# Origin still has no tag (the api-refused cut never pushed one), so the
# local deletion alone again makes cut push through the hook.
git_in "$PROJ" tag -d v0.2.2 >/dev/null
rm -f "$STATE/release-exists" "$STATE/api-ref-fails" "$STATE/refuse-tag-push"
touch "$STATE/refuse-tag-push-generic"
: >"$LOG"
: >"$TEST_GITHUB_OUTPUT"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "cut (push fails): non-zero exit" 0; else check "cut (push fails): non-zero exit" 1; fi
assert_contains "cut (push fails): surfaces the push error" "connection reset by peer" "$out"
assert_contains "cut (push fails): names the failure" "FAIL: could not publish the v0.2.2 tag" "$out"
if grep -q "api repos/" "$LOG"; then check "cut (push fails): no API fallback attempted" 1; else check "cut (push fails): no API fallback attempted" 0; fi
assert_eq "cut (push fails): no tag output" "" "$(cat "$TEST_GITHUB_OUTPUT")"
rm -f "$STATE/refuse-tag-push-generic"

# ==============================================================================
# cut: a section with no introducing commit fails instead of tagging HEAD
# ==============================================================================
# Insert an 0.2.3 section in the newest position (above 0.2.2, where a real
# release-notes PR puts it) but leave it uncommitted.
awk '
    /^## \[0\.2\.2\] - / && !done {
        print "## [0.2.3] - 2026-12-23"
        print ""
        print "### Fixed"
        print ""
        print "- not yet committed"
        print ""
        done = 1
    }
    { print }
' "$PROJ/CHANGELOG.md" >"$TMP/changelog-0.2.3.md"
mv "$TMP/changelog-0.2.3.md" "$PROJ/CHANGELOG.md"
out="$(run_release "$PROJ" cut 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "cut (uncommitted section): non-zero exit" 0; else check "cut (uncommitted section): non-zero exit" 1; fi
assert_contains "cut (uncommitted section): names the missing commit" "no commit in history introduced" "$out"
if git_in "$PROJ" rev-parse -q --verify refs/tags/v0.2.3 >/dev/null; then check "cut (uncommitted section): no tag created" 1; else check "cut (uncommitted section): no tag created" 0; fi
# Discard the uncommitted section so the later tap tests see 0.2.2 again.
git_in "$PROJ" checkout -q -- CHANGELOG.md

# ==============================================================================
# cut: no released section and malformed headings
# ==============================================================================
PROJ2="$TMP/proj-empty"
mkdir -p "$PROJ2/scripts"
cp "$RELEASER" "$PROJ2/scripts/release.sh"
cat >"$PROJ2/CHANGELOG.md" <<'EOF'
# Changelog

preamble

## [Unreleased]

### Fixed

- unreleased entry
EOF
git_in "$PROJ2" init -q
git_in "$PROJ2" add -A
git_in "$PROJ2" commit -q -m "between releases"
out="$(run_release "$PROJ2" cut 2>&1)"
rc=$?
assert_eq "cut (no section): exit 0" "0" "$rc"
assert_contains "cut (no section): reports nothing to do" "no released section" "$out"
if git_in "$PROJ2" tag -l | grep -q .; then check "cut (no section): no tag created" 1; else check "cut (no section): no tag created" 0; fi

PROJ3="$TMP/proj-malformed"
mkdir -p "$PROJ3/scripts"
cp "$RELEASER" "$PROJ3/scripts/release.sh"
cat >"$PROJ3/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.3.0]

### Fixed

- heading without a date

## [0.2.1] - 2026-12-01

### Fixed

- older fix
EOF
git_in "$PROJ3" init -q
git_in "$PROJ3" add -A
git_in "$PROJ3" commit -q -m "malformed heading"
out="$(run_release "$PROJ3" cut 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "cut (malformed): non-zero exit" 0; else check "cut (malformed): non-zero exit" 1; fi
assert_contains "cut (malformed): names the bad heading" "malformed version heading" "$out"
assert_contains "cut (malformed): quotes the bad line" "## [0.3.0]" "$out"

# ==============================================================================
# usage
# ==============================================================================
out="$(run_release "$PROJ2" 2>&1)"
rc=$?
assert_eq "usage: exit 2" "2" "$rc"

# ==============================================================================
# tap: without a token the bump is skipped
# ==============================================================================
: >"$LOG"
out="$(HOTSHOT_TAP_TOKEN='' HOTSHOT_TAP_REMOTE="$TMP/nowhere" run_release "$PROJ" tap 2>&1)"
rc=$?
assert_eq "tap (no token): exit 0" "0" "$rc"
assert_contains "tap (no token): reports the skip" "skipping the Homebrew tap bump" "$out"
if grep -q "pr " "$LOG"; then check "tap (no token): no gh calls" 1; else check "tap (no token): no gh calls" 0; fi

# ==============================================================================
# tap: opens the formula bump PR on the tap
# ==============================================================================
make_tap() { # $1 = dir; $2 = url the formula pins; $3 = sha256 it pins
    mkdir -p "$1/Formula"
    cat >"$1/Formula/hotshot.rb" <<EOF
# typed: false
class Hotshot < Formula
  desc "stub formula"
  url "$2"
  sha256 "$3"
end
EOF
    git_in "$1" init -q
    git_in "$1" add -A
    git_in "$1" commit -q -m "tap"
}

TAP="$TMP/tap"
OLD_SHA="d36d56b60768ab950fb1210bb88830b4cb4d47a61805a04b5e4c577e090f2242"
make_tap "$TAP" "https://github.com/hivecommons/hotshot/archive/refs/tags/v0.2.1.tar.gz" "$OLD_SHA"

: >"$LOG"
out="$(HOTSHOT_TAP_TOKEN=fake-token HOTSHOT_TAP_REMOTE="$TAP" run_release "$PROJ" tap 2>&1)"
rc=$?
assert_eq "tap: exit 0" "0" "$rc"
assert_contains "tap: reports the opened PR" "opened the v0.2.2 tap bump PR" "$out"
log="$(cat "$LOG")"
assert_contains "tap: computes the tarball sha" "shasum -a 256" "$log"
assert_contains "tap: checks for an open PR first" "pr list --repo hivecommons/homebrew-hive" "$log"
assert_contains "tap: opens the PR against the tap" "pr create --repo hivecommons/homebrew-hive" "$log"
assert_contains "tap: PR title names the version" "hotshot 0.2.2" "$log"
assert_contains "tap: PR body pins the new tarball" "archive/refs/tags/v0.2.2.tar.gz" "$log"
assert_contains "tap: PR body pins the new sha" "cafebabe000000000000000000000000000000000000000000000000000000beef" "$log"
if git_in "$TAP" rev-parse -q --verify refs/heads/hotshot-v0.2.2 >/dev/null; then check "tap: bump branch pushed to the tap" 0; else check "tap: bump branch pushed to the tap" 1; fi
bumped="$(git_in "$TAP" show refs/heads/hotshot-v0.2.2:Formula/hotshot.rb)"
assert_contains "tap: formula url bumped on the branch" "refs/tags/v0.2.2.tar.gz" "$bumped"
assert_contains "tap: formula sha bumped on the branch" "cafebabe000000000000000000000000000000000000000000000000000000beef" "$bumped"
assert_not_contains "tap: old sha replaced on the branch" "$OLD_SHA" "$bumped"
assert_not_contains "tap: tap checked-out branch untouched" "v0.2.2" "$(git_in "$TAP" show HEAD:Formula/hotshot.rb)"

assert_contains "tap: bump commit is signed off for the tap's DCO check" "Signed-off-by: " "$(git_in "$TAP" log -1 --format=%B refs/heads/hotshot-v0.2.2)"

# ==============================================================================
# tap: with only a deploy key the branch is pushed and the tap opens the PR
# ==============================================================================
TAPK="$TMP/tapk"
make_tap "$TAPK" "https://github.com/hivecommons/hotshot/archive/refs/tags/v0.2.1.tar.gz" "$OLD_SHA"
: >"$LOG"
out="$(HOTSHOT_TAP_TOKEN='' HOTSHOT_TAP_DEPLOY_KEY=fake-private-key HOTSHOT_TAP_REMOTE="$TAPK" HOTSHOT_TAP_PUSH_REMOTE="$TAPK" run_release "$PROJ" tap 2>&1)"
rc=$?
assert_eq "tap (deploy key): exit 0" "0" "$rc"
assert_contains "tap (deploy key): reports the pushed branch" "pushed hotshot-v0.2.2 to hivecommons/homebrew-hive with the deploy key" "$out"
assert_contains "tap (deploy key): says the tap opens the PR" "hotshot-bump.yml workflow opens the v0.2.2 bump PR" "$out"
assert_not_contains "tap (deploy key): key never printed" "fake-private-key" "$out"
if grep -q "^gh " "$LOG"; then check "tap (deploy key): no gh calls" 1; else check "tap (deploy key): no gh calls" 0; fi
if git_in "$TAPK" rev-parse -q --verify refs/heads/hotshot-v0.2.2 >/dev/null; then check "tap (deploy key): bump branch pushed to the tap" 0; else check "tap (deploy key): bump branch pushed to the tap" 1; fi
bumped="$(git_in "$TAPK" show refs/heads/hotshot-v0.2.2:Formula/hotshot.rb)"
assert_contains "tap (deploy key): formula url bumped on the branch" "refs/tags/v0.2.2.tar.gz" "$bumped"
assert_contains "tap (deploy key): formula sha bumped on the branch" "cafebabe000000000000000000000000000000000000000000000000000000beef" "$bumped"
assert_eq "tap (deploy key): only the formula changes" "Formula/hotshot.rb" "$(git_in "$TAPK" diff --name-only HEAD refs/heads/hotshot-v0.2.2)"

# A rerun replaces the branch instead of failing on the existing one.
out="$(HOTSHOT_TAP_TOKEN='' HOTSHOT_TAP_DEPLOY_KEY=fake-private-key HOTSHOT_TAP_REMOTE="$TAPK" HOTSHOT_TAP_PUSH_REMOTE="$TAPK" run_release "$PROJ" tap 2>&1)"
rc=$?
assert_eq "tap (deploy key, rerun): exit 0" "0" "$rc"

# The push above went to a local path, so ssh never ran. Leave the push remote
# at its default and stand in for ssh on PATH: the stub records what
# release.sh handed it, then serves the push from a local tap.
TAPS="$TMP/taps"
make_tap "$TAPS" "https://github.com/hivecommons/hotshot/archive/refs/tags/v0.2.1.tar.gz" "$OLD_SHA"
cat >"$STUBS/ssh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" >"$STATE/ssh-args"
prev=""
for a in "\$@"; do
    case "\$prev \$a" in
        "-i "*)
            ls -l "\$a" | cut -c1-10 >"$STATE/ssh-key-mode"
            cat "\$a" >"$STATE/ssh-key"
            echo "\$a" >"$STATE/ssh-key-path"
            ;;
        "-o UserKnownHostsFile="*) cat "\${a#UserKnownHostsFile=}" >"$STATE/ssh-known-hosts" ;;
    esac
    prev="\$a"
done
exec git-receive-pack "$TAPS"
EOF
chmod +x "$STUBS/ssh"
out="$(HOTSHOT_TAP_TOKEN='' HOTSHOT_TAP_DEPLOY_KEY=fake-private-key HOTSHOT_TAP_REMOTE="$TAPS" run_release "$PROJ" tap 2>&1)"
rc=$?
assert_eq "tap (ssh): exit 0" "0" "$rc"
ssh_args="$(cat "$STATE/ssh-args")"
assert_contains "tap (ssh): default push remote is the tap over SSH" "git@github.com" "$ssh_args"
assert_contains "tap (ssh): pushes to the tap repository" "hivecommons/homebrew-hive.git" "$ssh_args"
assert_contains "tap (ssh): host key checking is strict" "StrictHostKeyChecking=yes" "$ssh_args"
assert_contains "tap (ssh): only the deploy key is offered" "IdentitiesOnly=yes" "$ssh_args"
assert_not_contains "tap (ssh): key never in argv" "fake-private-key" "$ssh_args"
assert_eq "tap (ssh): key file is private to the owner" "-rw-------" "$(cat "$STATE/ssh-key-mode")"
assert_eq "tap (ssh): key file holds the deploy key" "fake-private-key" "$(cat "$STATE/ssh-key")"
assert_eq "tap (ssh): only GitHub's published host key is trusted" \
    "github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl" \
    "$(cat "$STATE/ssh-known-hosts")"
if [ -e "$(cat "$STATE/ssh-key-path")" ]; then check "tap (ssh): key file removed on exit" 1; else check "tap (ssh): key file removed on exit" 0; fi
rm -f "$STUBS/ssh"

# With both credentials set the token wins, so this run opens the PR itself.
TAPB="$TMP/tapb"
make_tap "$TAPB" "https://github.com/hivecommons/hotshot/archive/refs/tags/v0.2.1.tar.gz" "$OLD_SHA"
: >"$LOG"
out="$(HOTSHOT_TAP_TOKEN=fake-token HOTSHOT_TAP_DEPLOY_KEY=fake-private-key HOTSHOT_TAP_REMOTE="$TAPB" HOTSHOT_TAP_PUSH_REMOTE="$TMP/nowhere" run_release "$PROJ" tap 2>&1)"
rc=$?
assert_eq "tap (both credentials): exit 0" "0" "$rc"
assert_contains "tap (both credentials): the token opens the PR" "pr create --repo hivecommons/homebrew-hive" "$(cat "$LOG")"

# ==============================================================================
# tap: an already-open PR is not duplicated
# ==============================================================================
TAP2="$TMP/tap2"
make_tap "$TAP2" "https://github.com/hivecommons/hotshot/archive/refs/tags/v0.2.1.tar.gz" "$OLD_SHA"
echo 1 >"$STATE/pr-count"
: >"$LOG"
out="$(HOTSHOT_TAP_TOKEN=fake-token HOTSHOT_TAP_REMOTE="$TAP2" run_release "$PROJ" tap 2>&1)"
rc=$?
assert_eq "tap (PR open): exit 0" "0" "$rc"
assert_contains "tap (PR open): reports the existing PR" "already open" "$out"
if grep -q "pr create" "$LOG"; then check "tap (PR open): no duplicate PR created" 1; else check "tap (PR open): no duplicate PR created" 0; fi

# ==============================================================================
# tap: an already-pinned formula is a no-op
# ==============================================================================
TAP3="$TMP/tap3"
make_tap "$TAP3" "https://github.com/hivecommons/hotshot/archive/refs/tags/v0.2.2.tar.gz" "cafebabe000000000000000000000000000000000000000000000000000000beef"
: >"$LOG"
out="$(HOTSHOT_TAP_TOKEN=fake-token HOTSHOT_TAP_REMOTE="$TAP3" run_release "$PROJ" tap 2>&1)"
rc=$?
assert_eq "tap (pinned): exit 0" "0" "$rc"
assert_contains "tap (pinned): reports the pinned formula" "already pins" "$out"
if git_in "$TAP3" rev-parse -q --verify refs/heads/hotshot-v0.2.2 >/dev/null; then check "tap (pinned): no branch created" 1; else check "tap (pinned): no branch created" 0; fi

# ==============================================================================
# tap: no released section is a no-op even with a token
# ==============================================================================
: >"$LOG"
out="$(HOTSHOT_TAP_TOKEN=fake-token HOTSHOT_TAP_REMOTE="$TAP3" run_release "$PROJ2" tap 2>&1)"
rc=$?
assert_eq "tap (no section): exit 0" "0" "$rc"
assert_contains "tap (no section): reports nothing to do" "no released section" "$out"
if grep -q "pr " "$LOG"; then check "tap (no section): no gh calls" 1; else check "tap (no section): no gh calls" 0; fi

# ==============================================================================
# tap: a failed tarball fetch and unmatched formula lines fail loudly
# ==============================================================================
out="$(CURL_FAIL=1 HOTSHOT_TAP_TOKEN=fake-token HOTSHOT_TAP_REMOTE="$TAP2" run_release "$PROJ" tap 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "tap (fetch fails): non-zero exit" 0; else check "tap (fetch fails): non-zero exit" 1; fi
assert_contains "tap (fetch fails): names the tarball" "could not fetch" "$out"

TAP4="$TMP/tap4"
mkdir -p "$TAP4/Formula"
printf '# typed: false\nclass Hotshot < Formula\n  desc "no url line"\nend\n' >"$TAP4/Formula/hotshot.rb"
git_in "$TAP4" init -q
git_in "$TAP4" add -A
git_in "$TAP4" commit -q -m "tap"
out="$(HOTSHOT_TAP_TOKEN=fake-token HOTSHOT_TAP_REMOTE="$TAP4" run_release "$PROJ" tap 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "tap (no url line): non-zero exit" 0; else check "tap (no url line): non-zero exit" 1; fi
assert_contains "tap (no url line): names the unmatched url" "no url line updated" "$out"

TAP5="$TMP/tap5"
mkdir -p "$TAP5/Formula"
printf '# typed: false\nclass Hotshot < Formula\n  url "https://example.com/v0.2.1.tar.gz"\nend\n' >"$TAP5/Formula/hotshot.rb"
git_in "$TAP5" init -q
git_in "$TAP5" add -A
git_in "$TAP5" commit -q -m "tap"
out="$(HOTSHOT_TAP_TOKEN=fake-token HOTSHOT_TAP_REMOTE="$TAP5" run_release "$PROJ" tap 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "tap (no sha line): non-zero exit" 0; else check "tap (no sha line): non-zero exit" 1; fi
assert_contains "tap (no sha line): names the unmatched sha" "no sha256 line updated" "$out"

# ==============================================================================
echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
