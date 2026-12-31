#!/usr/bin/env bash
# Test suite for scripts/bundle.sh.
#
# Hermetic: no Xcode/swift toolchain and no writable /Applications are needed.
# Each test copies bundle.sh into a temp project skeleton and runs it with
# stubbed external tools (swift, pgrep, kill, open, sleep) on PATH. cp and rm
# are wrapped so the --install branch's writes to /Applications are captured
# in a log instead of touching the real system.
#
# Usage: bash scripts/tests/bundle.test.sh
set -u

BUNDLER="$(cd "$(dirname "$0")/.." && pwd)/bundle.sh"
BUILD_SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/build.sh"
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

TMP="$(mktemp -d /tmp/hotshot-bundle-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

STUBS="$TMP/stubs"
LOG="$TMP/calls.log"
mkdir -p "$STUBS"

REAL_CP="$(command -v cp)"
REAL_RM="$(command -v rm)"

# swift stub: `swift build -c release` produces .build/release/hotshot in cwd
# and records the version literal scripts/build.sh stamped in (so the suite
# can assert the binary and the Info.plist carry the same version). A
# --arch (universal) build instead produces the binary in a separate build
# tree and --show-bin-path names that tree, as SwiftPM does.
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
        mkdir -p .build/universal/Release
        printf 'UNIVERSAL' >.build/universal/Release/hotshot
        chmod +x .build/universal/Release/hotshot
        ;;
    *)
        mkdir -p .build/release
        printf 'BINARY' >.build/release/hotshot
        chmod +x .build/release/hotshot
        ;;
esac
EOF

# cp/rm wrappers: divert anything touching /Applications into the log,
# delegate everything else to the real tools so the bundle gets built.
cat >"$STUBS/cp" <<EOF
#!/usr/bin/env bash
case "\$*" in
    */Applications*)
        echo "cp \$*" >>"$LOG"
        exit 0
        ;;
esac
exec "$REAL_CP" "\$@"
EOF

cat >"$STUBS/rm" <<EOF
#!/usr/bin/env bash
case "\$*" in
    */Applications*)
        echo "rm \$*" >>"$LOG"
        exit 0
        ;;
esac
exec "$REAL_RM" "\$@"
EOF

# pgrep stub: PGREP_PID simulates a running hotshot instance.
cat >"$STUBS/pgrep" <<EOF
#!/usr/bin/env bash
echo "pgrep \$*" >>"$LOG"
if [ -n "\${PGREP_PID:-}" ]; then
    echo "\$PGREP_PID"
    exit 0
fi
exit 1
EOF

for t in kill open sleep; do
    cat >"$STUBS/$t" <<EOF
#!/usr/bin/env bash
echo "$t \$*" >>"$LOG"
exit 0
EOF
done
chmod +x "$STUBS"/*

# kill is a bash builtin and would bypass the PATH stub (and signal a real
# pid); BASH_ENV disables the builtin in the non-interactive shell running
# bundle.sh so the stub is used instead.
BASHENV="$TMP/bashenv"
echo 'enable -n kill' >"$BASHENV"
[ -n "${HOTSHOT_COVERAGE_RC:-}" ] && cat "$HOTSHOT_COVERAGE_RC" >> "$BASHENV"

make_project() { # $1 = dir; builds a minimal project skeleton around bundle.sh
    mkdir -p "$1/scripts" "$1/resources" "$1/Sources/HotshotCore"
    "$REAL_CP" "$BUNDLER" "$1/scripts/bundle.sh"
    "$REAL_CP" "$BUILD_SCRIPT" "$1/scripts/build.sh"
    "$REAL_CP" "$REAL_VERSION_FILE" "$1/Sources/HotshotCore/BuildVersion.swift"
    printf 'ICONDATA' >"$1/resources/AppIcon.icns"
}

run_bundle() { # $1 = project dir; remaining args passed to bundle.sh
    local proj="$1"
    shift
    (cd "$proj" && env -i HOME="$TMP" PATH="$STUBS:/usr/bin:/bin" \
        BASH_ENV="$BASHENV" \
        PGREP_PID="${PGREP_PID:-}" SWIFT_FAIL="${SWIFT_FAIL:-0}" \
        bash scripts/bundle.sh "$@")
}

# ==============================================================================
# default (no --install): bundle layout and Info.plist
# ==============================================================================
PROJ="$TMP/proj"
make_project "$PROJ"
: >"$LOG"
out="$(run_bundle "$PROJ" 2>&1)"
rc=$?
assert_eq "bundle: exit 0" "0" "$rc"

APP="$PROJ/Hotshot.app"
if [ -x "$APP/Contents/MacOS/hotshot" ]; then check "bundle: executable installed at Contents/MacOS/hotshot" 0; else check "bundle: executable installed at Contents/MacOS/hotshot" 1; fi
assert_eq "bundle: binary content copied from build output" "BINARY" "$(cat "$APP/Contents/MacOS/hotshot")"
if [ -f "$APP/Contents/Resources/AppIcon.icns" ]; then check "bundle: AppIcon.icns copied into Resources" 0; else check "bundle: AppIcon.icns copied into Resources" 1; fi

PLIST="$(cat "$APP/Contents/Info.plist")"
assert_contains "plist: bundle identifier" "<string>io.hivecommons.hotshot</string>" "$PLIST"
assert_contains "plist: executable name matches copied binary" "<string>hotshot</string>" "$PLIST"
assert_contains "plist: menu-bar app (LSUIElement)" "<key>LSUIElement</key>" "$PLIST"
assert_contains "plist: Apple Events usage description present" "NSAppleEventsUsageDescription" "$PLIST"
assert_contains "plist: icon file key" "<string>AppIcon</string>" "$PLIST"
assert_contains "plist: package type APPL" "<string>APPL</string>" "$PLIST"
if command -v xmllint >/dev/null 2>&1; then
    xmllint --noout "$APP/Contents/Info.plist"
    check "plist: well-formed XML (xmllint)" $?
fi

grep -q "swift build -c release" "$LOG"
check "bundle: release build invoked" $?
assert_contains "bundle: prints install hint when not installing" "--install" "$out"
if grep -q "^open " "$LOG"; then check "bundle: does not launch app without --install" 1; else check "bundle: does not launch app without --install" 0; fi
if grep -q "^cp -R .*/Applications" "$LOG"; then check "bundle: does not copy to /Applications without --install" 1; else check "bundle: does not copy to /Applications without --install" 0; fi

# Rebuild replaces a stale bundle rather than layering onto it.
STALE="$APP/Contents/MacOS/stale-file"
mkdir -p "$APP/Contents/MacOS"
printf 'stale' >"$STALE"
run_bundle "$PROJ" >/dev/null 2>&1
rc=$?
assert_eq "rebuild: exit 0" "0" "$rc"
if [ -e "$STALE" ]; then check "rebuild: stale bundle contents removed" 1; else check "rebuild: stale bundle contents removed" 0; fi

# ==============================================================================
# version stamping: untagged, tagged, dirty and non-git checkouts
# ==============================================================================
plist_value() { # $1 = plist path, $2 = key
    grep -A1 "<key>$2</key>" "$1" | sed -n 's|.*<string>\(.*\)</string>.*|\1|p'
}

assert_eq "version: non-git checkout falls back to 0.0.0 (CFBundleVersion)" "0.0.0" "$(plist_value "$APP/Contents/Info.plist" CFBundleVersion)"
assert_eq "version: non-git checkout falls back to 0.0.0 (CFBundleShortVersionString)" "0.0.0" "$(plist_value "$APP/Contents/Info.plist" CFBundleShortVersionString)"

git_in() { # $1 = dir; remaining args run as git there with a fixed identity
    local dir="$1"
    shift
    git -C "$dir" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false -c tag.gpgsign=false "$@"
}

PROJ4="$TMP/proj-git"
make_project "$PROJ4"
git_in "$PROJ4" init -q
git_in "$PROJ4" add -A
git_in "$PROJ4" commit -q -m initial
run_bundle "$PROJ4" >/dev/null 2>&1
PL="$PROJ4/Hotshot.app/Contents/Info.plist"
sha="$(git_in "$PROJ4" rev-parse --short HEAD)"
assert_eq "version: untagged checkout uses commit id (CFBundleVersion)" "$sha" "$(plist_value "$PL" CFBundleVersion)"
assert_eq "version: untagged checkout short version is 0.0.0" "0.0.0" "$(plist_value "$PL" CFBundleShortVersionString)"

git_in "$PROJ4" tag v0.1.0
run_bundle "$PROJ4" >/dev/null 2>&1
assert_eq "version: tagged checkout strips the v prefix (CFBundleVersion)" "0.1.0" "$(plist_value "$PL" CFBundleVersion)"
assert_eq "version: tagged checkout (CFBundleShortVersionString)" "0.1.0" "$(plist_value "$PL" CFBundleShortVersionString)"

printf 'more' >"$PROJ4/extra.txt"
git_in "$PROJ4" add extra.txt
git_in "$PROJ4" commit -q -m second
run_bundle "$PROJ4" >/dev/null 2>&1
assert_eq "version: commits after the tag keep the semver short version" "0.1.0" "$(plist_value "$PL" CFBundleShortVersionString)"
assert_contains "version: commits after the tag extend CFBundleVersion" "0.1.0-1-g" "$(plist_value "$PL" CFBundleVersion)"

# The binary and the Info.plist must carry the same version: bundle.sh
# builds through scripts/build.sh, which stamps the same git describe string
# into Sources/HotshotCore/BuildVersion.swift before compiling.
stamped="$(grep '^stamped ' "$LOG" | tail -1 | cut -d' ' -f2-)"
assert_eq "version: binary stamped with the same version as the plist" "$(plist_value "$PL" CFBundleVersion)" "$stamped"
cmp -s "$PROJ4/Sources/HotshotCore/BuildVersion.swift" "$REAL_VERSION_FILE"
check "version: BuildVersion.swift restored to the committed placeholder" $?
if [ -e "$PROJ4/Sources/HotshotCore/BuildVersion.swift.bak" ]; then check "version: stamp backup removed after bundling" 1; else check "version: stamp backup removed after bundling" 0; fi

# ==============================================================================
# failed build aborts before bundling (set -e)
# ==============================================================================
PROJ2="$TMP/proj-fail"
make_project "$PROJ2"
out="$(SWIFT_FAIL=1 run_bundle "$PROJ2" 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "build failure: non-zero exit" 0; else check "build failure: non-zero exit" 1; fi
if [ -e "$PROJ2/Hotshot.app" ]; then check "build failure: no bundle created" 1; else check "build failure: no bundle created" 0; fi

# ==============================================================================
# --install: no running instance
# ==============================================================================
PROJ3="$TMP/proj-install"
make_project "$PROJ3"
: >"$LOG"
out="$(run_bundle "$PROJ3" --install 2>&1)"
rc=$?
assert_eq "--install: exit 0" "0" "$rc"
grep -q "^rm -rf /Applications/Hotshot.app" "$LOG"
check "--install: removes previous /Applications bundle" $?
grep -q "^cp -R $PROJ3/Hotshot.app /Applications/" "$LOG"
check "--install: copies fresh bundle to /Applications" $?
grep -q "^open /Applications/Hotshot.app" "$LOG"
check "--install: relaunches installed app" $?
if grep -q "^kill " "$LOG"; then check "--install: no kill when nothing is running" 1; else check "--install: no kill when nothing is running" 0; fi
assert_contains "--install: reports success" "Installed and relaunched" "$out"

# ==============================================================================
# --install: running instance is stopped first
# ==============================================================================
: >"$LOG"
out="$(PGREP_PID=99999242 run_bundle "$PROJ3" --install 2>&1)"
rc=$?
assert_eq "--install (running): exit 0" "0" "$rc"
grep -q "^kill 99999242" "$LOG"
check "--install (running): kills the running instance by pid" $?
assert_contains "--install (running): reports the stop" "Stopping running hotshot (pid 99999242)" "$out"
grep -q "^open /Applications/Hotshot.app" "$LOG"
check "--install (running): still relaunches after kill" $?

# kill ordering: the app must be stopped before the new bundle is copied in.
kill_line="$(grep -n "^kill " "$LOG" | cut -d: -f1 | head -1)"
cp_line="$(grep -n "^cp -R .*/Applications/" "$LOG" | cut -d: -f1 | head -1)"
if [ -n "$kill_line" ] && [ -n "$cp_line" ] && [ "$kill_line" -lt "$cp_line" ]; then
    check "--install (running): kill happens before install copy" 0
else
    check "--install (running): kill happens before install copy" 1
fi

# ==============================================================================
# --universal: forwarded to scripts/build.sh (the cross-arch swift build),
# usable alone or with --install
# ==============================================================================
PROJ5="$TMP/proj-universal"
make_project "$PROJ5"
: >"$LOG"
out="$(run_bundle "$PROJ5" --universal 2>&1)"
rc=$?
assert_eq "--universal: exit 0" "0" "$rc"
grep -q "swift build -c release --arch arm64 --arch x86_64" "$LOG"
check "--universal: cross-arch build forwarded to build.sh" $?
assert_eq "--universal: universal binary bundled" "UNIVERSAL" "$(cat "$PROJ5/Hotshot.app/Contents/MacOS/hotshot")"
assert_contains "--universal: prints install hint when not installing" "--install" "$out"
if grep -q "^open " "$LOG"; then check "--universal: does not launch app without --install" 1; else check "--universal: does not launch app without --install" 0; fi

: >"$LOG"
out="$(run_bundle "$PROJ5" --universal --install 2>&1)"
rc=$?
assert_eq "--universal --install: exit 0" "0" "$rc"
grep -q "^cp -R $PROJ5/Hotshot.app /Applications/" "$LOG"
check "--universal --install: copies fresh bundle to /Applications" $?
assert_eq "--universal --install: universal binary bundled" "UNIVERSAL" "$(cat "$PROJ5/Hotshot.app/Contents/MacOS/hotshot")"

# An unknown option is refused before the build runs.
: >"$LOG"
out="$(run_bundle "$PROJ5" --nonsense 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "unknown option: non-zero exit" 0; else check "unknown option: non-zero exit" 1; fi
if grep -q "^swift " "$LOG"; then check "unknown option: build not invoked" 1; else check "unknown option: build not invoked" 0; fi
assert_contains "unknown option: names the known options" "known: --install, --universal" "$out"

# ==============================================================================
echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
