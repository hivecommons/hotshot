#!/usr/bin/env bash
# Test suite for scripts/changelog-tags.sh.
#
# Hermetic: builds a throwaway git repository per case (commit identity
# fixed through `git -c`, so the host's config is never read) and points
# the guard at it. The final case runs the guard against the real
# repository, so a tag whose section is missing — or was moved out of
# [Unreleased] only after the tag was cut — fails this suite.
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

# fixture NAME: a fresh git repository under $TMP/NAME with one seed
# commit. Every later `g` call commits and tags inside it.
fixture() {
    REPO="$TMP/$1"
    mkdir -p "$REPO"
    g -c init.defaultBranch=main init -q
    echo seed >"$REPO/seed.txt"
    g add seed.txt
    g commit -q -m seed
}

# git with a fixed identity and signing disabled (a host with commit.gpgsign
# or tag.gpgsign turned on must not break the fixtures), scoped to the
# current fixture's repository.
g() {
    git -c user.email=hotshot@example.invalid -c user.name=hotshot -c commit.gpgsign=false -c tag.gpgsign=false -C "$REPO" "$@"
}

# ==============================================================================
# 1. Every tag with its section at HEAD and at the tagged commit: exit 0,
#    two ok lines per tag; lightweight, annotated and prerelease tags alike

fixture sections
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

### Added

- an unreleased change

## [0.2.0] - 2026-12-01

### Fixed

- an older fix
EOF
g add CHANGELOG.md
g commit -q -m "0.2.0 section"
g tag v0.2.0
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.3.0-rc1] - 2026-12-19

### Fixed

- a prerelease fix

## [0.2.0] - 2026-12-01

### Fixed

- an older fix
EOF
g add CHANGELOG.md
g commit -q -m "0.3.0-rc1 section"
g tag -a -m "v0.3.0-rc1" v0.3.0-rc1
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.3.0] - 2026-12-20

### Added

- a feature

## [0.3.0-rc1] - 2026-12-19

### Fixed

- a prerelease fix

## [0.2.0] - 2026-12-01

### Fixed

- an older fix
EOF
g add CHANGELOG.md
g commit -q -m "0.3.0 section"
g tag v0.3.0

out="$(run_guard "$REPO")"
rc=$?
assert_eq "sections: exit 0" 0 "$rc"
assert_contains "sections: lightweight tag accepted" "ok      v0.2.0" "$out"
assert_contains "sections: annotated tag accepted" "ok      v0.3.0-rc1" "$out"
assert_contains "sections: prerelease tag accepted" "ok      v0.3.0" "$out"
assert_contains "sections: at-tag check reported" "ok      v0.2.0 (section present when the tag was cut)" "$out"
assert_eq "sections: exactly two ok lines per tag" 6 "$(grep -c '^ok ' <<<"$out")"

# ==============================================================================
# 1b. Tag names carrying ERE metacharacters match their heading literally
#     (build metadata with '+'), and a metacharacter cannot widen the match

fixture metachar-tags
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [1.2.3+build.1] - 2026-12-21

### Fixed

- a build-metadata fix
EOF
g add CHANGELOG.md
g commit -q -m "1.2.3+build.1 section"
g tag v1.2.3+build.1
out="$(run_guard "$REPO")"
rc=$?
assert_eq "metachar: exit 0 for a '+' tag with its heading" 0 "$rc"
assert_contains "metachar: '+' tag accepted" "ok      v1.2.3+build.1" "$out"
g tag 'v1.2.3|9.9.9'
out="$(run_guard "$REPO")"
rc=$?
assert_eq "metachar: '|' tag without its own heading fails" 1 "$rc"
assert_contains "metachar: '|' tag reported missing" "MISSING v1.2.3|9.9.9" "$out"

# ==============================================================================
# 2. A release cut while its changes still sit under [Unreleased]: the
#    section appears only in the working tree, so the at-tag check fails

fixture unreleased-at-tag
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

### Added

- a change that ships in 0.4.0
EOF
g add CHANGELOG.md
g commit -q -m "changes under Unreleased"
g tag v0.4.0
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.4.0] - 2026-12-21

### Added

- a change that ships in 0.4.0
EOF

out="$(run_guard "$REPO")"
rc=$?
assert_eq "unreleased at tag: exit 1" 1 "$rc"
assert_contains "unreleased at tag: working-tree section still ok" "ok      v0.4.0" "$out"
assert_contains "unreleased at tag: names the tag cut over Unreleased" \
    "MISSING v0.4.0 (no '## [0.4.0]' heading in CHANGELOG.md at the tagged commit: the release was cut while its changes were still under [Unreleased])" "$out"

# ==============================================================================
# 3. No section anywhere: both the HEAD and the at-tag checks fail

fixture no-section
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

### Added

- a change that ships in 0.5.0
EOF
g add CHANGELOG.md
g commit -q -m "changes under Unreleased"
g tag v0.5.0

out="$(run_guard "$REPO")"
rc=$?
assert_eq "no section: exit 1" 1 "$rc"
assert_contains "no section: names the missing heading at HEAD" \
    "MISSING v0.5.0 (no '## [0.5.0] - <date>' heading in CHANGELOG.md at HEAD)" "$out"
assert_contains "no section: names the missing heading at the tag" \
    "MISSING v0.5.0 (no '## [0.5.0]' heading in CHANGELOG.md at the tagged commit" "$out"

# ==============================================================================
# 4. A heading without the Keep a Changelog date does not count

fixture no-date
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.6.0]

### Added

- a feature
EOF
g add CHANGELOG.md
g commit -q -m "section without a date"
g tag v0.6.0

out="$(run_guard "$REPO")"
rc=$?
assert_eq "no date: exit 1" 1 "$rc"
assert_contains "no date: requires the dated heading" \
    "MISSING v0.6.0 (no '## [0.6.0] - <date>' heading in CHANGELOG.md at HEAD)" "$out"

# ==============================================================================
# 5. A tag on a commit that has no CHANGELOG.md at all: the working tree
#    has the section, the tagged commit cannot be read

fixture no-changelog-at-tag
echo "not a changelog" >"$REPO/note.txt"
g add note.txt
g commit -q -m "before the changelog existed"
g tag v0.7.0
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.7.0] - 2026-12-22

### Added

- a feature
EOF

out="$(run_guard "$REPO")"
rc=$?
assert_eq "no changelog at tag: exit 1" 1 "$rc"
assert_contains "no changelog at tag: working-tree section still ok" "ok      v0.7.0" "$out"
assert_contains "no changelog at tag: names the unreadable tag" \
    "MISSING v0.7.0 (cannot read CHANGELOG.md at the tagged commit" "$out"

# ==============================================================================
# 6. Tags that do not name a release (no v + digit) are ignored

fixture non-release-tags
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

## [0.8.0] - 2026-12-22

### Added

- a feature
EOF
g add CHANGELOG.md
g commit -q -m "0.8.0 section"
g tag v0.8.0
g tag verify
g tag vendor-2

out="$(run_guard "$REPO")"
rc=$?
assert_eq "non-release tags: exit 0" 0 "$rc"
assert_not_contains "non-release tags: verify is not a release tag" "verify" "$out"
assert_not_contains "non-release tags: vendor-2 is not a release tag" "vendor" "$out"
assert_eq "non-release tags: exactly the v0.8.0 lines reported" 2 "$(grep -c '^ok ' <<<"$out")"

# ==============================================================================
# 7. A repository with no release tags fails loudly rather than vacuously

fixture no-tags
cat >"$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]
EOF
g add CHANGELOG.md
g commit -q -m "changelog without release tags"
g tag verify

out="$(run_guard "$REPO")"
rc=$?
assert_eq "no tags: exit 1" 1 "$rc"
assert_contains "no tags: explains the failure" "no v-prefixed release tags found" "$out"

# ==============================================================================
# 8. A repository without CHANGELOG.md fails loudly

fixture no-changelog
out="$(run_guard "$REPO")"
rc=$?
assert_eq "no changelog: exit 1" 1 "$rc"
assert_contains "no changelog: explains the failure" "no CHANGELOG.md in" "$out"

# ==============================================================================
# 9. A directory that is not a git repository fails loudly too

NOT_A_REPO="$TMP/not-a-repo"
mkdir -p "$NOT_A_REPO"
cat >"$NOT_A_REPO/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]
EOF

out="$(run_guard "$NOT_A_REPO")"
rc=$?
assert_eq "not a repo: exit 1" 1 "$rc"
assert_contains "not a repo: explains the failure" "no v-prefixed release tags found" "$out"

# ==============================================================================
# 10. The real repository: every release tag has its changelog section,
#     at HEAD and at the tagged commit

out="$(run_guard)"
rc=$?
assert_eq "repo: every release tag has its changelog section (exit 0)" 0 "$rc"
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
