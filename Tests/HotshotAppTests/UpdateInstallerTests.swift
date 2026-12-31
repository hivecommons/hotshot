import HotshotCore
import XCTest

@testable import HotshotApp

/// The update's outermost wiring (`UpdateInstaller`), which the app delegate
/// used to own and the test bundle could not reach: the log and work folder
/// under the user's Library, and what a user is told when the log cannot be
/// written (issue #556).
final class UpdateInstallerTests: XCTestCase {
    private let files = FileManager.default
    private let release = ReleaseVersion(tag: "v0.4.0")!
    private let library = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("hotshot-installer-\(UUID().uuidString)")
    private var log: URL { library.appendingPathComponent("Logs/Hotshot/update.log") }
    private var work: URL { library.appendingPathComponent("Application Support/Hotshot/update") }

    private var stages: [UpdateStage] = []
    private var launched: [LaunchTarget] = []

    override func tearDown() {
        try? files.removeItem(at: library)
    }

    /// The launch never gets far in these tests; recording the target and
    /// failing keeps a wiring bug from running a real update.
    private func install(_ method: InstallMethod) throws {
        try UpdateInstaller.install(
            release,
            method: method,
            library: library,
            launch: { [unowned self] target, _ in
                self.launched.append(target)
                throw CocoaError(.executableNotLoadable)
            },
            progress: { [unowned self] in self.stages.append($0) })
    }

    func testTheLogAndWorkFolderAreCreatedUnderTheLibrary() throws {
        // A `.manual` install is turned away by the updater itself, after
        // the wiring has run and before any command is run: enough to see
        // the log and the work folder a real update would use. The updater
        // owns the work folder and removes it when an update ends without
        // a copy put back — the manual refusal is such an end — so what it
        // leaves under the library is the folder the work folder was made
        // in, which nothing but the updater running with the injected
        // library creates.
        XCTAssertThrowsError(try install(.manual(.copiedBinary))) { error in
            XCTAssertEqual(
                (error as? UpdateFailure)?.message, "This copy of Hotshot cannot update itself.")
        }
        XCTAssertEqual(stages, [.preparing])
        XCTAssertTrue(launched.isEmpty)
        XCTAssertTrue(files.fileExists(atPath: log.path))
        XCTAssertTrue(files.fileExists(atPath: work.deletingLastPathComponent().path))
    }

    func testALogThatCannotBeCreatedNamesItInsteadOfTheUpdate() throws {
        // A plain file where `Logs/Hotshot` would go: the log directory
        // cannot be created, the way a broken permission on
        // ~/Library/Logs or a full disk makes it fail for a user.
        try files.createDirectory(at: library, withIntermediateDirectories: true)
        try Data().write(to: library.appendingPathComponent("Logs"))

        XCTAssertThrowsError(try install(.appBundle(path: "/Applications/Hotshot.app"))) { error in
            let failure = error as? UpdateFailure
            XCTAssertEqual(failure?.stage, .preparing)
            XCTAssertTrue(failure?.message.contains(log.path) == true, "\(error)")
        }
        // The update never started: nothing was staged, nothing launched.
        XCTAssertTrue(stages.isEmpty)
        XCTAssertTrue(launched.isEmpty)
        XCTAssertFalse(files.fileExists(atPath: work.path))
    }
}
