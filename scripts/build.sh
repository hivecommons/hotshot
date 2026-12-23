#!/bin/bash
# Release build with the build version stamped into the binary.
#
# SwiftPM has no pre-build step, so plain `swift build -c release` compiles
# the committed placeholder ("dev") in Sources/HotshotCore/BuildVersion.swift
# and a running binary cannot say which build it is (issue #413). This
# script stamps the same `git describe` version scripts/bundle.sh records in
# the app bundle's Info.plist (CFBundleVersion) into that file, builds, and
# restores the placeholder afterwards so the checkout stays clean: the
# version is computed only after any leftover stamp is recovered, because
# the stamp itself would otherwise make `git describe --dirty` report every
# scripted build as dirty.
#
# Usage: bash scripts/build.sh
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
VERSION_FILE="$PROJECT_DIR/Sources/HotshotCore/BuildVersion.swift"
BACKUP_FILE="$VERSION_FILE.bak"
STAMPED_FILE="$VERSION_FILE.stamped"

restore_version() {
    if [ -f "$BACKUP_FILE" ]; then
        mv "$BACKUP_FILE" "$VERSION_FILE"
    fi
}

# A run killed mid-build leaves its backup behind; recover it before the
# version is computed so a stale stamp neither leaks into git describe
# --dirty nor survives into this build.
restore_version

# Same version computation as scripts/bundle.sh: releases are v-prefixed
# semver tags; fall back to 0.0.0 outside a git checkout. The suites in
# scripts/tests/ pin both scripts to the same value.
VERSION="$(git -C "$PROJECT_DIR" describe --tags --always --dirty 2>/dev/null | sed 's/^v//')"
[ -n "$VERSION" ] || VERSION="0.0.0"
# The version is spliced into a Swift string literal through sed, so refuse
# anything outside the characters a v-prefixed semver tag, `git describe`
# suffix or `-dirty` can contain (quotes, `|`, `&` and backslashes would
# corrupt or inject into the literal).
case "$VERSION" in
    *[!A-Za-z0-9._+-]*)
        echo "FAIL: refusing to stamp unexpected version '$VERSION' (allowed: A-Za-z0-9._+-)" >&2
        exit 1
        ;;
esac

cleanup() {
    restore_version
    rm -f "$STAMPED_FILE"
}
trap cleanup EXIT

if ! grep -q '^public let HOTSHOT_BUILD_VERSION = "' "$VERSION_FILE"; then
    echo "FAIL: no HOTSHOT_BUILD_VERSION literal in $VERSION_FILE" >&2
    exit 1
fi

cp "$VERSION_FILE" "$BACKUP_FILE"
sed "s|^public let HOTSHOT_BUILD_VERSION = \".*\"$|public let HOTSHOT_BUILD_VERSION = \"$VERSION\"|" "$VERSION_FILE" >"$STAMPED_FILE"
mv "$STAMPED_FILE" "$VERSION_FILE"

echo "Building release binary (version $VERSION)..."
cd "$PROJECT_DIR"
swift build -c release
