import AppKit
import HotshotCore
import XCTest

@testable import HotshotApp

/// Covers the screenshot-folder watch shell extracted in #106. Most tests
/// drive `checkForNewScreenshots()` directly over a temp directory so the
/// snapshot/diff/candidate/newest pipeline and its bounded diagnostics are
/// exercised without waiting on a real filesystem event; the "live watch"
/// section at the end lets the real `DispatchSource` and debounce timer fire
/// so the wiring between them is covered too. That section arms the watcher
/// with `testDebounceSeconds` instead of the production 1.5s debounce (#529),
/// so it costs milliseconds per test while still exercising the real timer.
final class ScreenshotWatcherTests: XCTestCase {
    private var directory: String!
    private var events: [Event] = []
    private var verbose = false

    /// Debounce the live-watch tests arm the watcher with. Small enough that
    /// each `wait(for:)` returns in milliseconds, large enough that the burst
    /// of filesystem events a test provokes still collapses into one check.
    private static let testDebounceSeconds: TimeInterval = 0.05

    private struct Event {
        let event: String
        let severity: DiagnosticSeverity
        let path: String?
        let count: Int?
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = try makeDirectory().path
        events = []
        verbose = false
    }

    override func tearDownWithError() throws {
        try super.tearDownWithError()
    }

    /// Same scratch-directory convention as `HotshotCoreTests`: a per-test
    /// directory under `.build`, removed on teardown.
    private func makeDirectory() throws -> URL {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build")
            .appendingPathComponent("HotshotAppTests")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: - Helpers

    private func makeWatcher(directoryOverride: String? = nil) -> ScreenshotWatcher {
        let dir = directoryOverride ?? directory!
        return makeWatcher(screenshotDirectory: { dir })
    }

    private func makeWatcher(
        screenshotDirectory: @escaping () -> String,
        visibilityDate: @escaping (String) -> Date? = fileVisibilityDate(atPath:),
        debounceSeconds: TimeInterval = ScreenshotWatcherTests.testDebounceSeconds
    ) -> ScreenshotWatcher {
        return ScreenshotWatcher(
            screenshotDirectory: screenshotDirectory,
            verboseDiagnostics: { [weak self] in self?.verbose ?? false },
            diagnostic: { [weak self] event, severity, path, count in
                self?.events.append(
                    Event(event: event, severity: severity, path: path, count: count))
            },
            visibilityDate: visibilityDate,
            debounceSeconds: debounceSeconds)
    }

    @discardableResult
    private func writeFile(
        _ name: String, ageSeconds: TimeInterval = 0, in dir: String? = nil
    ) throws -> String {
        let path = ((dir ?? directory) as NSString).appendingPathComponent(name)
        try Data([0x00]).write(to: URL(fileURLWithPath: path))
        if ageSeconds > 0 {
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-ageSeconds)], ofItemAtPath: path)
        }
        return path
    }

    private func setQuarantine(on path: String) throws {
        let value = Array("0083;00000000;Safari;".utf8)
        let rc = value.withUnsafeBufferPointer { buf in
            setxattr(path, QUARANTINE_XATTR, buf.baseAddress, buf.count, 0, 0)
        }
        if rc != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    // MARK: - checkForNewScreenshots

    func testFiresOnceWithTheNewestFreshScreenshot() throws {
        try writeFile("older.png", ageSeconds: 2)
        let newest = try writeFile("newest.png")
        var injected: [String] = []
        let watcher = makeWatcher()
        watcher.onNewScreenshot = { injected.append($0) }

        watcher.checkForNewScreenshots()

        XCTAssertEqual(injected, [newest])
        XCTAssertEqual(events.last?.event, "watcher.new_screenshot")
    }

    func testInjectsCaptureWhoseMtimeIsOldButBecameVisibleJustNow() throws {
        // setAttributes bumps ctime to now, like the rename of a late-dismissed thumbnail.
        let shot = try writeFile("Screenshot 2026-10-06 at 09.41.12.png", ageSeconds: 30)
        var injected: [String] = []
        let watcher = makeWatcher()
        watcher.onNewScreenshot = { injected.append($0) }

        watcher.checkForNewScreenshots()

        XCTAssertEqual(injected, [shot])
        XCTAssertNil(events.first { $0.event == "watcher.stale_skipped" })
    }

    func testReportsStaleRefusalsAsACountAndNamesOnlyWhenVerbose() throws {
        try writeFile("b.png")
        try writeFile("a.png")
        var injected: [String] = []
        let watcher = makeWatcher(screenshotDirectory: { self.directory }) { _ in
            Date().addingTimeInterval(-60)
        }
        watcher.onNewScreenshot = { injected.append($0) }

        watcher.checkForNewScreenshots()
        verbose = true
        try writeFile("c.png")
        watcher.checkForNewScreenshots()

        XCTAssertEqual(injected, [])
        let skipped = events.filter { $0.event == "watcher.stale_skipped" }
        XCTAssertEqual(skipped.map(\.count), [2, 1, nil])
        XCTAssertEqual(skipped.last?.path, "c.png")
        XCTAssertEqual(skipped.first?.severity, .warn)
        XCTAssertNil(skipped.first?.path, "filenames must stay out of normal diagnostics")
    }

    func testIgnoresHiddenStaleNonImageAndOwnOutputFiles() throws {
        try writeFile(".Screenshot in progress.png")
        try writeFile("notes.txt")
        try writeFile("hotshot-20240101-120000.png")
        var injected: [String] = []
        let watcher = makeWatcher()
        watcher.onNewScreenshot = { injected.append($0) }

        watcher.checkForNewScreenshots()

        XCTAssertEqual(injected, [], "nothing here is an injectable new screenshot")
        XCTAssertNil(events.first { $0.event == "watcher.new_screenshot" })
        XCTAssertNil(events.first { $0.event == "watcher.quarantined_skipped" })
    }

    func testRefusesQuarantinedDownloadsAndReportsOnlyACount() throws {
        let download = try writeFile("cute.png")
        try setQuarantine(on: download)
        var injected: [String] = []
        let watcher = makeWatcher()
        watcher.onNewScreenshot = { injected.append($0) }

        watcher.checkForNewScreenshots()

        XCTAssertEqual(injected, [], "a downloaded file is not a screenshot the user took")
        XCTAssertNil(events.first { $0.event == "watcher.new_screenshot" })
        let skipped = events.filter { $0.event == "watcher.quarantined_skipped" }
        XCTAssertEqual(skipped.count, 1)
        XCTAssertEqual(skipped.first?.severity, .warn)
        XCTAssertEqual(skipped.first?.count, 1)
        XCTAssertNil(skipped.first?.path, "filenames must stay out of normal diagnostics")
    }

    func testQuarantinedDownloadDoesNotShadowARealCapture() throws {
        let shot = try writeFile("Screenshot 2026-10-06 at 09.41.12.png", ageSeconds: 2)
        let download = try writeFile("cute.png")
        try setQuarantine(on: download)
        var injected: [String] = []
        let watcher = makeWatcher()
        watcher.onNewScreenshot = { injected.append($0) }

        watcher.checkForNewScreenshots()

        XCTAssertEqual(injected, [shot])
    }

    func testVerboseDiagnosticsNameTheQuarantinedFiles() throws {
        verbose = true
        try setQuarantine(on: try writeFile("b.png"))
        try setQuarantine(on: try writeFile("a.png"))

        makeWatcher().checkForNewScreenshots()

        let named = events.filter { $0.event == "watcher.quarantined_skipped" && $0.path != nil }
        XCTAssertEqual(named.first?.path, "a.png, b.png")
    }

    func testReportsOnlyACountInNormalDiagnostics() throws {
        try writeFile("one.png")
        try writeFile("two.png")

        makeWatcher().checkForNewScreenshots()

        let newFiles = events.filter { $0.event == "watcher.new_files" }
        XCTAssertEqual(newFiles.count, 1)
        XCTAssertEqual(newFiles.first?.count, 2)
        XCTAssertNil(newFiles.first?.path, "filenames must stay out of normal diagnostics")
    }

    func testVerboseDiagnosticsAddTheFileNames() throws {
        verbose = true
        try writeFile("one.png")
        try writeFile("two.png")

        makeWatcher().checkForNewScreenshots()

        let named = events.filter { $0.event == "watcher.new_files" && $0.path != nil }
        XCTAssertEqual(named.first?.path, "one.png, two.png")
    }

    func testSecondCheckWithoutChangesStaysQuiet() throws {
        try writeFile("shot.png")
        var injected: [String] = []
        let watcher = makeWatcher()
        watcher.onNewScreenshot = { injected.append($0) }

        watcher.checkForNewScreenshots()
        events = []
        watcher.checkForNewScreenshots()

        XCTAssertEqual(injected.count, 1)
        XCTAssertEqual(events.count, 0)
    }

    func testOnlyFilesAppearingAfterStartAreNew() throws {
        try writeFile("pre-existing.png")
        var injected: [String] = []
        let watcher = makeWatcher()
        watcher.onNewScreenshot = { injected.append($0) }

        watcher.start()
        let fresh = try writeFile("fresh.png")
        watcher.checkForNewScreenshots()
        watcher.stop()

        XCTAssertEqual(injected, [fresh])
        XCTAssertNotNil(events.first { $0.event == "watcher.started" })
    }

    func testListingFailureIsReportedOncePerFolderUntilItRecovers() {
        var listable = false
        let watcher = ScreenshotWatcher(
            screenshotDirectory: { self.directory },
            verboseDiagnostics: { false },
            diagnostic: { [weak self] event, severity, path, count in
                self?.events.append(
                    Event(event: event, severity: severity, path: path, count: count))
            },
            listFiles: { _ in
                if listable { return [] }
                throw CocoaError(.fileReadNoPermission)
            })
        func failures() -> [Event] { events.filter { $0.event == "watcher.list_failed" } }

        watcher.start()
        watcher.checkForNewScreenshots()

        XCTAssertEqual(events.map(\.event), ["watcher.started", "watcher.list_failed"])
        XCTAssertEqual(failures().first?.severity, .error)
        XCTAssertEqual(failures().first?.path, directory)

        listable = true
        watcher.checkForNewScreenshots()
        listable = false
        watcher.checkForNewScreenshots()
        XCTAssertEqual(failures().count, 2, "a failure after recovery is reported again")

        watcher.stop()
        watcher.start()
        XCTAssertEqual(failures().count, 3, "a restarted watch reports it again")
        watcher.stop()
    }

    func testStartReportsOpenFailureForAnUnopenableDirectory() {
        let watcher = makeWatcher(directoryOverride: "/dev/null/hotshot-not-a-directory")

        watcher.start()
        defer { watcher.stop() }

        let failure = events.first { $0.event == "watcher.open_failed" }
        XCTAssertNotNil(failure)
        XCTAssertEqual(failure?.severity, .error)
        XCTAssertNil(events.first { $0.event == "watcher.started" })
    }

    func testDirectoryChangeIsLoggedOnlyWhenVerbose() throws {
        let watcher = makeWatcher()

        watcher.handleDirectoryChange()
        XCTAssertNil(events.first { $0.event == "watcher.directory_change" })

        verbose = true
        watcher.handleDirectoryChange()
        watcher.stop()

        XCTAssertNotNil(events.first { $0.event == "watcher.directory_change" })
    }

    /// The app constructs the watcher without a debounce override, so the
    /// default must stay the production constant: the injectable parameter
    /// exists so tests can shorten the wait, not to change app behavior (#529).
    func testDebounceDefaultsToTheProductionConstant() {
        let watcher = ScreenshotWatcher(
            screenshotDirectory: { self.directory },
            verboseDiagnostics: { false },
            diagnostic: { _, _, _, _ in })

        XCTAssertEqual(watcher.debounceSeconds, WATCH_DEBOUNCE_SECONDS)
    }

    // MARK: - Live watch (real DispatchSource + debounce timer)

    /// A file written into the watched directory must reach `onNewScreenshot`
    /// through the real kqueue source and the debounce timer — the only path
    /// the app itself uses. Guards the event mask, `resume()`, and the
    /// timer-to-check hand-off, none of which the direct-call tests touch.
    func testLiveWatchInjectsAFileWrittenAfterStart() throws {
        let watcher = makeWatcher()
        let fired = expectation(description: "debounced check injects the new screenshot")
        var injected: [String] = []
        watcher.onNewScreenshot = {
            injected.append($0)
            fired.fulfill()
        }

        watcher.start()
        defer { watcher.stop() }
        let fresh = try writeFile("Screenshot 2026-10-07 at 09.45.00.png")
        try writeFile("notes.txt")

        wait(for: [fired], timeout: Self.testDebounceSeconds + 1)

        XCTAssertEqual(injected, [fresh])
        let newFiles = events.filter { $0.event == "watcher.new_files" }
        XCTAssertEqual(newFiles.count, 1, "both writes land in one debounced check")
        XCTAssertEqual(newFiles.first?.count, 1, "notes.txt is not a screenshot")
    }

    /// Every directory change inside the debounce window must cancel and
    /// re-arm the timer, so a burst of events yields exactly one check (and
    /// exactly one injection — `assertForOverFulfill` catches a second).
    func testRepeatedDirectoryChangesCollapseIntoOneDebouncedCheck() throws {
        let fresh = try writeFile("shot.png")
        let watcher = makeWatcher()
        let fired = expectation(description: "exactly one debounced check")
        var injected: [String] = []
        watcher.onNewScreenshot = {
            injected.append($0)
            fired.fulfill()
        }

        watcher.handleDirectoryChange()
        watcher.handleDirectoryChange()
        watcher.handleDirectoryChange()

        wait(for: [fired], timeout: Self.testDebounceSeconds + 1)
        watcher.stop()

        XCTAssertEqual(injected, [fresh])
        XCTAssertEqual(events.filter { $0.event == "watcher.new_files" }.count, 1)
    }

    /// `stop()` during the debounce window must cancel the pending check so
    /// a watcher that was turned off never injects late.
    func testStopCancelsAPendingDebouncedCheck() throws {
        try writeFile("shot.png")
        let watcher = makeWatcher()
        let notFired = expectation(description: "no check after stop")
        notFired.isInverted = true
        watcher.onNewScreenshot = { _ in notFired.fulfill() }

        watcher.handleDirectoryChange()
        watcher.stop()

        wait(for: [notFired], timeout: Self.testDebounceSeconds + 0.5)

        XCTAssertNil(events.first { $0.event == "watcher.new_files" })
    }

    // MARK: - Folder rebind (#210)

    /// `start()` re-reads `screenshotDirectory`, so calling it again after
    /// the user picks a new folder must move the live kqueue watch there:
    /// a screenshot written into the new folder is injected through the
    /// real source and debounce timer, exactly as the app path relies on
    /// after `MenuModel.applyScreenshotDirectoryChange`. Before #210 the
    /// watch stayed bound to the old folder and never saw the new one.
    func testRestartAfterFolderChangeWatchesTheNewFolder() throws {
        let oldDir = directory!
        let newDir = try makeDirectory().path
        var current = oldDir
        let watcher = makeWatcher(screenshotDirectory: { current })
        let fired = expectation(description: "screenshot in the new folder is injected")
        var injected: [String] = []
        watcher.onNewScreenshot = {
            injected.append($0)
            fired.fulfill()
        }

        watcher.start()
        current = newDir
        watcher.start()
        defer { watcher.stop() }

        let fresh = try writeFile("Screenshot 2026-10-13 at 12.00.00.png", in: newDir)

        wait(for: [fired], timeout: Self.testDebounceSeconds + 1)

        XCTAssertEqual(injected, [fresh])
        XCTAssertEqual(
            events.filter { $0.event == "watcher.started" }.map(\.path),
            [oldDir, newDir],
            "each start() binds to the folder current at that moment")
    }

    /// The second `start()` must also drop the old folder from the baseline
    /// snapshot: a file that appears in the previous folder afterwards is
    /// neither injected nor counted, only files in the new folder are.
    func testRestartAfterFolderChangeIgnoresTheOldFolder() throws {
        let oldDir = directory!
        let newDir = try makeDirectory().path
        var current = oldDir
        let watcher = makeWatcher(screenshotDirectory: { current })
        var injected: [String] = []
        watcher.onNewScreenshot = { injected.append($0) }

        watcher.start()
        current = newDir
        watcher.start()
        defer { watcher.stop() }

        try writeFile("stale-folder.png", in: oldDir)
        watcher.checkForNewScreenshots()
        XCTAssertEqual(injected, [], "a file in the old folder is not a new screenshot")
        XCTAssertNil(events.first { $0.event == "watcher.new_files" })

        let fresh = try writeFile("fresh.png", in: newDir)
        watcher.checkForNewScreenshots()
        XCTAssertEqual(injected, [fresh])
    }

    // MARK: - Stale fd vs current folder (#218)

    /// The folder closure can change without a `start()` (the macOS location
    /// default is re-read on every call), but the fd and baseline stay bound
    /// to the folder opened at `start()`. A check must keep diffing that
    /// folder, not report whatever already sits in the new one.
    func testCheckKeepsDiffingTheFolderTheWatchIsBoundTo() throws {
        let dirA = directory!
        let dirB = try makeDirectory().path
        var current = dirA
        let watcher = makeWatcher(screenshotDirectory: { current })
        var injected: [String] = []
        watcher.onNewScreenshot = { injected.append($0) }

        watcher.start()
        defer { watcher.stop() }
        current = dirB
        try writeFile("Screenshot 2026-10-15 at 10.00.00.png", in: dirB)
        watcher.checkForNewScreenshots()

        XCTAssertEqual(injected, [], "a file in the unwatched folder is not a new screenshot")
        XCTAssertNil(events.first { $0.event == "watcher.new_files" })

        let fresh = try writeFile("Screenshot 2026-10-15 at 10.00.01.png", in: dirA)
        watcher.checkForNewScreenshots()

        XCTAssertEqual(injected, [fresh], "the watch still follows the folder it was started on")
    }

    // MARK: - Follow external folder change (#286)

    /// The macOS location default can change under a running watch; a
    /// reconcile must re-bind to the new folder and drop the old one.
    func testReconcileFollowsAChangedFolder() throws {
        let dirA = directory!
        let dirB = try makeDirectory().path
        var current = dirA
        let watcher = makeWatcher(screenshotDirectory: { current })
        let fired = expectation(description: "debounced check injects the file in the new folder")
        var injected: [String] = []
        watcher.onNewScreenshot = {
            injected.append($0)
            fired.fulfill()
        }

        watcher.start()
        defer { watcher.stop() }
        current = dirB
        watcher.reconcileDirectory()

        let changed = events.filter { $0.event == "watcher.directory_changed" }
        XCTAssertEqual(changed.map(\.path), [dirB])
        XCTAssertEqual(changed.first?.severity, .info)
        XCTAssertNil(changed.first?.count)
        XCTAssertEqual(events.filter { $0.event == "watcher.started" }.map(\.path), [dirA, dirB])

        try writeFile("Screenshot 2026-10-15 at 10.00.00.png", in: dirA)
        let fresh = try writeFile("Screenshot 2026-10-15 at 10.00.01.png", in: dirB)

        wait(for: [fired], timeout: Self.testDebounceSeconds + 1)

        XCTAssertEqual(injected, [fresh], "only the new folder is watched")
    }

    func testReconcileWithUnchangedFolderDoesNothing() {
        let watcher = makeWatcher()

        watcher.start()
        defer { watcher.stop() }
        watcher.reconcileDirectory()

        XCTAssertNil(events.first { $0.event == "watcher.directory_changed" })
        XCTAssertEqual(events.filter { $0.event == "watcher.started" }.count, 1)
    }

    func testReconcileReattachesAfterDirectoryIsRecreated() throws {
        let watcher = makeWatcher()
        let fired = expectation(description: "recreated folder receives filesystem events")
        var injected: [String] = []
        watcher.onNewScreenshot = {
            injected.append($0)
            fired.fulfill()
        }
        watcher.start()
        defer { watcher.stop() }

        try FileManager.default.removeItem(atPath: directory)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try writeFile("existing.png")
        watcher.reconcileDirectory()
        XCTAssertEqual(events.filter { $0.event == "watcher.started" }.count, 2)

        let fresh = try writeFile("fresh.png")
        wait(for: [fired], timeout: Self.testDebounceSeconds + 1)
        XCTAssertEqual(injected, [fresh], "the new baseline excludes existing files")
    }

    func testReconcileReattachesAfterDirectoryIsRenamed() throws {
        let watcher = makeWatcher()
        let renamed = directory + "-renamed"
        addTeardownBlock { try? FileManager.default.removeItem(atPath: renamed) }
        let fired = expectation(description: "replacement folder receives filesystem events")
        var injected: [String] = []
        watcher.onNewScreenshot = {
            injected.append($0)
            fired.fulfill()
        }
        watcher.start()
        defer { watcher.stop() }

        try FileManager.default.moveItem(atPath: directory, toPath: renamed)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        watcher.reconcileDirectory()
        try writeFile("old.png", in: renamed)
        let fresh = try writeFile("fresh.png")
        wait(for: [fired], timeout: Self.testDebounceSeconds + 1)
        XCTAssertEqual(injected, [fresh])
        XCTAssertEqual(events.filter { $0.event == "watcher.started" }.count, 2)
    }

    func testReconcileRecreatesMissingDirectory() throws {
        let watcher = makeWatcher()
        watcher.start()
        defer { watcher.stop() }

        try FileManager.default.removeItem(atPath: directory)
        watcher.reconcileDirectory()
        XCTAssertEqual(events.filter { $0.event == "watcher.started" }.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory))
    }

    func testReconcileKeepsOldWatchWhenNewFolderCannotBeOpened() throws {
        let dirA = directory!
        // A regular file as the parent makes the new path unopenable (ENOTDIR).
        let blocker = try writeFile("not-a-directory", in: dirA)
        let unopenable = (blocker as NSString).appendingPathComponent("screenshots")
        var current = dirA
        let watcher = makeWatcher(screenshotDirectory: { current })
        let fired = expectation(description: "debounced check still injects from the old folder")
        var injected: [String] = []
        watcher.onNewScreenshot = {
            injected.append($0)
            fired.fulfill()
        }

        watcher.start()
        defer { watcher.stop() }
        current = unopenable
        watcher.reconcileDirectory()

        XCTAssertNil(events.first { $0.event == "watcher.directory_changed" })
        XCTAssertEqual(events.filter { $0.event == "watcher.open_failed" }.map(\.path), [unopenable])
        XCTAssertEqual(events.filter { $0.event == "watcher.started" }.map(\.path), [dirA])

        let fresh = try writeFile("Screenshot 2026-10-15 at 10.00.02.png", in: dirA)
        wait(for: [fired], timeout: Self.testDebounceSeconds + 1)
        XCTAssertEqual(injected, [fresh], "the old folder is still watched")
    }

    func testReconcileWhenNotStartedIsANoOp() throws {
        var current = directory!
        let watcher = makeWatcher(screenshotDirectory: { current })

        current = try makeDirectory().path
        watcher.reconcileDirectory()

        XCTAssertTrue(events.isEmpty)
    }

    // MARK: - Recover from a failed start (#327)

    /// A `start()` that cannot open the folder leaves no live watch; the
    /// reconcile timer must re-arm it once the folder becomes openable.
    func testReconcileRetriesAStartThatFailedToOpenTheFolder() throws {
        let blocker = try writeFile("not-a-directory")
        let target = (blocker as NSString).appendingPathComponent("screenshots")
        let watcher = makeWatcher(screenshotDirectory: { target })
        let fired = expectation(description: "recovered watch injects a new screenshot")
        var injected: [String] = []
        watcher.onNewScreenshot = {
            injected.append($0)
            fired.fulfill()
        }

        watcher.start()
        defer { watcher.stop() }
        XCTAssertEqual(events.filter { $0.event == "watcher.open_failed" }.count, 1)
        XCTAssertNil(events.first { $0.event == "watcher.started" })

        // Still unopenable: the retry fails again and stays armed for the next
        // tick, without logging the same failure again.
        watcher.reconcileDirectory()
        watcher.reconcileDirectory()
        XCTAssertEqual(events.filter { $0.event == "watcher.open_failed" }.count, 1)
        XCTAssertNil(events.first { $0.event == "watcher.started" })

        // The folder becomes openable (the blocking file goes away).
        try FileManager.default.removeItem(atPath: blocker)
        watcher.reconcileDirectory()
        XCTAssertEqual(events.filter { $0.event == "watcher.started" }.map(\.path), [target])

        let fresh = try writeFile("Screenshot 2026-10-15 at 10.00.03.png", in: target)
        wait(for: [fired], timeout: Self.testDebounceSeconds + 1)
        XCTAssertEqual(injected, [fresh])
    }

    /// The reconcile timer must not log the same open failure every tick while
    /// the old folder stays watched; a different unopenable folder is reported.
    func testReconcileReportsAnUnopenableFolderOncePerPath() throws {
        let dirA = directory!
        let blocker = try writeFile("not-a-directory", in: dirA)
        let unopenable = (blocker as NSString).appendingPathComponent("screenshots")
        let other = (blocker as NSString).appendingPathComponent("other")
        var current = dirA
        let watcher = makeWatcher(screenshotDirectory: { current })

        watcher.start()
        defer { watcher.stop() }
        current = unopenable
        watcher.reconcileDirectory()
        watcher.reconcileDirectory()
        watcher.reconcileDirectory()
        XCTAssertEqual(events.filter { $0.event == "watcher.open_failed" }.map(\.path), [unopenable])

        current = other
        watcher.reconcileDirectory()
        watcher.reconcileDirectory()
        XCTAssertEqual(
            events.filter { $0.event == "watcher.open_failed" }.map(\.path), [unopenable, other])
    }

    /// After the folder recovers, or the caller stops and starts again, a new
    /// failure of the same folder is reported again.
    func testOpenFailureIsReportedAgainAfterRecoveryOrRestart() throws {
        let blocker = try writeFile("not-a-directory")
        let target = (blocker as NSString).appendingPathComponent("screenshots")
        let watcher = makeWatcher(screenshotDirectory: { target })
        defer { watcher.stop() }

        watcher.start()
        watcher.stop()
        watcher.start()
        XCTAssertEqual(events.filter { $0.event == "watcher.open_failed" }.count, 2)

        try FileManager.default.removeItem(atPath: blocker)
        watcher.reconcileDirectory()
        XCTAssertEqual(events.filter { $0.event == "watcher.started" }.map(\.path), [target])

        // The recovered folder's parent goes back to being a regular file.
        watcher.stop()
        try FileManager.default.removeItem(atPath: blocker)
        try writeFile("not-a-directory")
        watcher.start()
        XCTAssertEqual(events.filter { $0.event == "watcher.open_failed" }.count, 3)
    }

    func testReconcileAfterStopDoesNotRestartTheWatch() {
        let watcher = makeWatcher()

        watcher.start()
        watcher.stop()
        events = []
        watcher.reconcileDirectory()

        XCTAssertTrue(events.isEmpty)
    }
}
