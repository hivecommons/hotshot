#!/usr/bin/env bash
# Test suite for scripts/release-macos.sh.
#
# Hermetic: no macOS, no Xcode, no network and no real GitHub are touched.
# Each test copies build.sh, bundle.sh and release-macos.sh into a temp git
# project (tagged like a release checkout) and runs release-macos.sh with
# stubbed external tools on PATH: swift (produces a binary and records the
# stamped version), ditto (writes the zip), lipo (claims both
# architectures), shasum (real digest of the stub zip), security, codesign,
# xcrun and gh (record their arguments; gh simulates "release exists" and
# serves a per-release body from files the tests touch), and base64 (fails if
# called — the script must decode secrets with openssl, whose flags match on
# macOS and Linux, not the platform base64 whose long options differ).
#
# Usage: bash scripts/tests/release-macos.test.sh
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"
RELEASER="$HERE/release-macos.sh"
BUNDLER="$HERE/bundle.sh"
BUILD_SCRIPT="$HERE/build.sh"
REAL_VERSION_FILE="$(cd "$HERE/.." && pwd)/Sources/HotshotCore/BuildVersion.swift"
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
            ;;
        *) check "$1" 0 ;;
    esac
}

TMP="$(mktemp -d /tmp/hotshot-release-macos-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

STUBS="$TMP/stubs"
LOG="$TMP/calls.log"
STATE="$TMP/state"
mkdir -p "$STUBS" "$STATE"
: >"$LOG"

# swift stub: a universal build writes the binary where build.sh's
# --show-bin-path says, a plain build into .build/release; both record the
# version literal scripts/build.sh stamped in (so the suite can assert the
# binary and the Info.plist carry the same version).
cat >"$STUBS/swift" <<EOF
#!/usr/bin/env bash
echo "swift \$*" >>"$LOG"
if [ "\${SWIFT_FAIL:-0}" = 1 ]; then
    echo "error: stubbed build failure" >&2
    exit 1
fi
case " \$* " in
    *" --show-bin-path "*)
        echo "\$(pwd)/.build/apple/Products/Release"
        exit 0
        ;;
    *" --arch "*)
        echo "stamped \$(grep '^public let HOTSHOT_BUILD_VERSION = ' Sources/HotshotCore/BuildVersion.swift | cut -d'"' -f2)" >>"$LOG"
        mkdir -p .build/apple/Products/Release
        printf 'UNIVERSAL-BINARY' >.build/apple/Products/Release/hotshot
        chmod +x .build/apple/Products/Release/hotshot
        ;;
    *)
        echo "stamped \$(grep '^public let HOTSHOT_BUILD_VERSION = ' Sources/HotshotCore/BuildVersion.swift | cut -d'"' -f2)" >>"$LOG"
        mkdir -p .build/release
        printf 'BINARY' >.build/release/hotshot
        chmod +x .build/release/hotshot
        ;;
esac
EOF

# ditto stub: -c writes a zip file with fixed bytes (so shasum has something
# real to digest), -x extracts a Hotshot.app skeleton.
cat >"$STUBS/ditto" <<EOF
#!/usr/bin/env bash
echo "ditto \$*" >>"$LOG"
case " \$* " in
    *" -c "*)
        out="\${@: -1}"
        printf 'ZIP-OF-HOTSHOT-APP' >"\$out"
        ;;
    *" -x "*)
        dir="\${@: -1}"
        mkdir -p "\$dir/Hotshot.app/Contents/MacOS"
        printf 'UNIVERSAL-BINARY' >"\$dir/Hotshot.app/Contents/MacOS/hotshot"
        chmod +x "\$dir/Hotshot.app/Contents/MacOS/hotshot"
        ;;
    *)
        echo "ditto: stubbed unsupported arguments: \$*" >&2
        exit 1
        ;;
esac
EOF

# lipo stub: -archs prints both architectures, or just one when LIPO_ARCHS
# is overridden (to test the not-universal failure).
cat >"$STUBS/lipo" <<EOF
#!/usr/bin/env bash
echo "lipo \$*" >>"$LOG"
echo "\${LIPO_ARCHS:-x86_64 arm64}"
EOF

# security stub: always succeeds and records its arguments (the real import
# would need a certificate). `import` also records the imported file's size,
# so the suite can pin that the decoded certificate is non-empty: OpenSSL 3's
# `base64 -d` discards a final input line with no trailing newline (exit 0,
# no output), so a `printf '%s'` decode would import an empty sign.p12.
cat >"$STUBS/security" <<EOF
#!/usr/bin/env bash
echo "security \$*" >>"$LOG"
if [ "\$1" = "import" ]; then
    echo "security-import-bytes \$(wc -c <"\$2")" >>"$LOG"
fi
exit 0
EOF

# codesign stub: --verify fails when CODESIGN_VERIFY_FAIL=1.
cat >"$STUBS/codesign" <<EOF
#!/usr/bin/env bash
echo "codesign \$*" >>"$LOG"
if [ "\${CODESIGN_VERIFY_FAIL:-0}" = 1 ] && [[ " \$* " == *" --verify "* ]]; then
    echo "codesign: stubbed verification failure" >&2
    exit 1
fi
exit 0
EOF

# xcrun stub: notarytool submit/staple succeed and are recorded. `submit`
# also records the --key file's size, so the suite can pin that the decoded
# notary key is non-empty (see the security stub's note).
cat >"$STUBS/xcrun" <<EOF
#!/usr/bin/env bash
echo "xcrun \$*" >>"$LOG"
if [ "\$1 \$2" = "notarytool submit" ]; then
    prev=""
    for a in "\$@"; do
        if [ "\$prev" = "--key" ]; then
            echo "notarytool-key-bytes \$(wc -c <"\$a")" >>"$LOG"
        fi
        prev="\$a"
    done
fi
exit 0
EOF

# base64 stub: fails if called. The macOS runner's BSD base64 supports none
# of GNU's long options, so release-macos.sh must decode the signing and
# notary secrets with `openssl base64 -d`, whose flags match on both
# platforms. A call that reaches this stub is a regression the Linux suite
# would otherwise not catch, because GNU base64 accepts --decode.
cat >"$STUBS/base64" <<EOF
#!/usr/bin/env bash
echo "base64 \$*" >>"$LOG"
echo "base64: release-macos.sh must decode with openssl base64 -d, not the platform base64 (BSD base64 has no --decode)" >&2
exit 1
EOF

# gh stub: records arguments plus the contents of any --notes-file.
# "release view" succeeds only once "release create" (or a test) has touched
# $STATE/release-exists; a --json body read serves $STATE/release-body.
cat >"$STUBS/gh" <<EOF
#!/usr/bin/env bash
echo "gh \$*" >>"$LOG"
notes=""
prev=""
for a in "\$@"; do
    if [ "\$prev" = "--notes-file" ]; then notes="\$a"; fi
    prev="\$a"
done
if [ -n "\$notes" ]; then
    { echo "--- file \$notes ---"; cat "\$notes"; echo "--- end file ---"; } >>"$LOG"
fi
case "\$1 \$2" in
    "release view")
        if [ -e "$STATE/release-exists" ]; then
            if [ -e "$STATE/view-fails" ]; then exit 1; fi
            case "\$*" in
                *"--json body"*)
                    if [ -e "$STATE/body-fails" ]; then exit 1; fi
                    if [ -e "$STATE/release-body" ]; then cat "$STATE/release-body"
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
    "release create")
        if [ -e "$STATE/create-fails" ]; then exit 1; fi
        touch "$STATE/release-exists"
        echo "created"
        exit 0
        ;;
    "release upload")
        if [ -e "$STATE/upload-fails" ]; then
            echo "gh: stubbed upload failure" >&2
            exit 1
        fi
        exit 0
        ;;
    "release edit")
        if [ -e "$STATE/edit-fails" ]; then exit 1; fi
        exit 0
        ;;
esac
exit 0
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

# A project skeleton around the three scripts, tagged v0.2.2 like a checkout
# of a release tag: bundle.sh's `git describe` then reports v0.2.2 exactly,
# so the built app's Info.plist carries 0.2.2. The CHANGELOG carries the
# matching released section, as scripts/changelog-tags.sh requires of every
# tag, so the create-if-missing fallback can publish it as the notes.
make_project() { # $1 = dir
    mkdir -p "$1/scripts" "$1/resources" "$1/Sources/HotshotCore"
    cp "$RELEASER" "$1/scripts/release-macos.sh"
    cp "$BUNDLER" "$1/scripts/bundle.sh"
    cp "$BUILD_SCRIPT" "$1/scripts/build.sh"
    cp "$REAL_VERSION_FILE" "$1/Sources/HotshotCore/BuildVersion.swift"
    printf 'ICONDATA' >"$1/resources/AppIcon.icns"
    cat >"$1/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

### Fixed

- unreleased entry

## [0.2.2] - 2026-12-22

### Fixed

- released fix one

## [0.2.1] - 2026-12-01

### Fixed

- older fix
EOF
    git_in "$1" init -q
    git_in "$1" add -A
    git_in "$1" commit -q -m "release checkout"
    git_in "$1" tag v0.2.2
}

run_release() { # $1 = project dir; remaining args passed to release-macos.sh
    local proj="$1"
    shift
    (cd "$proj" && env -i HOME="$TMP" PATH="$STUBS:/usr/bin:/bin" \
        BASH_ENV="$BASHENV" \
        HOTSHOT_REPO="${HOTSHOT_REPO:-hivecommons/hotshot}" \
        HOTSHOT_TAG="${HOTSHOT_TAG:-}" \
        HOTSHOT_MACOS_SIGNING_P12="${HOTSHOT_MACOS_SIGNING_P12:-}" \
        HOTSHOT_MACOS_SIGNING_PASSWORD="${HOTSHOT_MACOS_SIGNING_PASSWORD:-}" \
        HOTSHOT_MACOS_SIGNING_IDENTITY="${HOTSHOT_MACOS_SIGNING_IDENTITY:-}" \
        HOTSHOT_NOTARY_KEY="${HOTSHOT_NOTARY_KEY:-}" \
        HOTSHOT_NOTARY_KEY_ID="${HOTSHOT_NOTARY_KEY_ID:-}" \
        HOTSHOT_NOTARY_ISSUER="${HOTSHOT_NOTARY_ISSUER:-}" \
        SWIFT_FAIL="${SWIFT_FAIL:-0}" \
        CODESIGN_VERIFY_FAIL="${CODESIGN_VERIFY_FAIL:-0}" \
        LIPO_ARCHS="${LIPO_ARCHS:-}" \
        bash scripts/release-macos.sh "$@")
}

PROJ="$TMP/proj"
make_project "$PROJ"

# ==============================================================================
# happy path: universal build, checksum, upload, not-signed note
# ==============================================================================
: >"$LOG"
rm -f "$STATE/release-exists"
out="$(run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
assert_eq "release: exit 0" "0" "$rc"
log="$(cat "$LOG")"
assert_contains "release: says which tag it is building" "Building the universal app for v0.2.2" "$out"
assert_contains "release: universal swift build (arm64 + x86_64)" "swift build -c release --arch arm64 --arch x86_64" "$log"
assert_contains "release: universal product located via --show-bin-path" " --show-bin-path" "$log"
assert_eq "release: universal binary bundled" "UNIVERSAL-BINARY" "$(cat "$PROJ/Hotshot.app/Contents/MacOS/hotshot")"
assert_contains "release: app zipped with ditto --keepParent" "ditto -c -k --keepParent Hotshot.app hotshot-0.2.2-macos.zip" "$log"
assert_contains "release: release created when missing" "release create v0.2.2" "$log"
assert_contains "release: created with the CHANGELOG section as notes" "- released fix one" "$(sed -n '/--- file /,/^--- end file ---/p' "$LOG")"
assert_not_contains "release: created notes exclude [Unreleased] entries" "unreleased entry" "$(sed -n '/--- file /,/^--- end file ---/p' "$LOG")"
assert_contains "release: zip and checksum uploaded with --clobber" "release upload v0.2.2 hotshot-0.2.2-macos.zip hotshot-0.2.2-macos.zip.sha256 --clobber" "$log"
assert_contains "release: reports the attachment" "attached hotshot-0.2.2-macos.zip" "$out"

# The checksum file is the real shasum of the zip the stub ditto wrote.
zip_bytes="$(cat "$PROJ/hotshot-0.2.2-macos.zip")"
want_digest="$(printf '%s' "$zip_bytes" | /usr/bin/shasum -a 256 | cut -d' ' -f1)"
assert_eq "release: checksum file holds the zip's digest" "$want_digest  hotshot-0.2.2-macos.zip" "$(cat "$PROJ/hotshot-0.2.2-macos.zip.sha256")"

# No signing secrets: no codesign call, and the not-signed note is appended.
if grep -q "^codesign " "$LOG"; then check "release (unsigned): app not signed" 1; else check "release (unsigned): app not signed" 0; fi
assert_contains "release (unsigned): note appended to the release notes" "appended the not-signed note" "$out"
assert_contains "release (unsigned): note names the zip" "hotshot-0.2.2-macos.zip" "$(sed -n '/--- file /,/^--- end file ---/p' "$LOG")"
assert_contains "release (unsigned): note says plainly it is not signed" "not signed" "$(sed -n '/--- file /,/^--- end file ---/p' "$LOG")"
assert_contains "release (unsigned): note explains what macOS shows" "cannot verify the developer" "$(sed -n '/--- file /,/^--- end file ---/p' "$LOG")"
assert_contains "release (unsigned): note keeps the curated body" "curated notes" "$(sed -n '/--- file /,/^--- end file ---/p' "$LOG")"

# The binary inside the zip and the Info.plist carry the tag's version.
assert_contains "release: Info.plist carries the tag version" "<string>0.2.2</string>" "$(cat "$PROJ/Hotshot.app/Contents/Info.plist")"

# ==============================================================================
# the tag comes from HOTSHOT_TAG too, and a release that exists is not recreated
# ==============================================================================
: >"$LOG"
out="$(HOTSHOT_TAG=v0.2.2 run_release "$PROJ" 2>&1)"
rc=$?
assert_eq "release (env tag): exit 0" "0" "$rc"
log="$(cat "$LOG")"
if grep -q "release create" "$log"; then check "release (env tag): existing release not recreated" 1; else check "release (env tag): existing release not recreated" 0; fi

# ==============================================================================
# an app without the executable is refused before the version check
# ==============================================================================
PROJ_NOEXE="$TMP/proj-noexe"
make_project "$PROJ_NOEXE"
printf '#!/bin/bash\nmkdir -p Hotshot.app/Contents\n' >"$PROJ_NOEXE/scripts/bundle.sh"
: >"$LOG"
out="$(run_release "$PROJ_NOEXE" v0.2.2 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "no executable: non-zero exit" 0; else check "no executable: non-zero exit" 1; fi
assert_contains "no executable: names the missing executable" "Hotshot.app/Contents/MacOS/hotshot is missing or not executable" "$out"
if grep -q "release upload" "$LOG"; then check "no executable: nothing uploaded" 1; else check "no executable: nothing uploaded" 0; fi

# ==============================================================================
# the not-signed note is not appended when the body already has it
# ==============================================================================
printf 'curated notes\n\n#### The Hotshot.app download is not signed\n\nalready there\n' >"$STATE/release-body"
: >"$LOG"
out="$(run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
assert_eq "release (note present): exit 0" "0" "$rc"
if grep -q "release edit" "$LOG"; then check "release (note present): body not edited again" 1; else check "release (note present): body not edited again" 0; fi
rm -f "$STATE/release-body"

# ==============================================================================
# a body that cannot be read warns instead of failing the release
# ==============================================================================
touch "$STATE/body-fails"
: >"$LOG"
out="$(run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
assert_eq "release (body unreadable): exit 0" "0" "$rc"
assert_contains "release (body unreadable): warns with the runbook" "WARN: could not read the v0.2.2 release body" "$out"
rm -f "$STATE/body-fails"

# a failed note edit warns instead of failing the release
touch "$STATE/edit-fails"
: >"$LOG"
out="$(run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
assert_eq "release (edit fails): exit 0" "0" "$rc"
assert_contains "release (edit fails): warns with the runbook" "WARN: could not append the not-signed note" "$out"
rm -f "$STATE/edit-fails"

# ==============================================================================
# a bad tag is refused before anything runs
# ==============================================================================
: >"$LOG"
out="$(run_release "$PROJ" 0.2.2 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "tag (no v prefix): non-zero exit" 0; else check "tag (no v prefix): non-zero exit" 1; fi
assert_contains "tag (no v prefix): names the tag" "'0.2.2' is not v<major>.<minor>.<patch>" "$out"
if grep -q "^swift " "$LOG"; then check "tag (no v prefix): build not invoked" 1; else check "tag (no v prefix): build not invoked" 0; fi

: >"$LOG"
out="$(run_release "$PROJ" 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "tag (missing): non-zero exit" 0; else check "tag (missing): non-zero exit" 1; fi
assert_contains "tag (missing): names the tag" "'' is not v<major>.<minor>.<patch>" "$out"

out="$(run_release "$PROJ" v0.2.2-rc1 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "tag (suffix): non-zero exit" 0; else check "tag (suffix): non-zero exit" 1; fi
assert_contains "tag (suffix): names the tag" "'v0.2.2-rc1' is not v<major>.<minor>.<patch>" "$out"

# ==============================================================================
# a build failure fails the release before any upload
# ==============================================================================
PROJ2="$TMP/proj-fail"
make_project "$PROJ2"
: >"$LOG"
rm -f "$STATE/release-exists"
out="$(SWIFT_FAIL=1 run_release "$PROJ2" v0.2.2 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "build failure: non-zero exit" 0; else check "build failure: non-zero exit" 1; fi
if grep -q "release upload" "$LOG"; then check "build failure: nothing uploaded" 1; else check "build failure: nothing uploaded" 0; fi

# ==============================================================================
# the built app must carry the tag's version
# ==============================================================================
: >"$LOG"
rm -f "$STATE/release-exists"
out="$(run_release "$PROJ" v0.3.0 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "version mismatch: non-zero exit" 0; else check "version mismatch: non-zero exit" 1; fi
assert_contains "version mismatch: names both versions" "reports version '0.2.2', not the tag's '0.3.0'" "$out"
if grep -q "release upload" "$LOG"; then check "version mismatch: nothing uploaded" 1; else check "version mismatch: nothing uploaded" 0; fi

# ==============================================================================
# the binary must be universal: missing arm64 and missing x86_64 both fail
# ==============================================================================
: >"$LOG"
rm -f "$STATE/release-exists"
out="$(LIPO_ARCHS="x86_64" run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "lipo (no arm64): non-zero exit" 0; else check "lipo (no arm64): non-zero exit" 1; fi
assert_contains "lipo (no arm64): names the missing architecture" "no arm64 for Apple silicon" "$out"

: >"$LOG"
rm -f "$STATE/release-exists"
out="$(LIPO_ARCHS="arm64" run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "lipo (no x86_64): non-zero exit" 0; else check "lipo (no x86_64): non-zero exit" 1; fi
assert_contains "lipo (no x86_64): names the missing architecture" "no x86_64 for Intel" "$out"
if grep -q "release upload" "$LOG"; then check "lipo (no x86_64): nothing uploaded" 1; else check "lipo (no x86_64): nothing uploaded" 0; fi

# ==============================================================================
# signing: all three secrets sign the app and skip the not-signed note
# ==============================================================================
: >"$LOG"
rm -f "$STATE/release-exists"
out="$(HOTSHOT_MACOS_SIGNING_P12=aGVsbG8= HOTSHOT_MACOS_SIGNING_PASSWORD=pw \
    HOTSHOT_MACOS_SIGNING_IDENTITY='Developer ID Application: Hive Commons' \
    run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
assert_eq "signing: exit 0" "0" "$rc"
log="$(cat "$LOG")"
assert_contains "signing: certificate imported into a throwaway keychain" "security import" "$log"
assert_contains "signing: keychain partition list set" "security set-key-partition-list" "$log"
assert_contains "signing: app signed with the identity" "codesign --force --timestamp --options runtime --keychain" "$log"
assert_contains "signing: signature verified" "codesign --verify --strict Hotshot.app" "$log"
assert_contains "signing: reports the signature" "signed Hotshot.app with 'Developer ID Application: Hive Commons'" "$out"
assert_eq "signing: decoded certificate is non-empty (aGVsbG8= is 5 bytes; empty means the decode dropped the newline-less line)" "5" "$(sed -n 's/^security-import-bytes //p' "$LOG" | tail -1)"
if grep -q "release edit" "$log"; then check "signing: no not-signed note appended" 1; else check "signing: no not-signed note appended" 0; fi

# a partial set of signing secrets fails loudly
out="$(HOTSHOT_MACOS_SIGNING_IDENTITY='Developer ID Application: Hive Commons' \
    run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "signing (partial): non-zero exit" 0; else check "signing (partial): non-zero exit" 1; fi
assert_contains "signing (partial): names all three secrets" "HOTSHOT_MACOS_SIGNING_P12, HOTSHOT_MACOS_SIGNING_PASSWORD and HOTSHOT_MACOS_SIGNING_IDENTITY together" "$out"

# a failed signature verification fails the release
: >"$LOG"
rm -f "$STATE/release-exists"
out="$(HOTSHOT_MACOS_SIGNING_P12=aGVsbG8= HOTSHOT_MACOS_SIGNING_PASSWORD=pw \
    HOTSHOT_MACOS_SIGNING_IDENTITY='Developer ID Application: Hive Commons' \
    CODESIGN_VERIFY_FAIL=1 run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "signing (verify fails): non-zero exit" 0; else check "signing (verify fails): non-zero exit" 1; fi
if grep -q "release upload" "$LOG"; then check "signing (verify fails): nothing uploaded" 1; else check "signing (verify fails): nothing uploaded" 0; fi

# ==============================================================================
# notarization: submits the zip, staples the app, re-zips, checksums the
# final zip
# ==============================================================================
: >"$LOG"
rm -f "$STATE/release-exists"
out="$(HOTSHOT_MACOS_SIGNING_P12=aGVsbG8= HOTSHOT_MACOS_SIGNING_PASSWORD=pw \
    HOTSHOT_MACOS_SIGNING_IDENTITY='Developer ID Application: Hive Commons' \
    HOTSHOT_NOTARY_KEY=aGVsbG8= HOTSHOT_NOTARY_KEY_ID=key-id HOTSHOT_NOTARY_ISSUER=issuer-id \
    run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
assert_eq "notarization: exit 0" "0" "$rc"
log="$(cat "$LOG")"
assert_contains "notarization: zip submitted with --wait" "xcrun notarytool submit hotshot-0.2.2-macos.zip" "$log"
assert_contains "notarization: waits for the verdict" "--wait" "$log"
assert_contains "notarization: app stapled" "xcrun notarytool staple Hotshot.app" "$log"
assert_eq "notarization: zip re-built after stapling" "2" "$(grep -c "ditto -c -k --keepParent Hotshot.app hotshot-0.2.2-macos.zip" "$LOG")"
assert_contains "notarization: reports it" "notarized and stapled" "$out"
assert_eq "notarization: decoded notary key is non-empty (aGVsbG8= is 5 bytes; empty means the decode dropped the newline-less line)" "5" "$(sed -n 's/^notarytool-key-bytes //p' "$LOG" | tail -1)"
# the checksum is of the final (re-zipped) bytes
assert_eq "notarization: checksum matches the final zip" "$(cat "$PROJ/hotshot-0.2.2-macos.zip.sha256")" "$(printf '%s' "$(cat "$PROJ/hotshot-0.2.2-macos.zip")" | /usr/bin/shasum -a 256 | cut -d' ' -f1)  hotshot-0.2.2-macos.zip"

# notarization without signing fails (notarization requires a signature)
out="$(HOTSHOT_NOTARY_KEY=aGVsbG8= HOTSHOT_NOTARY_KEY_ID=key-id HOTSHOT_NOTARY_ISSUER=issuer-id \
    run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "notarization (unsigned): non-zero exit" 0; else check "notarization (unsigned): non-zero exit" 1; fi
assert_contains "notarization (unsigned): names the missing signing secrets" "set the HOTSHOT_MACOS_SIGNING_* secrets too" "$out"

# a partial set of notarization secrets fails loudly
out="$(HOTSHOT_MACOS_SIGNING_P12=aGVsbG8= HOTSHOT_MACOS_SIGNING_PASSWORD=pw \
    HOTSHOT_MACOS_SIGNING_IDENTITY='Developer ID Application: Hive Commons' \
    HOTSHOT_NOTARY_KEY=aGVsbG8= \
    run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "notarization (partial): non-zero exit" 0; else check "notarization (partial): non-zero exit" 1; fi
assert_contains "notarization (partial): names all three secrets" "HOTSHOT_NOTARY_KEY, HOTSHOT_NOTARY_KEY_ID and HOTSHOT_NOTARY_ISSUER together" "$out"

# ==============================================================================
# a CHANGELOG without the released section falls back to generated notes
# ==============================================================================
PROJ_NOSEC="$TMP/proj-nosec"
make_project "$PROJ_NOSEC"
printf '# Changelog\n\n## [Unreleased]\n\n### Fixed\n\n- unreleased entry\n' >"$PROJ_NOSEC/CHANGELOG.md"
: >"$LOG"
rm -f "$STATE/release-exists"
out="$(run_release "$PROJ_NOSEC" v0.2.2 2>&1)"
rc=$?
assert_eq "sectionless: exit 0" "0" "$rc"
assert_contains "sectionless: created with generated notes" "--generate-notes" "$(cat "$LOG")"

# ==============================================================================
# upload and release-create failures fail the job
# ==============================================================================
: >"$LOG"
rm -f "$STATE/release-exists"
out="$(run_release "$PROJ" v0.2.2 2>&1)" # recreate the release first
touch "$STATE/upload-fails"
: >"$LOG"
out="$(run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "upload failure: non-zero exit" 0; else check "upload failure: non-zero exit" 1; fi
rm -f "$STATE/upload-fails"

rm -f "$STATE/release-exists"
touch "$STATE/create-fails"
: >"$LOG"
out="$(run_release "$PROJ" v0.2.2 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then check "create failure: non-zero exit" 0; else check "create failure: non-zero exit" 1; fi
rm -f "$STATE/create-fails"

# ==============================================================================
echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
