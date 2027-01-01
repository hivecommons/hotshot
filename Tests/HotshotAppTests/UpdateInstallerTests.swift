import HotshotCore
import XCTest

@testable import HotshotApp

/// The wiring behind `UpdateController.Effects.install`: the real log, work
/// folder and launch routing, with only the AppKit app launch faked. It
/// lives in `UpdateInstaller` (HotshotApp) rather than the app delegate so
/// this suite — and the coverage floor behind it — measures it (issue #556).
final class UpdateInstallerTests: XCTestCase {
    private let files = FileManager.default
    private let release = ReleaseVersion(tag: "v0.4.0")!
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("hotshot-installer-\(UUID().uuidString)")
    private var library: URL { root.appendingPathComponent("Library") }
    private var logs: URL { library.appendingPathComponent("Logs/Hotshot") }
    private var log: URL { logs.appendingPathComponent("update.log") }
    private var work: URL {
        library.appendingPathComponent("Application Support/Hotshot/update")
    }
    private var brew: URL { root.appendingPathComponent("brew") }

    private var launchedApps: [URL] = []
    private var stages: [UpdateStage] = []

    override func tearDown() {
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: logs.path)
        try? files.removeItem(at: root)
    }

    private func install(_ method: InstallMethod) throws {
        try UpdateInstaller.install(
            release, method: method, library: library,
            launchApp: { [unowned self] url, _ in
                self.launchedApps.append(url)
                return LaunchedCopy(isRunning: { true }, stop: {})
            },
            progress: { [unowned self] in self.stages.append($0) })
    }

    // MARK: - Launch routing

    func testAppTargetsGoThroughTheInjectedAppLaunch() throws {
        let app = root.appendingPathComponent("Hotshot.app")
        let launch = UpdateInstaller.launcher(launchApp: { [unowned self] url, environment in
            self.launchedApps.append(url)
            XCTAssertEqual(environment, ["handed": "along"])
            return LaunchedCopy(isRunning: { true }, stop: {})
        })
        _ = try launch(.app(app), ["handed": "along"])
        XCTAssertEqual(launchedApps, [app])
    }

    /// A bare binary is a child of this process, not an app launch: that is
    /// what keeps a Homebrew copy running under the terminal's permissions.
    func testBinaryTargetsAreLaunchedAsChildren() throws {
        // This test writes into `root` before anything else has made it (the
        // installer wiring makes the tree in the other tests), and
        // `Data.write` does not create intermediate directories.
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("hotshot")
        try Data("#!/bin/sh\nexec sleep 30\n".utf8).write(to: script)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let launch = UpdateInstaller.launcher { _, _ in
            XCTFail("a binary is not launched through the app launch")
            throw CocoaError(.featureUnsupported)
        }
        let copy = try launch(.binary(script), [:])
        XCTAssertTrue(copy.isRunning())
        copy.stop()
        let ended = expectation(for: NSPredicate { _, _ in !copy.isRunning() }, evaluatedWith: nil)
        wait(for: [ended], timeout: 10)
    }

    // MARK: - Log and work folder

    /// A log that cannot be written stops the update before anything runs,
    /// saying so — not the generic "Hotshot could not start the update."
    /// the controller falls back to for an error that is not an
    /// `UpdateFailure` (issue #556).
    func testAnUnwritableLogStopsTheUpdateWithAMessageNamingIt() throws {
        try files.createDirectory(at: logs, withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: logs.path)

        XCTAssertThrowsError(try install(.homebrew(prefix: brew.path))) { error in
            let failure = error as? UpdateFailure
            XCTAssertEqual(failure?.stage, .preparing)
            XCTAssertTrue(failure?.message.contains(log.path) == true, "\(error)")
        }
        XCTAssertEqual(stages, [])
        XCTAssertEqual(launchedApps, [])
        XCTAssertFalse(files.fileExists(atPath: work.path), "nothing is left behind")
    }

    /// The commands really run through the wired `CommandRunner`, into the
    /// log the library names, and the work folder is the one the library
    /// names — a missing brew gets as far as one logged command, then fails.
    func testTheUpdateLogsAndWorksWhereTheLibraryPutsIt() throws {
        XCTAssertThrowsError(try install(.homebrew(prefix: brew.path))) { error in
            let failure = error as? UpdateFailure
            XCTAssertEqual(failure?.stage, .preparing)
            XCTAssertTrue(failure?.message.contains("could not refresh") == true, "\(error)")
        }
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(
            text.contains("$ \(brew.path)/bin/brew update --quiet"),
            "the command line is missing from: \(text)")
        XCTAssertEqual(stages, [.preparing])
        XCTAssertFalse(files.fileExists(atPath: work.path), "nothing is left behind")
    }

    /// A `manual` install is turned away by the `Updater` itself, which
    /// proves the wired `Updater` is the one deciding, and costs no command.
    func testManualInstallsAreRefusedByTheWiredUpdater() {
        XCTAssertThrowsError(try install(.manual(.copiedBinary))) { error in
            let failure = error as? UpdateFailure
            XCTAssertEqual(failure?.stage, .preparing)
            XCTAssertTrue(failure?.message.contains("cannot update itself") == true, "\(error)")
        }
        XCTAssertTrue(files.fileExists(atPath: log.path), "the log was still started afresh")
        XCTAssertEqual(launchedApps, [])
        XCTAssertFalse(files.fileExists(atPath: work.path), "nothing is left behind")
    }
}
