import XCTest

@testable import HotshotApp

final class CommandRunnerTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("hotshot-runner-\(UUID().uuidString)")
    private var log: URL { directory.appendingPathComponent("logs/update.log") }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func shell(_ script: String, environment: [String: String] = [:]) -> Command {
        Command("/bin/sh", ["-c", script], environment: environment)
    }

    func testReturnsStatusAndOutputAndLogsEverything() throws {
        let runner = try CommandRunner(logURL: log)
        let result = try runner.run(
            shell("echo out $EXTRA; echo err >&2; exit 3", environment: ["EXTRA": "x"]))
        XCTAssertEqual(result, CommandResult(status: 3, output: "out x\n"))
        XCTAssertEqual(try runner.run(shell("echo second")).output, "second\n")

        let text = try String(contentsOf: log, encoding: .utf8)
        for expected in ["$ /bin/sh -c", "err\n", "out x\n", "exit status 3", "second\n", "exit status 0"] {
            XCTAssertTrue(text.contains(expected), "\(expected) missing from: \(text)")
        }
    }

    func testANewRunnerStartsTheLogAfresh() throws {
        _ = try CommandRunner(logURL: log).run(shell("echo first"))
        _ = try CommandRunner(logURL: log)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "")
    }

    func testACommandThatTakesTooLongIsStopped() throws {
        let runner = try CommandRunner(logURL: log, timeout: 0.1)
        XCTAssertNotEqual(try runner.run(Command("/bin/sleep", ["30"])).status, 0)
    }

    func testAMissingCommandThrows() throws {
        XCTAssertThrowsError(try CommandRunner(logURL: log).run(Command("/nonexistent/tool", [])))
    }
}
