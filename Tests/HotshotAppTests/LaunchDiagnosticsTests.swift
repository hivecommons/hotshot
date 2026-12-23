import Foundation
import XCTest

/// `applicationDidFinishLaunching` in Sources/hotshot/main.swift emits the
/// `app.launched` diagnostic with the build version in its detail, so an
/// operator can confirm which build is running from the log alone for any
/// install mode (issue #413) — a bare binary has no Info.plist to read a
/// version from. The delegate lives in the executable target, which the
/// test bundle cannot link (see `MenuActionHandlerTests`), so this suite
/// reads main.swift and pins the call in CI. The version rides in `detail`
/// (never redacted), not `path`: it names the build, not the user's files.
final class LaunchDiagnosticsTests: XCTestCase {
    private static let mainSwiftURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // HotshotAppTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // repository root
        .appendingPathComponent("Sources/hotshot/main.swift")

    func testAppLaunchedDetailReportsBuildVersion() throws {
        let source = try String(contentsOf: Self.mainSwiftURL, encoding: .utf8)
        let pattern = #"diag\(\s*"app\.launched"[^)]*detail:\s*"[^"]*\\\(HOTSHOT_BUILD_VERSION\)"#
        let regex = try NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        XCTAssertNotNil(
            regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
            "expected the app.launched diagnostic in Sources/hotshot/main.swift to carry HOTSHOT_BUILD_VERSION in its detail; without it a binary install cannot be verified from the log")
    }
}
