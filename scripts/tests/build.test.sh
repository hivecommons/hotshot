#!/usr/bin/env bash
# Test suite for scripts/build.sh.
#
# Hermetic: no swift toolchain needed. Each test copies build.sh and the
# committed Sources/HotshotCore/BuildVersion.swift into a temp project
# skeleton and runs it with a stubbed `swift` on PATH that records the
# version literal at build time, so the suite can assert what the binary
# was compiled with. Git fixtures cover the version computation (non-git,
# untagged, tagged, post-tag), the placeholder is restored after every run
# (so `git describe --dirty` never sees the stamp), a failed build still
# restores it, and a backup left by a killed run is recovered. --universal
# is covered too: the cross-arch swift invocation, the product landing in
# .build/release, and the same stamp/restore rules.
#
# Usage: bash scripts/tests/build.test.sh
set -u

BUILD="$(cd "$(dirname "$0")/.." && pwd)/build.sh"
REAL_VERSION_FILE="$(cd "$(dirname "$0")/../.." && pwd)/Sources/HotshotCore/BuildVersion.swift"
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

TMP="$(mktemp -d /tmp/hotshot-build-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

STUBS="$TMP/stubs"
LOG="$TMP/calls.log"
mkdir -p "$STUBS"

REAL_CP="$(command -v cp)"

# swift stub: `swift build -c release` records the version literal it was
# compiled with (the whole point of build.sh) and produces
# .build/release/hotshot in cwd. A --arch (universal) build instead produces
# the binary in a separate build tree and --show-bin-path names that tree,
# as SwiftPM does for cross-arch builds. SWIFT_UNIVERSAL_EMPTY=1 makes the
# --arch build succeed while placing no binary in that tree, so the guard
# on the product's existence is exercised too.
cat >"$STUBS/swift" <<EOF
#!/usr/bin/env bash
echo "swift \$*" >>"$LOG"
if [ "\${SWIFT_FAIL:-0}" = 1 ]; then
    echo "error: stubbed build failure" >&2
    exit 1
fi
echo "stamped \$(grep '^public let HOTSHOT_BUILD_VERSION = ' Sources/HotshotCore/BuildVersion.swift | cut -d'"' -f2)" >>"$LOG"
case " \$* " in
    *" --show-bin-path "*)
        echo "\$(pwd)/.build/universal/Release"
        exit 0
        ;;
    *" --arch "*)
        if [ "\${SWIFT_UNIVERSAL_EMPTY:-0}" != 1 ]; then
            mkdir -p .build/universal/Release
            printf 'UNIVERSAL' >.build/universal/Release/hotshot
            chmod +x .build/universal/Release/hotshot
        fi
        ;;
    *)
        mkdir -p .build/release
        printf 'BINARY' >.build/release/hotshot
        chmod +x .build/release/hotshot
        ;;
esac
EOF
chmod +x "$STUBS/swift"

make_project() { # $1 = dir; builds a minimal project skeleton around build.sh
    mkdir -p "$1/scripts" "$1/Sources/HotshotCore"
    "$REAL_CP" "$BUILD" "$1/scripts/build.sh"
    "$REAL_CP" "$REAL_VERSION_FILE" "$1/Sources/HotshotCore/BuildVersion.swift"
}

run_build() { # $1 = project dir; remaining args passed to build.sh
    local proj="$1"
    shift
    (cd "$proj" && env -i HOME="$TMP" PATH="$STUBS:/usr/bin:/bin" \
        BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" \
        SWIFT_FAIL="${SWIFT_FAIL:-0}" \
        SWIFT_UNIVERSAL_EMPTY="${SWIFT_UNIVERSAL_EMPTY:-0}" \
        bash scripts/build.sh "$@")
}

version_literal() { # $1 = BuildVersion.swift path
    grep '^public let HOTSHOT_BUILD_VERSION = ' "$1" | cut -d'"' -f2
}

stamped_from_log() { # version literal the stub swift compiled with
    grep '^stamped ' "$LOG" | tail -1 | cut -d' ' -f2-
}

git_in() { # $1 = dir; remaining args run as git there with a fixed identity
    local dir="$1"
    shift
    git -C "$dir" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false -c tag.gpgsign=false "$@"
}

# ==============================================================================
# non-git checkout: stamps 0.0.0, restores the placeholder
# ==============================================================================
PROJ="$TMP/proj"
make_project "$PROJ"
: >"$LOG"
out="$(run_build "$PROJ" 2>&1)"
rc=$?
assert_eq "build: exit 0" "0" "$rc"
grep -q "swift build -c release" "$LOG"
check "build: release build invoked" $?
assert_eq "build: non-git checkout stamps 0.0.0" "0.0.0" "$(stamped_from_log)"
assert_eq "restore: placeholder back after the build" "dev" "$(version_literal "$PROJ/Sources/HotshotCore/BuildVersion.swift")"
cmp -s "$PROJ/Sources/HotshotCore/BuildVersion.swift" "$REAL_VERSION_FILE"
check "restore: file identical to the committed one" $?
if [ -e "$PROJ/Sources/HotshotCore/BuildVersion.swift.bak" ]; then check "restore: no backup left" 1; else check "restore: no backup left" 0; fi
if [ -x "$PROJ/.build/release/hotshot" ]; then check "build: binary produced" 0; else check "build: binary produced" 1; fi
assert_contains "build: reports the version it stamped" "version 0.0.0" "$out"

# ==============================================================================
# git checkout: version follows git describe (v prefix stripped)
# ==============================================================================
PROJ4="$TMP/proj-git"
make_project "$PROJ4"
git_in "$PROJ4" init -q
git_in "$PROJ4" add -A
git_in "$PROJ4" commit -q -m initial
: >"$LOG"
run_build "$PROJ4" >/dev/null 2>&1
sha="$(git_in "$PROJ4" rev-parse --short HEAD)"
assert_eq "version: untagged checkout uses commit id" "$sha" "$(stamped_from_log)"

git_in "$PROJ4" tag v0.1.0
: >"$LOG"
run_build "$PROJ4" >/dev/null 2>&1
assert_eq "version: tagged checkout strips the v prefix" "0.1.0" "$(stamped_from_log)"

printf 'more' >"$PROJ4/extra.txt"
git_in "$PROJ4" add extra.txt
git_in "$PROJ4" commit -q -m second
: >"$LOG"
run_build "$PROJ4" >/dev/null 2>&1
case "$(stamped_from_log)" in
    0.1.0-1-g*) check "version: commits after the tag extend the version" 0 ;;
    *) check "version: commits after the tag extend the version" 1 ;;
esac

# ==============================================================================
# the stamp must not leak into git describe --dirty
# ==============================================================================
if git_in "$PROJ4" describe --tags --dirty | grep -q -- '-dirty'; then
    check "clean tree: stamp does not mark the checkout dirty" 1
else
    check "clean tree: stamp does not mark the checkout dirty" 0
fi

# ==============================================================================
# a run killed after stamping leaves the file stamped and the backup behind;
# the next build recovers the placeholder BEFORE computing the version, so
# the leftover stamp cannot leak a -dirty suffix into the stamped version
# ==============================================================================
sed 's|^public let HOTSHOT_BUILD_VERSION = ".*"$|public let HOTSHOT_BUILD_VERSION = "0.9.9-stale"|' "$REAL_VERSION_FILE" >"$PROJ4/Sources/HotshotCore/BuildVersion.swift"
cp "$REAL_VERSION_FILE" "$PROJ4/Sources/HotshotCore/BuildVersion.swift.bak"
: >"$LOG"
out="$(run_build "$PROJ4" 2>&1)"
rc=$?
assert_eq "crashed run: exit 0" "0" "$rc"
expected="$(git_in "$PROJ4" describe --tags | sed 's/^v//')"
assert_eq "crashed run: stale stamp discarded, clean version stamped" "$expected" "$(stamped_from_log)"
assert_contains "crashed run: reports the version it stamped" "version $expected" "$out"
cmp -s "$PROJ4/Sources/HotshotCore/BuildVersion.swift" "$REAL_VERSION_FILE"
check "crashed run: placeholder restored" $?
if [ -e "$PROJ4/Sources/HotshotCore/BuildVersion.swift.bak" ]; then check "crashed run: backup consumed" 1; else check "crashed run: backup consumed" 0; fi

# ==============================================================================
# failed build aborts and still restores the placeholder
# ==============================================================================
PROJ2="$TMP/proj-fail"
make_project "$PROJ2"
out="$(SWIFT_FAIL=1 run_build "$PROJ2" 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "build failure: non-zero exit" 0; else check "build failure: non-zero exit" 1; fi
assert_contains "build failure: prints the build error" "stubbed build failure" "$out"
assert_eq "build failure: placeholder restored" "dev" "$(version_literal "$PROJ2/Sources/HotshotCore/BuildVersion.swift")"
if [ -e "$PROJ2/Sources/HotshotCore/BuildVersion.swift.bak" ]; then check "build failure: no backup left" 1; else check "build failure: no backup left" 0; fi

# ==============================================================================
# a BuildVersion.swift without the literal fails before building
# ==============================================================================
PROJ5="$TMP/proj-noliteral"
make_project "$PROJ5"
printf 'public let SOMETHING_ELSE = "x"\n' >"$PROJ5/Sources/HotshotCore/BuildVersion.swift"
: >"$LOG"
out="$(run_build "$PROJ5" 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "no literal: non-zero exit" 0; else check "no literal: non-zero exit" 1; fi
if grep -q "^swift " "$LOG"; then check "no literal: build not invoked" 1; else check "no literal: build not invoked" 0; fi
assert_contains "no literal: names the missing literal" "HOTSHOT_BUILD_VERSION" "$out"

# ==============================================================================
# a tag with characters unsafe for the Swift literal / sed is refused
# ==============================================================================
PROJ6="$TMP/proj-badtag"
make_project "$PROJ6"
git_in "$PROJ6" init -q
git_in "$PROJ6" add -A
git_in "$PROJ6" commit -q -m initial
git_in "$PROJ6" tag 'v1&2'
: >"$LOG"
out="$(run_build "$PROJ6" 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "unsafe tag: non-zero exit" 0; else check "unsafe tag: non-zero exit" 1; fi
if grep -q "^swift " "$LOG"; then check "unsafe tag: build not invoked" 1; else check "unsafe tag: build not invoked" 0; fi
assert_eq "unsafe tag: placeholder untouched" "dev" "$(version_literal "$PROJ6/Sources/HotshotCore/BuildVersion.swift")"

# ==============================================================================
# --universal: one binary for arm64 and x86_64, placed where bundle.sh
# reads it (.build/release/hotshot); the version is stamped the same way
# ==============================================================================
PROJ7="$TMP/proj-universal"
make_project "$PROJ7"
git_in "$PROJ7" init -q
git_in "$PROJ7" add -A
git_in "$PROJ7" commit -q -m initial
git_in "$PROJ7" tag v0.1.0
: >"$LOG"
out="$(run_build "$PROJ7" --universal 2>&1)"
rc=$?
assert_eq "universal: exit 0" "0" "$rc"
grep -q "swift build -c release --arch arm64 --arch x86_64" "$LOG"
check "universal: cross-arch build invoked" $?
assert_eq "universal: product copied to .build/release" "UNIVERSAL" "$(cat "$PROJ7/.build/release/hotshot")"
assert_eq "universal: tagged checkout strips the v prefix" "0.1.0" "$(stamped_from_log)"
assert_contains "universal: reports the version it stamped" "version 0.1.0" "$out"
assert_eq "universal: placeholder back after the build" "dev" "$(version_literal "$PROJ7/Sources/HotshotCore/BuildVersion.swift")"

# A failed universal build aborts and still restores the placeholder.
: >"$LOG"
out="$(SWIFT_FAIL=1 run_build "$PROJ7" --universal 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "universal (build failure): non-zero exit" 0; else check "universal (build failure): non-zero exit" 1; fi
assert_eq "universal (build failure): placeholder restored" "dev" "$(version_literal "$PROJ7/Sources/HotshotCore/BuildVersion.swift")"

# A universal build that names a bin path with no binary in it is refused
# instead of copying a stale .build/release product over as the new one.
PROJ8="$TMP/proj-universal-empty"
make_project "$PROJ8"
: >"$LOG"
out="$(SWIFT_UNIVERSAL_EMPTY=1 run_build "$PROJ8" --universal 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "universal (no binary): non-zero exit" 0; else check "universal (no binary): non-zero exit" 1; fi
assert_contains "universal (no binary): names the missing product" "the universal build produced no binary at" "$out"
if [ -e "$PROJ8/.build/release/hotshot" ]; then check "universal (no binary): nothing copied to .build/release" 1; else check "universal (no binary): nothing copied to .build/release" 0; fi
assert_eq "universal (no binary): placeholder restored" "dev" "$(version_literal "$PROJ8/Sources/HotshotCore/BuildVersion.swift")"

# An unknown option is refused before the build runs.
: >"$LOG"
out="$(run_build "$PROJ7" --nonsense 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "unknown option: non-zero exit" 0; else check "unknown option: non-zero exit" 1; fi
if grep -q "^swift " "$LOG"; then check "unknown option: build not invoked" 1; else check "unknown option: build not invoked" 0; fi
assert_contains "unknown option: names the known options" "usage:" "$out"
assert_eq "unknown option: placeholder restored" "dev" "$(version_literal "$PROJ7/Sources/HotshotCore/BuildVersion.swift")"

# ==============================================================================
echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
