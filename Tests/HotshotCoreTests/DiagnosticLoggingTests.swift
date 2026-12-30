import XCTest
@testable import HotshotCore

/// Covers the redaction/diagnostic-formatting policy from issue #77: normal
/// diagnostics must never contain screenshot directory paths, filenames,
/// generated AppleScript, or clipboard text, while failures stay
/// identifiable through a stable event name and severity.
final class DiagnosticLoggingTests: XCTestCase {
    func testVerboseDiagnosticsEnabledRequiresExactOptIn() {
        XCTAssertTrue(verboseDiagnosticsEnabled(environment: ["HOTSHOT_VERBOSE_LOGGING": "1"]))
        XCTAssertFalse(verboseDiagnosticsEnabled(environment: [:]))
        XCTAssertFalse(verboseDiagnosticsEnabled(environment: ["HOTSHOT_VERBOSE_LOGGING": "0"]))
        XCTAssertFalse(verboseDiagnosticsEnabled(environment: ["HOTSHOT_VERBOSE_LOGGING": "true"]))
    }

    func testRedactedHidesValueByDefault() {
        XCTAssertEqual(redacted("/Users/me/Desktop/hotshot/shot-1.png", verbose: false), "<redacted>")
    }

    func testRedactedRevealsValueWhenVerbose() {
        XCTAssertEqual(
            redacted("/Users/me/Desktop/hotshot/shot-1.png", verbose: true),
            "/Users/me/Desktop/hotshot/shot-1.png")
    }

    func testRedactedNeverEvaluatesAppleScriptOrClipboardTextInNormalMode() {
        // Redaction must work for any sensitive value, not just paths:
        // generated AppleScript and clipboard text redact the same way.
        let script = "tell application \"iTerm2\" to write text \"/Users/me/secret.png\""
        XCTAssertEqual(redacted(script, verbose: false), "<redacted>")
        XCTAssertEqual(redacted(script, verbose: true), script)
    }

    func testAppleScriptErrorDetailKeepsOnlyNumberAndClassificationInNormalMode() {
        // The raw NSAppleScript error dictionary quotes script fragments and
        // names the target application, so it must not reach normal
        // diagnostics (issue #493); the number and a stable classification
        // keep the line triageable.
        XCTAssertEqual(
            appleScriptErrorDetail(
                number: -1743, verbose: false,
                fullDetail: "NSAppleScriptErrorMessage: tell application \"iTerm2\" …"),
            "code=-1743 automation permission denied")
        XCTAssertEqual(
            appleScriptErrorDetail(number: -600, verbose: false, fullDetail: "raw"),
            "code=-600 application not running")
        XCTAssertEqual(
            appleScriptErrorDetail(number: -609, verbose: false, fullDetail: "raw"),
            "code=-609 connection invalid")
        XCTAssertEqual(
            appleScriptErrorDetail(number: -1708, verbose: false, fullDetail: "raw"),
            "code=-1708 event not handled")
        XCTAssertEqual(
            appleScriptErrorDetail(number: 7, verbose: false, fullDetail: "raw"),
            "code=7 other")
    }

    func testAppleScriptErrorDetailWithoutANumberStaysBounded() {
        XCTAssertEqual(
            appleScriptErrorDetail(number: nil, verbose: false, fullDetail: "raw"),
            "code=unknown")
    }

    func testAppleScriptErrorDetailKeepsTheFullDictionaryWhenVerbose() {
        let raw =
            "NSAppleScriptErrorMessage: tell application \"iTerm2\" to write text \"/Users/me/secret.png\""
        XCTAssertEqual(appleScriptErrorDetail(number: -1743, verbose: true, fullDetail: raw), raw)
    }

    func testAppleScriptErrorDetailNeverEvaluatesTheFullDetailInNormalMode() {
        // The full description is an autoclosure, so a normal-mode call never
        // even builds the raw string, mirroring `redacted`.
        var evaluated = false
        func rawDetail() -> String {
            evaluated = true
            return "raw"
        }
        XCTAssertEqual(
            appleScriptErrorDetail(number: -1743, verbose: false, fullDetail: rawDetail()),
            "code=-1743 automation permission denied")
        XCTAssertFalse(evaluated)
        XCTAssertEqual(
            appleScriptErrorDetail(number: -1743, verbose: true, fullDetail: rawDetail()),
            "raw")
        XCTAssertTrue(evaluated)
    }

    func testDiagnosticLineIncludesStableEventAndSeverityWithoutDetail() {
        XCTAssertEqual(
            diagnosticLine(event: "watcher.started"),
            "Hotshot [INFO] watcher.started")
    }

    func testDiagnosticLineAppendsRedactedDetail() {
        XCTAssertEqual(
            diagnosticLine(event: "watcher.open_failed", severity: .error, detail: "<redacted>"),
            "Hotshot [ERROR] watcher.open_failed: <redacted>")
    }

    func testDiagnosticLineOmitsEmptyDetail() {
        XCTAssertEqual(
            diagnosticLine(event: "watcher.stopped", severity: .info, detail: ""),
            "Hotshot [INFO] watcher.stopped")
    }

    func testDiagnosticLineEventNamesStayStableAcrossSeverities() {
        // Same event name, different severity: callers can filter on the
        // event slug alone regardless of whether it succeeded or failed.
        for severity in [DiagnosticSeverity.info, .warn, .error] {
            let line = diagnosticLine(event: "injection.iterm2", severity: severity)
            XCTAssertTrue(line.contains("injection.iterm2"))
            XCTAssertTrue(line.contains(severity.rawValue))
        }
    }
}
