import Foundation
import XCTest

@testable import HotshotCore

/// `HOTSHOT_BUILD_VERSION` is stamped into
/// `Sources/HotshotCore/BuildVersion.swift` by `scripts/build.sh` (and
/// through it `scripts/bundle.sh`) from `git describe` before a release
/// build and restored to the placeholder afterwards, so a running binary
/// can name its build in the `app.launched` diagnostic (issue #413) — a
/// bare-binary install has no Info.plist to read a version from. These
/// tests pin the committed state of that file: the constant is what the
/// file says, and the file holds the placeholder, so a stamp left behind
/// by an interrupted build cannot be committed silently.
final class BuildVersionTests: XCTestCase {
    private static let versionFileURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // HotshotCoreTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // repository root
        .appendingPathComponent("Sources/HotshotCore/BuildVersion.swift")

    /// The committed placeholder: plain `swift build` / `swift test` compile
    /// this value because SwiftPM has no pre-build step to stamp a real one.
    private static let placeholder = "dev"

    private func versionFileText() throws -> String {
        try String(contentsOf: Self.versionFileURL, encoding: .utf8)
    }

    private func committedLiteral() throws -> String {
        let text = try versionFileText()
        let regex = try NSRegularExpression(pattern: "HOTSHOT_BUILD_VERSION\\s*=\\s*\"([^\"]*)\"")
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        XCTAssertEqual(
            matches.count, 1,
            "expected exactly one HOTSHOT_BUILD_VERSION literal in \(Self.versionFileURL.path)")
        let match = try XCTUnwrap(matches.first)
        let range = try XCTUnwrap(Range(match.range(at: 1), in: text))
        return String(text[range])
    }

    func testBuildVersionIsNeverEmpty() {
        XCTAssertFalse(
            HOTSHOT_BUILD_VERSION.isEmpty,
            "the app.launched diagnostic reports this value; an empty string would say nothing about the running build")
    }

    func testCommittedFileMatchesCompiledConstant() throws {
        XCTAssertEqual(
            try committedLiteral(), HOTSHOT_BUILD_VERSION,
            "Sources/HotshotCore/BuildVersion.swift disagrees with the constant compiled into the test bundle")
    }

    func testCommittedFileHoldsThePlaceholder() throws {
        XCTAssertEqual(
            try committedLiteral(), Self.placeholder,
            "Sources/HotshotCore/BuildVersion.swift must be committed with the \"dev\" placeholder; a real version is stamped into the built binary by scripts/build.sh and must not be committed")
    }
}
