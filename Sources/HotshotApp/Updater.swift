import Foundation
import HotshotCore

/// Set for the new copy when an update starts it: the file to write its
/// version to once it is up, so the old copy knows it can go.
public let UPDATE_RECEIPT_ENV_VAR = "HOTSHOT_UPDATE_RECEIPT"

/// Called at the end of launch: report to the copy that started this one.
/// Does nothing on an ordinary launch.
public func confirmLaunch(
    version: String, environment: [String: String] = ProcessInfo.processInfo.environment
) {
    guard let path = environment[UPDATE_RECEIPT_ENV_VAR] else { return }
    try? Data(version.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
}

/// The steps of an update, in order.
public enum UpdateStage: String, CaseIterable {
    case preparing
    case downloading
    case building
    case checking
    case restarting
}

/// Why an update did not happen, in words for the user.
public struct UpdateFailure: Error, Equatable {
    public let stage: UpdateStage
    public let message: String

    public init(stage: UpdateStage, message: String) {
        self.stage = stage
        self.message = message
    }
}

/// A copy of hotshot an update has started.
public struct LaunchedCopy {
    public let isRunning: () -> Bool
    public let stop: () -> Void

    public init(isRunning: @escaping () -> Bool, stop: @escaping () -> Void) {
        self.isRunning = isRunning
        self.stop = stop
    }
}

/// What to start after an update.
public enum LaunchTarget: Equatable {
    case app(URL)
    case binary(URL)
}

/// Start a bare binary as a child, so macOS keeps applying the permissions of
/// the terminal hotshot was started from.
public func launchBinary(_ url: URL, environment: [String: String]) throws -> LaunchedCopy {
    let copy = Process()
    copy.executableURL = url
    copy.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    try copy.run()
    return LaunchedCopy(isRunning: { copy.isRunning }, stop: { copy.terminate() })
}

/// Installs a release over the running copy and starts it. The running copy
/// stays alive throughout and only the caller ends it, after `update` returns:
/// by then the new copy has started and reported the release that was asked
/// for. If anything goes wrong the previous copy is put back and `update`
/// throws. Blocks for minutes; call it off the main thread.
public final class Updater {
    public static let formula = "hivecommons/hive/hotshot"
    public static let sourceURL = "https://github.com/hivecommons/hotshot.git"
    public static let bundleIdentifier = "io.hivecommons.hotshot"

    static let pollInterval: TimeInterval = 0.25
    /// How long the new copy may take to report that it is up.
    static let launchTimeout: TimeInterval = 30
    /// How long it must then keep running.
    static let settleTime: TimeInterval = 2

    private let workDirectory: URL
    private let run: (Command) throws -> CommandResult
    private let launch: (LaunchTarget, [String: String]) throws -> LaunchedCopy
    private let sleep: (TimeInterval) -> Void
    private let progress: (UpdateStage) -> Void
    private let hasDeveloperTools: () -> Bool
    private let files = FileManager.default

    /// `workDirectory` belongs to the updater: it is emptied before and after
    /// an update.
    public init(
        workDirectory: URL,
        run: @escaping (Command) throws -> CommandResult,
        launch: @escaping (LaunchTarget, [String: String]) throws -> LaunchedCopy,
        sleep: @escaping (TimeInterval) -> Void = Thread.sleep(forTimeInterval:),
        progress: @escaping (UpdateStage) -> Void,
        hasDeveloperTools: @escaping () -> Bool = developerToolsInstalled
    ) {
        self.workDirectory = workDirectory
        self.run = run
        self.launch = launch
        self.sleep = sleep
        self.progress = progress
        self.hasDeveloperTools = hasDeveloperTools
    }

    private var receipt: URL { workDirectory.appendingPathComponent("receipt") }
    private var previous: URL { workDirectory.appendingPathComponent("Hotshot.app") }
    private var rejected: URL { workDirectory.appendingPathComponent("rejected") }

    /// Update the copy installed by `method` to `release`.
    public func update(to release: ReleaseVersion, method: InstallMethod) throws {
        progress(.preparing)
        do {
            try? files.removeItem(at: workDirectory)
            try files.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        } catch {
            throw UpdateFailure(
                stage: .preparing, message: "Hotshot could not create a folder to prepare the update in.")
        }
        defer {
            // Never delete the only good copy if putting it back failed.
            if !files.fileExists(atPath: previous.path) { try? files.removeItem(at: workDirectory) }
        }
        switch method {
        case .homebrew(let prefix):
            try updateHomebrew(prefix: prefix, to: release)
        case .appBundle(let path):
            try updateApp(at: URL(fileURLWithPath: path), to: release)
        case .manual:
            throw UpdateFailure(stage: .preparing, message: "This copy of Hotshot cannot update itself.")
        }
    }

    // MARK: - Homebrew

    private static let brewEnvironment = [
        "HOMEBREW_NO_AUTO_UPDATE": "1",
        // Keeps the running version installed until the new one has started.
        "HOMEBREW_NO_INSTALL_CLEANUP": "1",
        "HOMEBREW_NO_ENV_HINTS": "1",
        "NONINTERACTIVE": "1",
    ]

    private func updateHomebrew(prefix: String, to release: ReleaseVersion) throws {
        // The Homebrew that installed this copy, never another one on PATH.
        func brew(_ arguments: String...) -> Command {
            Command(prefix + "/bin/brew", arguments, environment: Self.brewEnvironment)
        }
        let link = URL(fileURLWithPath: prefix + "/opt/hotshot")
        func installed() -> URL { link.resolvingSymlinksInPath() }
        func installedVersion() -> String? { HomebrewKeg(path: installed().path)?.version }

        try require(
            brew("update", "--quiet"), .preparing, "Homebrew could not refresh its list of packages.")
        let info = try require(
            brew("info", "--json=v2", "--formula", Self.formula), .preparing,
            "Homebrew could not find the hotshot package.")
        guard Self.formulaVersion(info.output) == release.description else {
            throw UpdateFailure(
                stage: .preparing,
                message: "Homebrew does not offer \(release.tag) yet. Try again later.")
        }

        let before = installed()
        progress(.building)
        try require(
            brew("upgrade", "--formula", Self.formula), .building,
            "Homebrew could not install \(release.tag).")
        progress(.checking)
        guard installedVersion() == release.description else {
            throw UpdateFailure(
                stage: .checking, message: "Homebrew finished, but \(release.tag) is not installed.")
        }

        let after = installed()
        do {
            try start(.binary(link.appendingPathComponent("bin/hotshot")), expecting: release)
        } catch {
            guard after != before else { throw error }
            // Set aside rather than `brew uninstall`: that also makes Homebrew
            // forget it may load this formula, and the link step then fails.
            try? files.moveItem(at: after, to: rejected)
            _ = try? run(brew("link", "--formula", Self.formula))
            guard installed() == before else {
                throw UpdateFailure(
                    stage: .restarting,
                    message: "\(release.tag) did not start, and Homebrew could not go back to the previous "
                        + "version. In Terminal, run: brew reinstall \(Self.formula)")
            }
            throw error
        }
        if ProcessInfo.processInfo.environment["HOMEBREW_NO_INSTALL_CLEANUP"] == nil {
            _ = try? run(brew("cleanup", Self.formula))
        }
    }

    /// The version `brew info --json=v2` says it would install.
    static func formulaVersion(_ json: String) -> String? {
        struct Info: Decodable {
            struct Formula: Decodable {
                struct Versions: Decodable { let stable: String }
                let versions: Versions
            }
            let formulae: [Formula]
        }
        return try? JSONDecoder().decode(Info.self, from: Data(json.utf8)).formulae.first?.versions.stable
    }

    // MARK: - App bundle

    private static let systemPath = "/usr/bin:/bin:/usr/sbin:/sbin"
    /// Git fetches over HTTPS from the address given and nowhere else: the
    /// user's own settings could send it to a different server.
    private static let gitEnvironment = [
        "PATH": systemPath,
        "GIT_ALLOW_PROTOCOL": "https",
        "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_TERMINAL_PROMPT": "0",
    ]

    /// Where a release publishes its ready-made app (issue #544):
    /// `hotshot-X.Y.Z-macos.zip`, built by the release workflow. Releases
    /// cut before the app download carry none, which is why a download
    /// that does not work falls back to building from source.
    public static func appZipURL(for release: ReleaseVersion) -> URL {
        URL(string: "https://github.com/hivecommons/hotshot/releases/download/\(release.tag)/hotshot-\(release)-macos.zip")!
    }

    private func updateApp(at app: URL, to release: ReleaseVersion) throws {
        // The ready-made app first (issue #544): a checksum-verified
        // download instead of minutes of compiling. Any problem with it —
        // the release carries no zip, the checksum does not match, the app
        // is not the release asked for — falls through to building the
        // tagged source, which is only slower (and needs the developer
        // tools, checked below before anything is run).
        if let downloaded = downloadApp(release) {
            progress(.checking)
            try installApp(downloaded, at: app, to: release)
            return
        }
        // Building the source is the only step that needs Apple's command
        // line developer tools, and running `git` on a Mac without them
        // makes macOS pop its install dialog, so the user is told what to
        // do before anything is run.
        guard hasDeveloperTools() else {
            throw UpdateFailure(
                stage: .downloading,
                message: "\(release.tag) has no ready-made app Hotshot can use, so it has to be built "
                    + "on this Mac, and that needs Apple's command line developer tools. To install "
                    + "them, open Terminal and run:\n\nxcode-select --install\n\n"
                    + "Then choose the update again.")
        }
        try updateAppFromSource(at: app, to: release)
    }

    /// Download the release's ready-made `Hotshot.app` and check it the
    /// way the README tells a user to check the download by hand: the
    /// SHA-256 checksum published beside the zip, and the code signature
    /// once releases carry one (issue #544). Returns the extracted app, or
    /// nil when the release has no usable download; nothing is replaced
    /// either way.
    private func downloadApp(_ release: ReleaseVersion) -> URL? {
        let zip = workDirectory.appendingPathComponent("hotshot-\(release)-macos.zip")
        let checksum = zip.appendingPathExtension("sha256")
        let extracted = workDirectory.appendingPathComponent("download")
        let app = extracted.appendingPathComponent("Hotshot.app")
        progress(.downloading)
        // -f: a release without the asset fails with the 404 instead of
        // writing an error page to the file.
        guard let fetched = try? run(
            Command(
                "/usr/bin/curl",
                ["-fsSL", "--retry", "3", "-o", zip.path, Self.appZipURL(for: release).absoluteString])
        ), fetched.status == 0,
            let pinned = try? run(
                Command(
                    "/usr/bin/curl",
                    [
                        "-fsSL", "--retry", "3", "-o", checksum.path,
                        Self.appZipURL(for: release).absoluteString + ".sha256",
                    ])
            ), pinned.status == 0
        else { return nil }
        // The checksum file is what the release pins the zip with — the
        // same `shasum` output scripts/release-macos.sh publishes
        // ("<digest>  hotshot-X.Y.Z-macos.zip"). The downloaded zip is
        // digested before the pin is read, the way the README tells a
        // user to check the download by hand, so a release that published
        // no checksum still has its download digested before the source
        // fallback takes over.
        guard let computed = try? run(Command("/usr/bin/shasum", ["-a", "256", zip.path])),
            computed.status == 0,
            let published = try? String(contentsOf: checksum, encoding: .utf8),
            let expected = published.split(whereSeparator: \.isWhitespace).first,
            computed.output.split(separator: " ").first == expected
        else { return nil }
        // ditto, not unzip: it keeps permissions and the bundle structure.
        guard let unzipped = try? run(Command("/usr/bin/ditto", ["-x", "-k", zip.path, extracted.path])),
            unzipped.status == 0
        else { return nil }
        // A signature, once a release carries one, must verify. An
        // unsigned app (every release until the project has a signing
        // identity) is accepted: its checksum pinned the bytes.
        if let signed = try? run(Command("/usr/bin/codesign", ["-dv", app.path])), signed.status == 0 {
            guard let verified = try? run(Command("/usr/bin/codesign", ["--verify", "--strict", app.path])),
                verified.status == 0
            else { return nil }
        }
        guard Self.isHotshot(app, release: release) else { return nil }
        return app
    }

    private func updateAppFromSource(at app: URL, to release: ReleaseVersion) throws {
        let source = workDirectory.appendingPathComponent("source")
        progress(.downloading)
        try require(
            Command(
                "/usr/bin/git",
                ["clone", "--quiet", "--depth", "1", "--branch", release.tag, Self.sourceURL, source.path],
                environment: Self.gitEnvironment),
            .downloading, "Hotshot could not download \(release.tag). Check your internet connection.")
        let tag = try require(
            Command(
                "/usr/bin/git", ["-C", source.path, "describe", "--tags", "--exact-match"],
                environment: Self.gitEnvironment),
            .downloading, "The download is not \(release.tag).")
        guard tag.output.trimmingCharacters(in: .whitespacesAndNewlines) == release.tag else {
            throw UpdateFailure(stage: .downloading, message: "The download is not \(release.tag).")
        }

        progress(.building)
        try require(
            Command(
                "/bin/bash", [source.appendingPathComponent("scripts/bundle.sh").path],
                environment: ["PATH": Self.systemPath]),
            .building, "Hotshot \(release.tag) could not be built on this Mac.")

        progress(.checking)
        let built = source.appendingPathComponent("Hotshot.app")
        guard Self.isHotshot(built, release: release) else {
            throw UpdateFailure(stage: .checking, message: "The new app is not Hotshot \(release.tag).")
        }
        try installApp(built, at: app, to: release)
    }

    /// Replace `app` with the freshly built or downloaded `built` and start
    /// it, keeping the previous copy until the new one has started and
    /// putting it back otherwise. Shared by both app-update paths.
    private func installApp(_ built: URL, at app: URL, to release: ReleaseVersion) throws {
        let notReplaced = UpdateFailure(
            stage: .restarting, message: "Hotshot could not replace \(app.path).")
        do {
            try files.moveItem(at: app, to: previous)
        } catch {
            throw notReplaced
        }
        do {
            try files.moveItem(at: built, to: app)
        } catch {
            try putBack(app)
            throw notReplaced
        }
        do {
            try start(.app(app), expecting: release)
        } catch {
            try putBack(app)
            throw error
        }
        try? files.removeItem(at: previous)
    }

    static func isHotshot(_ app: URL, release: ReleaseVersion) -> Bool {
        let contents = app.appendingPathComponent("Contents")
        guard let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) else {
            return false
        }
        return info["CFBundleIdentifier"] as? String == bundleIdentifier
            && info["CFBundleVersion"] as? String == release.description
            && FileManager.default.isExecutableFile(
                atPath: contents.appendingPathComponent("MacOS/hotshot").path)
    }

    private func putBack(_ app: URL) throws {
        do {
            if files.fileExists(atPath: app.path) { try files.moveItem(at: app, to: rejected) }
            try files.moveItem(at: previous, to: app)
        } catch {
            throw UpdateFailure(
                stage: .restarting,
                message: "The update did not work, and the previous version could not be put back. "
                    + "It is saved at \(previous.path). Move it to \(app.deletingLastPathComponent().path).")
        }
    }

    // MARK: - Shared steps

    @discardableResult
    private func require(
        _ command: Command, _ stage: UpdateStage, _ message: String
    ) throws -> CommandResult {
        guard let result = try? run(command), result.status == 0 else {
            throw UpdateFailure(stage: stage, message: message)
        }
        return result
    }

    /// Start the new copy and wait until it says it is `release` and has kept
    /// running for a moment; stop it and throw otherwise.
    private func start(_ target: LaunchTarget, expecting release: ReleaseVersion) throws {
        progress(.restarting)
        let failure = UpdateFailure(
            stage: .restarting,
            message: "\(release.tag) was installed but did not start, so Hotshot went back to the version you had.")
        guard let copy = try? launch(target, [UPDATE_RECEIPT_ENV_VAR: receipt.path]) else { throw failure }
        var waited: TimeInterval = 0
        while waited < Self.launchTimeout, copy.isRunning() {
            if let version = try? String(contentsOf: receipt, encoding: .utf8) {
                guard version == release.description else { break }
                sleep(Self.settleTime)
                guard copy.isRunning() else { break }
                return
            }
            sleep(Self.pollInterval)
            waited += Self.pollInterval
        }
        copy.stop()
        throw failure
    }
}
