/// The build version this binary was compiled with, reported in the
/// `app.launched` diagnostic so an operator can confirm which build is
/// running from the log alone (issue #413) — a bare-binary install has no
/// Info.plist to read a version from.
///
/// SwiftPM has no pre-build step, so the committed value is a placeholder:
/// plain `swift build` / `swift test` compile "dev". `scripts/build.sh`
/// (and through it `scripts/bundle.sh`) stamps the same `git describe`
/// version the app bundle's Info.plist records as `CFBundleVersion` into
/// this literal before a release build and restores the placeholder
/// afterwards, so the checkout stays clean for `git describe --dirty`.
public let HOTSHOT_BUILD_VERSION = "dev"
