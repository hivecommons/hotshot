#!/usr/bin/env bash
# Build the ready-made Hotshot.app for a release tag and attach it, with its
# SHA-256 checksum, to the GitHub Release (issue #544).
#
# Runs on a macOS runner (release-macos.yml) from a checkout of the release
# tag. scripts/bundle.sh --universal builds an app whose single binary runs
# on both Apple silicon and Intel Macs, so one download serves every Mac;
# the zipped app is attached as hotshot-X.Y.Z-macos.zip with
# hotshot-X.Y.Z-macos.zip.sha256 beside it. The built app's version is
# checked against the tag and the binary's architectures are checked to be
# both arm64 and x86_64 before anything is uploaded.
#
# Signing and notarization are gated on secrets, because the project has no
# Apple Developer signing identity yet (the maintainer decision named in
# issue #544): when the secrets appear, the same workflow signs and
# notarizes with no further change. Until then the zip is unsigned and a
# plain note saying so — what macOS will show and how to open the app — is
# appended to the release notes once (idempotently; a curated body is never
# rewritten beyond that append).
#
# Environment overrides (set by .github/workflows/release-macos.yml and by
# scripts/tests/release-macos.test.sh):
#   HOTSHOT_REPO                    repository for the release
#   HOTSHOT_TAG                     the release tag, vX.Y.Z (or pass it as $1)
#   HOTSHOT_MACOS_SIGNING_P12       base64 PKCS#12 certificate+key
#   HOTSHOT_MACOS_SIGNING_PASSWORD  password of that PKCS#12
#   HOTSHOT_MACOS_SIGNING_IDENTITY  codesign identity name inside it
#   HOTSHOT_NOTARY_KEY              base64 App Store Connect API key (.p8)
#   HOTSHOT_NOTARY_KEY_ID           id of that key
#   HOTSHOT_NOTARY_ISSUER           issuer id of that key
#
# Usage: scripts/release-macos.sh [vX.Y.Z]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
REPO="${HOTSHOT_REPO:-hivecommons/hotshot}"
TAG="${1:-${HOTSHOT_TAG:-}}"

# Anchored, so a pre-release suffix (v0.2.2-rc1) is refused too: the zip is
# named hotshot-X.Y.Z-macos.zip and a suffix would leak into that name.
if [[ ! "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "FAIL: tag '$TAG' is not v<major>.<minor>.<patch>; the macOS app zip needs a numeric version in its name. When dispatching release-macos.yml by hand, pass the release tag (e.g. v0.3.0) as the 'tag' input." >&2
    exit 1
fi
VERSION="${TAG#v}"

APP="Hotshot.app"
PLIST="$APP/Contents/Info.plist"

echo "Building the universal app for $TAG..."
bash scripts/bundle.sh --universal

# The app must carry the tag's version before anything is published: the
# updater and the rollback runbook both rely on the zip's
# CFBundleShortVersionString naming the release it was built from.
test -x "$APP/Contents/MacOS/hotshot" || {
    echo "FAIL: $APP/Contents/MacOS/hotshot is missing or not executable" >&2
    exit 1
}
SHORT_VERSION="$(sed -n '/<key>CFBundleShortVersionString<\/key>/{n;p;}' "$PLIST" | sed 's|^.*<string>\(.*\)</string>.*$|\1|')"
if [ "$SHORT_VERSION" != "$VERSION" ]; then
    echo "FAIL: the built app reports version '$SHORT_VERSION', not the tag's '$VERSION'; refusing to upload it as hotshot-$VERSION-macos.zip" >&2
    exit 1
fi

# One download serves every Mac: the binary must be universal. `lipo -archs`
# prints the architectures of the built binary, e.g. "x86_64 arm64".
ARCHS="$(lipo -archs "$APP/Contents/MacOS/hotshot")"
case "$ARCHS" in
    *arm64*) ;;
    *)
        echo "FAIL: the built binary is not universal (lipo -archs: '$ARCHS'; no arm64 for Apple silicon)" >&2
        exit 1
        ;;
esac
case "$ARCHS" in
    *x86_64*) ;;
    *)
        echo "FAIL: the built binary is not universal (lipo -archs: '$ARCHS'; no x86_64 for Intel)" >&2
        exit 1
        ;;
esac

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------------------
# Signing: only when all three signing secrets are set (see the header).
# The certificate is imported into a throwaway keychain that is deleted with
# $WORK, never the login keychain.
# ---------------------------------------------------------------------------
SIGNED=0
SIGN_P12="${HOTSHOT_MACOS_SIGNING_P12:-}"
SIGN_PASSWORD="${HOTSHOT_MACOS_SIGNING_PASSWORD:-}"
SIGN_IDENTITY="${HOTSHOT_MACOS_SIGNING_IDENTITY:-}"
if [ -n "$SIGN_P12" ] || [ -n "$SIGN_PASSWORD" ] || [ -n "$SIGN_IDENTITY" ]; then
    if [ -z "$SIGN_P12" ] || [ -z "$SIGN_PASSWORD" ] || [ -z "$SIGN_IDENTITY" ]; then
        echo "FAIL: signing needs HOTSHOT_MACOS_SIGNING_P12, HOTSHOT_MACOS_SIGNING_PASSWORD and HOTSHOT_MACOS_SIGNING_IDENTITY together; set all three or none" >&2
        exit 1
    fi
    # openssl, not `base64 --decode`: the macOS runner's BSD base64 supports
    # no GNU long option, and a failed decode aborts under set -e before the
    # zip is built or uploaded. openssl's -d is the same on macOS and Linux.
    # The printf must add the trailing newline: OpenSSL 3's `base64 -d`
    # discards a final input line that has none (exit 0, no output), which
    # would import an empty certificate; extra newlines are tolerated.
    printf '%s\n' "$SIGN_P12" | openssl base64 -d >"$WORK/sign.p12"
    KEYCHAIN="$WORK/sign.keychain-db"
    security create-keychain -p hotshot "$KEYCHAIN"
    security import "$WORK/sign.p12" -k "$KEYCHAIN" -P "$SIGN_PASSWORD" -T /usr/bin/codesign
    security set-key-partition-list -S apple-tool:,apple: -k hotshot "$KEYCHAIN"
    codesign --force --timestamp --options runtime --keychain "$KEYCHAIN" --sign "$SIGN_IDENTITY" "$APP"
    codesign --verify --strict "$APP"
    SIGNED=1
    echo "signed $APP with '$SIGN_IDENTITY'"
fi

# ---------------------------------------------------------------------------
# Zip and checksum. ditto, not zip: it keeps permissions, symlinks and the
# bundle structure intact, which `unzip` alone does not. Notarization (when
# its secrets are set) checks the zip, then the ticket is stapled onto the
# app and the zip is rebuilt so offline Macs can verify it too.
# ---------------------------------------------------------------------------
ditto -c -k --keepParent "$APP" "hotshot-$VERSION-macos.zip"

NOTARY_KEY="${HOTSHOT_NOTARY_KEY:-}"
NOTARY_KEY_ID="${HOTSHOT_NOTARY_KEY_ID:-}"
NOTARY_ISSUER="${HOTSHOT_NOTARY_ISSUER:-}"
if [ -n "$NOTARY_KEY" ] || [ -n "$NOTARY_KEY_ID" ] || [ -n "$NOTARY_ISSUER" ]; then
    if [ "$SIGNED" -ne 1 ]; then
        echo "FAIL: notarization is configured but the app was not signed; set the HOTSHOT_MACOS_SIGNING_* secrets too" >&2
        exit 1
    fi
    if [ -z "$NOTARY_KEY" ] || [ -z "$NOTARY_KEY_ID" ] || [ -z "$NOTARY_ISSUER" ]; then
        echo "FAIL: notarization needs HOTSHOT_NOTARY_KEY, HOTSHOT_NOTARY_KEY_ID and HOTSHOT_NOTARY_ISSUER together; set all three or none" >&2
        exit 1
    fi
    # Trailing newline in the printf, like the signing decode above.
    printf '%s\n' "$NOTARY_KEY" | openssl base64 -d >"$WORK/notary.p8"
    xcrun notarytool submit "hotshot-$VERSION-macos.zip" \
        --key "$WORK/notary.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" --wait
    xcrun notarytool staple "$APP"
    # Re-zip so the download carries the stapled app.
    ditto -c -k --keepParent "$APP" "hotshot-$VERSION-macos.zip"
    echo "notarized and stapled $APP"
fi

shasum -a 256 "hotshot-$VERSION-macos.zip" >"hotshot-$VERSION-macos.zip.sha256"

# ---------------------------------------------------------------------------
# Attach to the release. `cut` normally published it already; the
# create-if-missing fallback covers a tag pushed by hand, which fires this
# workflow's own tag trigger before `cut` runs (the same race the Windows
# MSI job handles). The release is created with the CHANGELOG section as
# notes — the same text `cut` publishes — so `cut`'s generated-notes repair
# leaves it alone and keeps this script's not-signed note below.
# ---------------------------------------------------------------------------
if ! gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    VERSION_SECTION="$(awk -v want="## [$VERSION] - " 'index($0, want) == 1 { in_section = 1; next } in_section && /^## / { exit } in_section { print }' CHANGELOG.md)"
    if [ -n "$VERSION_SECTION" ]; then
        printf '%s\n' "$VERSION_SECTION" >"$WORK/notes-create.md"
        gh release create "$TAG" --repo "$REPO" --title "$TAG" --verify-tag --notes-file "$WORK/notes-create.md"
    else
        gh release create "$TAG" --repo "$REPO" --title "$TAG" --verify-tag --generate-notes
    fi
fi
gh release upload "$TAG" "hotshot-$VERSION-macos.zip" "hotshot-$VERSION-macos.zip.sha256" --clobber --repo "$REPO"
echo "attached hotshot-$VERSION-macos.zip and its checksum to $TAG"

# ---------------------------------------------------------------------------
# Until the project has a signing identity, the release notes must say so
# plainly: what macOS shows and how to open the app. Appended once; a body
# that already carries the note (a re-run, or a person who curated it) is
# left alone.
# ---------------------------------------------------------------------------
if [ "$SIGNED" -ne 1 ]; then
    NOTE_HEADING="#### The Hotshot.app download is not signed"
    body="$(gh release view "$TAG" --repo "$REPO" --json body --jq .body)" || {
        echo "WARN: could not read the $TAG release body; the not-signed note was not appended (runbooks/release-rollback.md)" >&2
        body=""
    }
    if [ -n "$body" ] && ! grep -qF "$NOTE_HEADING" <<<"$body"; then
        {
            printf '%s\n\n' "$body"
            printf '%s\n' "$NOTE_HEADING"
            printf '%s\n' ""
            printf '%s\n' "\`hotshot-$VERSION-macos.zip\` was built by the release workflow and its SHA-256 checksum is published beside it (\`shasum -a 256 -c hotshot-$VERSION-macos.zip.sha256\`), but hotshot has no Apple Developer signing identity yet, so macOS will say it \"cannot verify the developer\". To open it anyway: System Settings > Privacy & Security > scroll down > **Open Anyway** (on older macOS, control-click \`Hotshot.app\` and choose **Open**)."
        } >"$WORK/notes.md"
        if gh release edit "$TAG" --repo "$REPO" --notes-file "$WORK/notes.md"; then
            echo "appended the not-signed note to the $TAG release notes"
        else
            echo "WARN: could not append the not-signed note to the $TAG release notes; add it by hand (runbooks/release-rollback.md)" >&2
        fi
    fi
fi
