import HotshotCore
import XCTest

@testable import HotshotApp

/// What a click on the update item does, for each way of installing.
final class UpdateControllerTests: XCTestCase {
    private let suite = "hotshot-update-controller-tests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private let release = ReleaseVersion(tag: "v0.4.0")!
    private let page = "https://github.com/hivecommons/hotshot/releases/tag/v0.4.0"

    private var answers: [Bool] = []
    private var prompts: [UpdatePrompt] = []
    private var log: [String] = []
    private var install: (@escaping (UpdateStage) -> Void) throws -> Void = { _ in }
    private var ended: XCTestExpectation?

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func controller(_ method: InstallMethod, build: String = "0.3.1") -> UpdateController {
        let controller = UpdateController(
            build: build, method: method, defaults: defaults, isEnabled: { true },
            fetch: { [unowned self] in $0(.success(self.release)) },
            effects: UpdateController.Effects(
                ask: { [unowned self] prompt in
                    self.prompts.append(prompt)
                    if self.prompts.count > 1 { self.ended?.fulfill() }
                    return self.answers.isEmpty ? false : self.answers.removeFirst()
                },
                openPage: { [unowned self] in self.log.append("open \($0.absoluteString)") },
                install: { [unowned self] release, installMethod, progress in
                    XCTAssertEqual(release, self.release)
                    XCTAssertEqual(installMethod, method)
                    try self.install(progress)
                },
                pauseWatchers: { [unowned self] in self.log.append("pause") },
                resumeWatchers: { [unowned self] in self.log.append("resume") },
                quit: { [unowned self] in
                    self.log.append("quit")
                    self.ended?.fulfill()
                }),
            diagnostic: { [unowned self] event, severity, detail in
                self.log.append("\(severity.rawValue) \(event.rawValue) \(detail ?? "")")
            },
            onChange: {})
        controller.checkIfDue()
        log = []
        return controller
    }

    private let app = InstallMethod.appBundle(path: "/Applications/Hotshot.app")
    private let homebrew = InstallMethod.homebrew(prefix: "/opt/homebrew")

    func testNothingHappensWithoutANewerRelease() {
        let controller = controller(app, build: "0.4.0")
        XCTAssertEqual(controller.status, .none)
        controller.installUpdate()
        XCTAssertEqual(prompts, [])
    }

    func testCancelInstallsNothing() {
        for method in [app, homebrew] {
            let controller = controller(method)
            XCTAssertEqual(controller.status, .available(release))
            controller.installUpdate()
            XCTAssertEqual(prompts.last?.title, "Update Hotshot from v0.3.1 to v0.4.0?")
            XCTAssertEqual(prompts.last?.buttons, ["Update", "Cancel"])
            XCTAssertEqual(log, [])
            XCTAssertEqual(controller.status, .available(release))
        }
        XCTAssertTrue(prompts[0].text.contains("ready-made app"))
        XCTAssertTrue(prompts[0].text.contains("check its checksum"))
        XCTAssertTrue(prompts[0].text.contains("Accessibility"))
        XCTAssertTrue(prompts[1].text.contains("Homebrew"))
    }

    func testASuccessfulUpdateEndsThisCopyWithItsWatchersOff() {
        let controller = controller(homebrew)
        answers = [true]
        ended = expectation(description: "quit")
        var seen: [UpdateStatus] = []
        install = { [unowned self] progress in
            for stage in [UpdateStage.building, .restarting] {
                progress(stage)
                DispatchQueue.main.sync { seen.append(controller.status) }
            }
            XCTAssertEqual(self.log.last, "pause", "off before the new copy starts")
        }
        controller.installUpdate()
        XCTAssertEqual(controller.status, .updating(release, .preparing))
        controller.installUpdate()
        XCTAssertEqual(prompts.count, 1, "a second click while updating does nothing")
        wait(for: [ended!], timeout: 5)
        XCTAssertEqual(seen, [.updating(release, .building), .updating(release, .restarting)])
        XCTAssertEqual(log, ["INFO update.started v0.4.0", "pause", "INFO update.installed v0.4.0", "quit"])
    }

    func testAFailedRestartIsExplainedAndTheWatchersComeBack() {
        let controller = controller(app)
        answers = [true, true]
        ended = expectation(description: "message")
        install = { progress in
            progress(.restarting)
            throw UpdateFailure(stage: .restarting, message: "It did not start.")
        }
        controller.installUpdate()
        wait(for: [ended!], timeout: 5)
        XCTAssertEqual(prompts[1].title, "Hotshot was not updated to v0.4.0")
        XCTAssertTrue(prompts[1].text.hasPrefix("It did not start."))
        XCTAssertEqual(
            log,
            [
                "INFO update.started v0.4.0", "pause", "ERROR update.failed v0.4.0 stage=restarting", "resume",
                "open \(page)",
            ])
        XCTAssertEqual(controller.status, .available(release), "it can be tried again")
    }

    func testAnEarlyFailureLeavesTheWatchersAlone() {
        let controller = controller(app)
        answers = [true, false]
        ended = expectation(description: "message")
        install = { _ in throw CocoaError(.fileWriteNoPermission) }
        controller.installUpdate()
        wait(for: [ended!], timeout: 5)
        XCTAssertTrue(prompts[1].text.hasPrefix("Hotshot could not start the update."))
        XCTAssertEqual(log, ["INFO update.started v0.4.0", "ERROR update.failed v0.4.0 stage=preparing"])
    }

    func testCopiesThatCannotUpdateThemselvesGetTheReleasePageAndSteps() {
        let cases: [(InstallMethod, String)] = [
            (.manual(.runningAsRoot), "without sudo"),
            (.manual(.appNotReplaceable), "Move Hotshot.app to Applications"),
            (.manual(.copiedBinary), "From source"),
        ]
        for (method, step) in cases {
            answers = [true]
            controller(method).installUpdate()
            XCTAssertEqual(prompts.last?.title, "Hotshot v0.4.0 is available")
            XCTAssertTrue(prompts.last?.text.contains(step) == true, step)
            XCTAssertEqual(log, ["open \(page)"])
        }
        controller(app).installUpdate()
        XCTAssertEqual(log, [], "Cancel opens nothing")
    }

    /// An app-bundle update is never turned away for missing developer
    /// tools (issue #544): the ready-made app download needs none, and the
    /// Updater is the one that says what a source build is missing.
    func testAnAppWithoutDeveloperToolsStillStartsTheUpdate() {
        answers = [true]
        ended = expectation(description: "quit")
        install = { _ in }
        // Held for the wait below: installUpdate() finishes on a background
        // queue through a weak self, so a controller nobody keeps alive never
        // reaches finish() and "quit" is never called.
        let controller = controller(app)
        controller.installUpdate()
        XCTAssertEqual(prompts.last?.title, "Update Hotshot from v0.3.1 to v0.4.0?")
        XCTAssertEqual(prompts.last?.buttons, ["Update", "Cancel"])
        wait(for: [ended!], timeout: 5)
        XCTAssertEqual(log, ["INFO update.started v0.4.0", "INFO update.installed v0.4.0", "quit"])
    }

    func testDeveloperToolsAreFoundWhereTheTestsRun() {
        XCTAssertTrue(developerToolsInstalled(), "swift test needs them")
    }

    func testEveryStageHasMenuText() {
        for stage in UpdateStage.allCases { XCTAssertFalse(stage.menuText.isEmpty) }
    }
}
