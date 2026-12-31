#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
APP_NAME="Hotshot"
APP_BUNDLE="$PROJECT_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

echo "Building release binary..."
cd "$PROJECT_DIR"
# scripts/build.sh stamps the git describe version into the binary (and
# restores the placeholder afterwards), so the bundled app reports it on
# launch. The version for the Info.plist below is computed after the build
# so it is the one the binary actually carries. --universal forwards to it
# and builds one binary for both Apple silicon and Intel (issue #544).
INSTALL=0
UNIVERSAL=0
for arg in "$@"; do
    case "$arg" in
        --install) INSTALL=1 ;;
        --universal) UNIVERSAL=1 ;;
        *)
            echo "FAIL: unknown option '$arg' (known: --install, --universal)" >&2
            exit 2
            ;;
    esac
done
if [ "$UNIVERSAL" -eq 1 ]; then
    bash "$SCRIPT_DIR/build.sh" --universal
else
    bash "$SCRIPT_DIR/build.sh"
fi

# Releases are v-prefixed semver tags; fall back to 0.0.0 outside a git checkout.
VERSION="$(git -C "$PROJECT_DIR" describe --tags --always --dirty 2>/dev/null | sed 's/^v//')"
[ -n "$VERSION" ] || VERSION="0.0.0"
SHORT_VERSION="${VERSION%%-*}"
case "$SHORT_VERSION" in
    [0-9]*.[0-9]*.[0-9]*) ;;
    *) SHORT_VERSION="0.0.0" ;;
esac

echo "Creating app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS" "$RESOURCES"

cp .build/release/hotshot "$MACOS/hotshot"
# The .icns is prebuilt and committed under resources/; this script only copies it.
# After changing resources/icon.svg or resources/AppIcon.iconset/, regenerate the
# .icns (see "App icon assets" in CONTRIBUTING.md) and commit all three together.
cp "$PROJECT_DIR/resources/AppIcon.icns" "$RESOURCES/AppIcon.icns"

cat > "$CONTENTS/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Hotshot</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Hotshot pastes screenshots into your terminal by sending it Apple Events. Without this permission, injection silently fails.</string>
    <key>CFBundleDisplayName</key>
    <string>Hotshot</string>
    <key>CFBundleIdentifier</key>
    <string>io.hivecommons.hotshot</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>CFBundleShortVersionString</key>
    <string>$SHORT_VERSION</string>
    <key>CFBundleExecutable</key>
    <string>hotshot</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "Done: $APP_BUNDLE"
echo ""

if [ "$INSTALL" -eq 1 ]; then
    echo "Installing to /Applications..."
    # Kill any running instance so the new build takes effect immediately.
    RUNNING_PID="$(pgrep -x hotshot || true)"
    if [ -n "$RUNNING_PID" ]; then
        echo "Stopping running hotshot (pid $RUNNING_PID)..."
        kill $RUNNING_PID || true
        sleep 1
    fi
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP_BUNDLE" /Applications/
    open "/Applications/$APP_NAME.app"
    echo "Installed and relaunched /Applications/$APP_NAME.app"
else
    echo "To install (kills + relaunches any running instance):"
    echo "  $0 --install"
    echo ""
    echo "Or manually:"
    echo "  cp -R $APP_BUNDLE /Applications/"
    echo ""
    echo "To run:"
    echo "  open /Applications/Hotshot.app"
fi
