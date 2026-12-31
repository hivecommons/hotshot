import HotshotCore
import XCTest

@testable import HotshotApp

/// Runs the updater against a pretend Homebrew and a pretend app folder in a
/// temporary directory. The commands are faked; the files are real, so what
/// is on disk after each outcome is what a user would be left with.
final class UpdaterTests: XCTestCase {
    private let files = FileManager.default
    private let release = ReleaseVersion(tag: "v0.4.0")!
    /// Symlinks resolved, as the running binary's own path is.
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("hotshot-updater-\(UUID().uuidString)")
    private var work: URL { root.appendingPathComponent("work") }

    private var commands: [Command] = []
    private var stages: [UpdateStage] = []
    private var launched: [LaunchTarget] = []
    private var stopped = 0
    private var slept: TimeInterval = 0

    /// Version the started copy reports; nil when it never reports.
    private var reports: String? = "0.4.0"
    /// Whether the started copy is still running, by how often it was asked.
    private var isRunning: (Int) -> Bool = { _ in true }
    private var canLaunch = true
    /// Whether the Mac seems to have Apple's command line developer tools.
    private var hasDeveloperTools = true

    override func setUpWithError() throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: applications.path)
        try? files.removeItem(at: root)
    }

    private func update(_ method: InstallMethod, run: @escaping (Command) throws -> CommandResult) throws {
        try Updater(
            workDirectory: work,
            run: { [unowned self] command in
                self.commands.append(command)
                return try run(command)
            },
            launch: { [unowned self] target, environment in
                self.launched.append(target)
                guard self.canLaunch else { throw CocoaError(.executableNotLoadable) }
                if let version = self.reports { confirmLaunch(version: version, environment: environment) }
                var asked = 0
                return LaunchedCopy(
                    isRunning: {
                        asked += 1
                        return self.isRunning(asked)
                    },
                    stop: { self.stopped += 1 })
            },
            sleep: { [unowned self] in self.slept += $0 },
            progress: { [unowned self] in self.stages.append($0) },
            hasDeveloperTools: { [unowned self] in self.hasDeveloperTools }
        ).update(to: release, method: method)
    }

    private func assertFails(
        _ stage: UpdateStage, _ text: String, line: UInt = #line, _ body: () throws -> Void
    ) {
        XCTAssertThrowsError(try body(), line: line) { error in
            let failure = error as? UpdateFailure
            XCTAssertEqual(failure?.stage, stage, line: line)
            XCTAssertTrue(failure?.message.contains(text) == true, "\(error)", line: line)
        }
    }

    // MARK: - App bundle

    private var applications: URL { root.appendingPathComponent("Applications") }
    private var app: URL { applications.appendingPathComponent("Hotshot.app") }

    private func makeApp(at url: URL, version: String, identifier: String = Updater.bundleIdentifier) throws {
        let contents = url.appendingPathComponent("Contents")
        try files.createDirectory(
            at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try (["CFBundleIdentifier": identifier, "CFBundleVersion": version] as NSDictionary)
            .write(to: contents.appendingPathComponent("Info.plist"))
        XCTAssertTrue(
            files.createFile(
                atPath: contents.appendingPathComponent("MacOS/hotshot").path, contents: Data(),
                attributes: [.posixPermissions: 0o755]))
    }

    private func installedAppVersion() -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String
    }

    /// `git` and `scripts/bundle.sh`, building an app that says `version`.
    /// The release's ready-made app is absent (the `curl` for it fails), as
    /// for every release cut before the app download existed.
    private func updateApp(
        version: String = "0.4.0", identifier: String = Updater.bundleIdentifier, tag: String = "v0.4.0",
        failing: String? = nil, afterBuild: @escaping () throws -> Void = {}
    ) throws {
        try makeApp(at: app, version: "0.3.1")
        try update(.appBundle(path: app.path)) { [unowned self] command in
            if command.path == "/usr/bin/curl" { return CommandResult(status: 1) }
            if let failing, command.arguments.joined(separator: " ").contains(failing) {
                return CommandResult(status: 1)
            }
            if command.arguments.contains("describe") { return CommandResult(status: 0, output: tag + "\n") }
            if command.path == "/bin/bash" {
                try self.makeApp(
                    at: self.work.appendingPathComponent("source/Hotshot.app"), version: version,
                    identifier: identifier)
                try afterBuild()
            }
            return CommandResult(status: 0)
        }
    }

    func testAppIsBuiltFromTheTagAndReplaced() throws {
        try updateApp()
        XCTAssertEqual(installedAppVersion(), "0.4.0")
        XCTAssertEqual(launched, [.app(app)])
        XCTAssertEqual(
            stages, [.preparing, .downloading, .downloading, .building, .checking, .restarting])
        XCTAssertEqual(stopped, 0)
        XCTAssertEqual(slept, Updater.settleTime)
        XCTAssertFalse(files.fileExists(atPath: work.path), "nothing is left behind")

        // The ready-made app is tried first (issue #544); only its failure
        // falls back to the source.
        let curl = try XCTUnwrap(commands.first)
        XCTAssertEqual(curl.path, "/usr/bin/curl")
        XCTAssertEqual(curl.arguments.last, Updater.appZipURL(for: release).absoluteString)
        let clone = try XCTUnwrap(commands.first { $0.arguments.first == "clone" })
        XCTAssertEqual(
            clone.arguments,
            [
                "clone", "--quiet", "--depth", "1", "--branch", "v0.4.0",
                "https://github.com/hivecommons/hotshot.git", work.appendingPathComponent("source").path,
            ])
        XCTAssertEqual(clone.environment["GIT_ALLOW_PROTOCOL"], "https")
        XCTAssertEqual(clone.environment["GIT_CONFIG_GLOBAL"], "/dev/null")
        XCTAssertFalse(commands.contains { $0.path.contains("sudo") || $0.arguments.contains("--install") })
    }

    func testAFailedDownloadOrBuildLeavesTheAppAlone() {
        for (failing, stage, text) in [
            ("clone", UpdateStage.downloading, "could not download v0.4.0"),
            ("describe", .downloading, "not v0.4.0"),
            ("bundle.sh", .building, "could not be built"),
        ] {
            try? files.removeItem(at: applications)
            assertFails(stage, text) { try updateApp(failing: failing) }
            XCTAssertEqual(installedAppVersion(), "0.3.1", failing)
            XCTAssertFalse(files.fileExists(atPath: work.path), failing)
        }
        XCTAssertEqual(launched, [])
    }

    // MARK: - App bundle from the published download (issue #544)

    /// `curl`, `shasum`, `ditto` and `codesign`, delivering a published app
    /// that says `version`. `digest` overrides the published checksum,
    /// `zipVersion`/`identifier` the app inside the zip, and `dittoFails`
    /// makes the checked zip fail to extract; the source
    /// fallback (`git`, `bundle.sh`) is answered too, so a download that
    /// does not check out can be seen to build instead.
    private func updateAppFromZip(
        version: String = "0.4.0", identifier: String = Updater.bundleIdentifier,
        zipVersion: String? = nil, digest: String? = nil, publishChecksum: Bool = true,
        signed: Bool = false, validSignature: Bool = true, zipMissing: Bool = false,
        dittoFails: Bool = false
    ) throws {
        try makeApp(at: app, version: "0.3.1")
        try update(.appBundle(path: app.path)) { [unowned self] command in
            if command.path == "/usr/bin/curl" {
                if zipMissing { return CommandResult(status: 1) }
                guard let flag = command.arguments.firstIndex(of: "-o") else {
                    return CommandResult(status: 1)
                }
                let target = URL(fileURLWithPath: command.arguments[flag + 1])
                if target.path.hasSuffix(".sha256") {
                    if publishChecksum {
                        try "\(digest ?? "gooddigest")  hotshot-0.4.0-macos.zip\n".write(
                            to: target, atomically: true, encoding: .utf8)
                    }
                } else {
                    XCTAssertTrue(
                        files.createFile(atPath: target.path, contents: Data("ZIP-BYTES".utf8)))
                }
                return CommandResult(status: 0)
            }
            if command.path == "/usr/bin/shasum" {
                return CommandResult(status: 0, output: "gooddigest  \(command.arguments.last ?? "")\n")
            }
            if command.path == "/usr/bin/ditto" {
                if dittoFails { return CommandResult(status: 1) }
                try self.makeApp(
                    at: self.work.appendingPathComponent("download/Hotshot.app"),
                    version: zipVersion ?? version, identifier: identifier)
                return CommandResult(status: 0)
            }
            if command.path == "/usr/bin/codesign" {
                if command.arguments.contains("--verify") {
                    return CommandResult(status: validSignature ? 0 : 1)
                }
                return CommandResult(status: signed ? 0 : 1)
            }
            if command.arguments.contains("describe") { return CommandResult(status: 0, output: "v0.4.0\n") }
            if command.path == "/bin/bash" {
                try self.makeApp(
                    at: self.work.appendingPathComponent("source/Hotshot.app"), version: version,
                    identifier: identifier)
            }
            return CommandResult(status: 0)
        }
    }

    func testThePublishedAppIsDownloadedAndReplaced() throws {
        try updateAppFromZip()
        XCTAssertEqual(installedAppVersion(), "0.4.0")
        XCTAssertEqual(launched, [.app(app)])
        XCTAssertEqual(stages, [.preparing, .downloading, .checking, .restarting])
        XCTAssertFalse(files.fileExists(atPath: work.path), "nothing is left behind")
        // The zip and its checksum were both fetched, and nothing was built.
        XCTAssertEqual(commands.first?.path, "/usr/bin/curl")
        XCTAssertTrue(
            commands.contains { $0.arguments.contains(Updater.appZipURL(for: release).absoluteString) })
        XCTAssertTrue(
            commands.contains {
                $0.arguments.contains(Updater.appZipURL(for: release).absoluteString + ".sha256")
            })
        XCTAssertTrue(commands.contains { $0.path == "/usr/bin/shasum" }, "the checksum is verified")
        XCTAssertFalse(commands.contains { $0.path == "/bin/bash" }, "no build from source")
        XCTAssertFalse(commands.contains { $0.arguments.first == "clone" }, "no source checkout")
        XCTAssertFalse(commands.contains { $0.path.contains("sudo") })
    }

    func testADownloadWithoutItsChecksumFallsBackToTheSource() throws {
        let cases: [(name: String, digest: String?, publishChecksum: Bool)] = [
            ("no checksum published", nil, false),
            ("checksum does not match", "baddigest", true),
        ]
        for (name, digest, publishChecksum) in cases {
            try? files.removeItem(at: applications)
            // Each case is measured on its own, not on what the earlier
            // ones already recorded.
            commands = []
            stages = []
            launched = []
            try updateAppFromZip(digest: digest, publishChecksum: publishChecksum)
            XCTAssertEqual(installedAppVersion(), "0.4.0", name)
            XCTAssertTrue(commands.contains { $0.path == "/usr/bin/shasum" }, name)
            XCTAssertTrue(
                commands.contains { $0.arguments.first == "clone" }, "\(name): built from source")
            XCTAssertEqual(launched.count, 1, name)
        }
    }

    func testAMissingAppDownloadFallsBackToTheSource() throws {
        try updateAppFromZip(zipMissing: true)
        XCTAssertEqual(installedAppVersion(), "0.4.0")
        XCTAssertTrue(commands.contains { $0.arguments.first == "clone" }, "built from source")
        XCTAssertFalse(commands.contains { $0.path == "/usr/bin/shasum" })
        XCTAssertEqual(stages, [.preparing, .downloading, .downloading, .building, .checking, .restarting])
    }

    /// A zip that downloads and matches its checksum but does not extract
    /// (truncated or corrupt) falls back to the source build instead of
    /// installing an app that was never unpacked (issue #557).
    func testADownloadThatDoesNotExtractFallsBackToTheSource() throws {
        try updateAppFromZip(dittoFails: true)
        XCTAssertEqual(installedAppVersion(), "0.4.0", "built from source instead")
        XCTAssertTrue(commands.contains { $0.path == "/usr/bin/shasum" }, "the checksum was checked first")
        XCTAssertTrue(commands.contains { $0.path == "/usr/bin/ditto" }, "extraction was attempted")
        XCTAssertFalse(
            commands.contains { $0.path == "/usr/bin/codesign" }, "nothing extracted is inspected")
        XCTAssertTrue(commands.contains { $0.arguments.first == "clone" }, "built from source")
        XCTAssertEqual(stages, [.preparing, .downloading, .downloading, .building, .checking, .restarting])
        XCTAssertEqual(launched, [.app(app)])
        XCTAssertFalse(files.fileExists(atPath: work.path), "nothing is left behind")
    }

    /// Only the source build needs the developer tools, so a Mac without
    /// them is told how to get them instead of anything being run: `git`
    /// would make macOS pop its install dialog on its own.
    func testABuildFallbackWithoutDeveloperToolsSaysSoInsteadOfRunning() {
        hasDeveloperTools = false
        XCTAssertThrowsError(try updateAppFromZip(zipMissing: true)) { error in
            let failure = error as? UpdateFailure
            XCTAssertEqual(failure?.stage, .downloading)
            XCTAssertTrue(failure?.message.contains("command line developer tools") == true, "\(error)")
            XCTAssertTrue(failure?.message.contains("xcode-select --install") == true, "\(error)")
        }
        XCTAssertEqual(installedAppVersion(), "0.3.1")
        XCTAssertFalse(
            commands.contains { $0.arguments.first == "clone" }, "nothing is run without the tools")
        XCTAssertFalse(files.fileExists(atPath: work.path), "nothing is left behind")
    }

    func testADownloadedAppThatIsNotTheReleaseFallsBackToTheSource() throws {
        try updateAppFromZip(zipVersion: "0.3.9")
        XCTAssertEqual(installedAppVersion(), "0.4.0", "the release asked for was built instead")
        XCTAssertTrue(commands.contains { $0.arguments.first == "clone" })
    }

    func testASignedDownloadIsVerifiedBeforeItIsInstalled() throws {
        try updateAppFromZip(signed: true, validSignature: true)
        XCTAssertEqual(installedAppVersion(), "0.4.0")
        XCTAssertTrue(commands.contains { $0.path == "/usr/bin/codesign" && $0.arguments.contains("--verify") })
        XCTAssertFalse(commands.contains { $0.arguments.first == "clone" }, "no source fallback")
    }

    func testASignedDownloadThatDoesNotVerifyFallsBackToTheSource() throws {
        try updateAppFromZip(signed: true, validSignature: false)
        XCTAssertEqual(installedAppVersion(), "0.4.0", "built from source instead")
        XCTAssertTrue(commands.contains { $0.arguments.first == "clone" })
    }

    func testADownloadedAppThatDoesNotStartGoesBackToThePreviousOne() {
        reports = nil
        assertFails(.restarting, "went back to the version you had") { try updateAppFromZip() }
        XCTAssertEqual(installedAppVersion(), "0.3.1")
        XCTAssertFalse(files.fileExists(atPath: work.path))
    }

    func testOnlyTheReleaseThatWasAskedForIsInstalled() {
        assertFails(.downloading, "not v0.4.0") { try updateApp(tag: "v0.3.9") }
        try? files.removeItem(at: applications)
        assertFails(.checking, "not Hotshot v0.4.0") { try updateApp(version: "0.4.0-1-gbfeae15") }
        try? files.removeItem(at: applications)
        assertFails(.checking, "not Hotshot v0.4.0") { try updateApp(identifier: "com.example.other") }
        XCTAssertEqual(installedAppVersion(), "0.3.1")
        XCTAssertFalse(Updater.isHotshot(root.appendingPathComponent("missing.app"), release: release))
        XCTAssertEqual(launched, [])
    }

    func testThePreviousAppComesBackWhenTheNewOneDoesNotStart() {
        let cases: [(name: String, prepare: () -> Void, stopped: Int)] = [
            ("cannot be launched", { self.canLaunch = false }, 0),
            ("never reports", { self.reports = nil }, 1),
            ("reports another version", { self.reports = "0.3.1" }, 1),
            (
                "quits at once",
                {
                    self.reports = nil
                    self.isRunning = { _ in false }
                }, 1
            ),
            ("quits after reporting", { self.isRunning = { $0 == 1 } }, 1),
        ]
        for (name, prepare, expectedStops) in cases {
            try? files.removeItem(at: applications)
            (canLaunch, reports, isRunning, stopped, slept) = (true, "0.4.0", { _ in true }, 0, 0)
            prepare()
            assertFails(.restarting, "went back to the version you had") { try updateApp() }
            XCTAssertEqual(installedAppVersion(), "0.3.1", name)
            XCTAssertEqual(stopped, expectedStops, name)
            XCTAssertLessThanOrEqual(slept, Updater.launchTimeout, name)
            XCTAssertFalse(files.fileExists(atPath: work.path), name)
        }
    }

    func testAnAppThatCannotBeReplacedStaysWhereItIs() {
        assertFails(.restarting, "could not replace") {
            try updateApp(afterBuild: { [unowned self] in
                try self.files.setAttributes(
                    [.posixPermissions: 0o555], ofItemAtPath: self.applications.path)
            })
        }
        XCTAssertEqual(installedAppVersion(), "0.3.1")
        XCTAssertEqual(launched, [])
    }

    func testThePreviousAppIsKeptWhenItCannotBePutBack() {
        reports = nil
        isRunning = { [unowned self] _ in
            try? self.files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: self.applications.path)
            return false
        }
        let saved = work.appendingPathComponent("Hotshot.app")
        assertFails(.restarting, "saved at \(saved.path)") { try updateApp() }
        XCTAssertTrue(files.fileExists(atPath: saved.path))
    }

    // MARK: - Homebrew

    private var prefix: String { root.appendingPathComponent("brew").path }
    private var link: String { prefix + "/opt/hotshot" }

    private func keg(_ version: String) -> String { "\(prefix)/Cellar/hotshot/\(version)" }

    private func linkKeg(_ version: String) throws {
        try files.createDirectory(atPath: keg(version), withIntermediateDirectories: true)
        try files.createDirectory(atPath: prefix + "/opt", withIntermediateDirectories: true)
        try? files.removeItem(atPath: link)
        try files.createSymbolicLink(atPath: link, withDestinationPath: keg(version))
    }

    private func linkedKeg() -> String? { try? files.destinationOfSymbolicLink(atPath: link) }

    private func updateHomebrew(
        offers: String = "0.4.0", installs: String? = "0.4.0", running: String = "0.3.1",
        failing: String? = nil, linkWorks: Bool = true
    ) throws {
        try linkKeg(running)
        try update(.homebrew(prefix: prefix)) { [unowned self] command in
            XCTAssertEqual(command.path, self.prefix + "/bin/brew")
            let verb = command.arguments[0]
            if verb == failing { return CommandResult(status: 1) }
            switch verb {
            case "info":
                return CommandResult(
                    status: 0, output: #"{"formulae": [{"versions": {"stable": "\#(offers)"}}], "casks": []}"#)
            case "upgrade":
                if let installs { try self.linkKeg(installs) }
            case "link":
                if linkWorks { try self.linkKeg(running) }
            default: break
            }
            return CommandResult(status: 0)
        }
    }

    func testHomebrewUpgradesItsOwnCopy() throws {
        try updateHomebrew()
        XCTAssertEqual(linkedKeg(), keg("0.4.0"))
        XCTAssertEqual(launched, [.binary(URL(fileURLWithPath: link + "/bin/hotshot"))])
        XCTAssertEqual(stages, [.preparing, .building, .checking, .restarting])
        XCTAssertEqual(commands[2].arguments, ["upgrade", "--formula", "hivecommons/hive/hotshot"])
        XCTAssertEqual(
            commands[2].environment["HOMEBREW_NO_INSTALL_CLEANUP"], "1",
            "the running version must stay until the new one has started")
    }

    func testHomebrewFailuresLeaveTheRunningVersion() {
        for (failing, stage, text) in [
            ("update", UpdateStage.preparing, "could not refresh"),
            ("info", .preparing, "could not find"),
            ("upgrade", .building, "could not install v0.4.0"),
        ] {
            assertFails(stage, text) { try updateHomebrew(failing: failing) }
            XCTAssertEqual(linkedKeg(), keg("0.3.1"), failing)
        }
        XCTAssertEqual(launched, [])
    }

    func testHomebrewThatDoesNotHaveTheReleaseYetInstallsNothing() {
        assertFails(.preparing, "does not offer v0.4.0 yet") { try updateHomebrew(offers: "0.3.1") }
        XCTAssertFalse(commands.contains { $0.arguments[0] == "upgrade" })
        XCTAssertNil(Updater.formulaVersion("not json"))
    }

    func testHomebrewMustHaveInstalledTheRelease() {
        assertFails(.checking, "v0.4.0 is not installed") { try updateHomebrew(installs: nil) }
        XCTAssertEqual(launched, [])
    }

    func testHomebrewGoesBackWhenTheNewVersionDoesNotStart() {
        reports = nil
        assertFails(.restarting, "went back") { try updateHomebrew() }
        XCTAssertEqual(linkedKeg(), keg("0.3.1"))
        XCTAssertFalse(files.fileExists(atPath: keg("0.4.0")))
        XCTAssertEqual(commands.last?.arguments, ["link", "--formula", "hivecommons/hive/hotshot"])
    }

    func testHomebrewSaysHowToRecoverWhenGoingBackFails() {
        reports = nil
        assertFails(.restarting, "brew reinstall hivecommons/hive/hotshot") {
            try updateHomebrew(linkWorks: false)
        }
    }

    /// The user already ran `brew upgrade` while the old copy kept running:
    /// there is nothing to go back to, so nothing is removed.
    func testAnAlreadyUpgradedHomebrewCopyIsNotRemoved() {
        reports = nil
        assertFails(.restarting, "did not start") { try updateHomebrew(running: "0.4.0") }
        XCTAssertEqual(linkedKeg(), keg("0.4.0"))
        XCTAssertTrue(files.fileExists(atPath: keg("0.4.0")))
    }

    // MARK: - Shared

    func testManualInstallsAreRefused() {
        assertFails(.preparing, "cannot update itself") {
            try update(.manual(.copiedBinary)) { _ in CommandResult(status: 0) }
        }
        XCTAssertEqual(commands, [])
    }

    func testAnUnusableWorkFolderStopsTheUpdate() throws {
        try Data().write(to: root.appendingPathComponent("file"))
        let updater = Updater(
            workDirectory: root.appendingPathComponent("file/work"),
            run: { _ in CommandResult(status: 0) }, launch: { _, _ in throw CocoaError(.featureUnsupported) },
            progress: { _ in })
        assertFails(.preparing, "could not create a folder") {
            try updater.update(to: release, method: .homebrew(prefix: prefix))
        }
    }

    func testAnOrdinaryLaunchReportsNothing() {
        confirmLaunch(version: "0.4.0", environment: [:])
        XCTAssertFalse(files.fileExists(atPath: work.path))
    }

    func testLaunchBinaryPassesTheReceiptAndCanBeStopped() throws {
        let script = root.appendingPathComponent("hotshot")
        try Data("#!/bin/sh\nprintf 0.4.0 > \"$\(UPDATE_RECEIPT_ENV_VAR)\"\nexec sleep 30\n".utf8).write(to: script)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let receipt = root.appendingPathComponent("receipt")
        let copy = try launchBinary(script, environment: [UPDATE_RECEIPT_ENV_VAR: receipt.path])
        let reported = expectation(
            for: NSPredicate { _, _ in (try? String(contentsOf: receipt, encoding: .utf8)) == "0.4.0" },
            evaluatedWith: nil)
        wait(for: [reported], timeout: 10)
        XCTAssertTrue(copy.isRunning())
        copy.stop()
        let ended = expectation(for: NSPredicate { _, _ in !copy.isRunning() }, evaluatedWith: nil)
        wait(for: [ended], timeout: 10)
    }
}
