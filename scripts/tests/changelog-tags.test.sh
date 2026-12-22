#!/usr/bin/env bash
# Test suite for scripts/changelog-tags.sh.
#
# Hermetic: each case builds a throwaway git repository with its own
# CHANGELOG.md and tags, and points the guard at it. The final case runs the
# guard against the real repository, so a tag cut while its changes are still
# under [Unreleased] fails this suite (and CI, which checks out the tags).
#
# Usage: bash scripts/tests/changelog-tags.test.sh
set -u

GUARD="$(cd "$(dirname "$0")/.." && pwd)/changelog-tags.sh"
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

TMP="$(mktemp -d /tmp/hotshot-changelog-tags-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

# Runs the guard; BASH_ENV lets scripts/shell-coverage.sh trace its lines.
run_guard() {
    BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" bash "$GUARD" "$@" 2>&1
}

# fixture NAME: fresh git repository under $TMP/NAME. Sets REPO and g(),
# a git wrapper that passes a fixture identity and refuses signing, so the
# committing machine's global git config cannot break the fixtures.
fixture() {
    REPO="$TMP/$1"
    mkdir -p "$REPO"
    git -C "$REPO" init -q
    g() {
        git -C "$REPO" -c user.name=hotshot-guard-test -c user.email=guard@example.hotshot \
            -c commit.gpgsign=false -c tag.gpgsign=false "$@"
    }
}

# ==============================================================================
# 1. Tag with its section at the tag and in the working tree: exit 0, one ok
#    line per check; tags without the release shape are ignored

fixture all-recorded
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

### Fixed

- a fix not released yet

## [0.1.0] - 2026-01-01

### Added

- first release
EOF
g add CHANGELOG.md
g commit -q -m "record 0.1.0"
g tag v0.1.0
g tag 0.9.0   # no v prefix: not a release tag
g tag vFinal  # v but no digit: not a release tag

out="$(run_guard "$REPO")"
rc=$?
assert_eq "all recorded: exit 0" 0 "$rc"
assert_contains "all recorded: tagged-tree check passes" "ok      v0.1.0: tagged tree has a [0.1.0] section" "$out"
assert_contains "all recorded: working-tree check passes" "ok      v0.1.0: working tree has a [0.1.0] section" "$out"
assert_not_contains "all recorded: unprefixed tag ignored" "0.9.0" "$out"
assert_not_contains "all recorded: non-numeric v tag ignored" "vFinal" "$out"
assert_eq "all recorded: exactly two ok lines" 2 "$(grep -c '^ok ' <<<"$out")"

# ==============================================================================
# 2. Annotated tags resolve to their commit like lightweight ones

fixture annotated
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.1.0] - 2026-01-01
EOF
g add CHANGELOG.md
g commit -q -m "record 0.1.0"
g tag -a -m "release 0.1.0" v0.1.0

out="$(run_guard "$REPO")"
rc=$?
assert_eq "annotated: exit 0" 0 "$rc"
assert_contains "annotated: tagged-tree check passes" "ok      v0.1.0: tagged tree has a [0.1.0] section" "$out"
assert_contains "annotated: working-tree check passes" "ok      v0.1.0: working tree has a [0.1.0] section" "$out"

# ==============================================================================
# 3. The issue's case: the tag was cut while its changes were still under
#    [Unreleased] (the section only appeared in a later commit)

fixture unreleased-at-tag
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

### Fixed

- the fix that ships in 0.2.0
EOF
g add CHANGELOG.md
g commit -q -m "fix under unreleased"
g tag v0.2.0
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.2.0] - 2026-02-02

### Fixed

- the fix that ships in 0.2.0
EOF
g add CHANGELOG.md
g commit -q -m "record 0.2.0 after the tag"

out="$(run_guard "$REPO")"
rc=$?
assert_eq "unreleased at tag: exit 1" 1 "$rc"
assert_contains "unreleased at tag: names the missing section at the tag" \
    "MISSING v0.2.0: CHANGELOG.md at the tag has no ## [0.2.0] section" "$out"
assert_contains "unreleased at tag: still reports the late working-tree section" \
    "ok      v0.2.0: working tree has a [0.2.0] section" "$out"

# ==============================================================================
# 4. Section headings match whole version strings: [1.0.10] does not satisfy
#    a check for [1.0.1]

fixture substring
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [1.0.10] - 2026-01-01
EOF
g add CHANGELOG.md
g commit -q -m "record 1.0.10"
g tag v1.0.1

out="$(run_guard "$REPO")"
rc=$?
assert_eq "substring: exit 1" 1 "$rc"
assert_contains "substring: does not match [1.0.10] for tag v1.0.1" \
    "MISSING v1.0.1: CHANGELOG.md at the tag has no ## [1.0.1] section" "$out"
assert_not_contains "substring: no false ok for the tagged-tree check" \
    "ok      v1.0.1: tagged tree" "$out"
assert_not_contains "substring: no false ok for the working-tree check" \
    "ok      v1.0.1: working tree" "$out"

# ==============================================================================
# 5. The section existed at the tag but was dropped from the working tree

fixture dropped
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.1.0] - 2026-01-01
EOF
g add CHANGELOG.md
g commit -q -m "record 0.1.0"
g tag v0.1.0
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]
EOF
g add CHANGELOG.md
g commit -q -m "drop the 0.1.0 section"

out="$(run_guard "$REPO")"
rc=$?
assert_eq "dropped: exit 1" 1 "$rc"
assert_contains "dropped: tagged-tree check still passes" \
    "ok      v0.1.0: tagged tree has a [0.1.0] section" "$out"
assert_contains "dropped: names the missing working-tree section" \
    "MISSING v0.1.0: CHANGELOG.md in the working tree has no [0.1.0] section" "$out"

# ==============================================================================
# 6. No CHANGELOG.md in the working tree fails loudly rather than vacuously

fixture no-changelog
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.1.0] - 2026-01-01
EOF
g add CHANGELOG.md
g commit -q -m "record 0.1.0"
g tag v0.1.0
g rm -q CHANGELOG.md
g commit -q -m "remove the changelog"

out="$(run_guard "$REPO")"
rc=$?
assert_eq "no changelog: exit 1" 1 "$rc"
assert_contains "no changelog: explains the failure" "CHANGELOG.md does not exist" "$out"

# ==============================================================================
# 7. No v-prefixed tags at all fails loudly rather than vacuously

fixture no-tags
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]
EOF
g add CHANGELOG.md
g commit -q -m "changelog only"
g tag not-a-release

out="$(run_guard "$REPO")"
rc=$?
assert_eq "no tags: exit 1" 1 "$rc"
assert_contains "no tags: explains the failure" "no v-prefixed release tags" "$out"

# ==============================================================================
# 8. A directory that is not a git repository fails loudly

REPO="$TMP/not-a-repo"
mkdir -p "$REPO"
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog
EOF

out="$(run_guard "$REPO")"
rc=$?
assert_eq "not a repo: exit 1" 1 "$rc"
assert_contains "not a repo: explains the failure" "is not a git repository" "$out"

# ==============================================================================
# 9. A tag whose tree predates CHANGELOG.md is a missing release record

fixture tag-before-changelog
echo "# hotshot" >"$REPO/README.md"
g add README.md
g commit -q -m "readme only"
g tag v0.0.9
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.0.9] - 2026-01-01
EOF
g add CHANGELOG.md
g commit -q -m "record 0.0.9 late"

out="$(run_guard "$REPO")"
rc=$?
assert_eq "tag before changelog: exit 1" 1 "$rc"
assert_contains "tag before changelog: names the tag with no changelog" \
    "MISSING v0.0.9: no CHANGELOG.md in the tagged tree" "$out"
assert_contains "tag before changelog: still reports the working-tree section" \
    "ok      v0.0.9: working tree has a [0.0.9] section" "$out"

# ==============================================================================
# 10. The real repository: every release tag has its CHANGELOG section

out="$(run_guard)"
rc=$?
assert_eq "repo: every release tag is recorded (exit 0)" 0 "$rc"
if [ "$rc" -ne 0 ]; then
    grep '^MISSING' <<<"$out" | sed 's/^/    /'
fi
if [ "$(grep -c '^ok ' <<<"$out")" -gt 0 ]; then
    check "repo: at least one release tag found" 0
else
    check "repo: at least one release tag found" 1
fi

# ==============================================================================
echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
