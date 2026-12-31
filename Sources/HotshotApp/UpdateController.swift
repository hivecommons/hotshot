import Foundation
import HotshotCore

/// How often the running app asks whether the daily check is due.
public let UPDATE_CHECK_POLL_SECONDS: TimeInterval = 60 * 60

/// What the menu says about updates.
public enum UpdateStatus: Equatable {
    case none
    case available(ReleaseVersion)
    case updating(ReleaseVersion, UpdateStage)
}

extension UpdateStage {
    /// What the menu shows while this step runs.
    var menuText: String {
        switch self {
        case .preparing: return "getting ready"
        case .downloading: return "downloading"
        case .building: return "building, this can take a few minutes"
        case .checking: return "checking the new version"
        case .restarting: return "restarting"
        }
    }
}

/// A message box: a title, a text, and buttons with the main one first.
public struct UpdatePrompt: Equatable {
    public let title: String
    public let text: String
    public let buttons: [String]
}

/// True when Apple's command line developer tools (or Xcode) are set up.
/// `xcode-select -p` only reports; unlike running `git` or `swift` it never
/// makes macOS offer to install them.
public func developerToolsInstalled() -> Bool {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
    task.arguments = ["-p"]
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    guard (try? task.run()) != nil else { return false }
    task.waitUntilExit()
    return task.terminationStatus == 0
}

/// Everything behind the menu's version line, update item and "Check for
/// updates" option. Use from the main thread.
public final class UpdateController {
    /// What the controller needs from the app and the system.
    public struct Effects {
        let hasDeveloperTools: () -> Bool
        /// Show a message box; true when the first button was picked.
        let ask: (UpdatePrompt) -> Bool
        let openPage: (URL) -> Void
        /// Do the update. Runs on a background queue and blocks.
        let install: (ReleaseVersion, InstallMethod, @escaping (UpdateStage) -> Void) throws -> Void
        let pauseWatchers: () -> Void
        let resumeWatchers: () -> Void
        let quit: () -> Void

        public init(
            hasDeveloperTools: @escaping () -> Bool,
            ask: @escaping (UpdatePrompt) -> Bool,
            openPage: @escaping (URL) -> Void,
            install: @escaping (ReleaseVersion, InstallMethod, @escaping (UpdateStage) -> Void) throws -> Void,
            pauseWatchers: @escaping () -> Void,
            resumeWatchers: @escaping () -> Void,
            quit: @escaping () -> Void
        ) {
            self.hasDeveloperTools = hasDeveloperTools
            self.ask = ask
            self.openPage = openPage
            self.install = install
            self.pauseWatchers = pauseWatchers
            self.resumeWatchers = resumeWatchers
            self.quit = quit
        }
    }

    /// The version of the running copy.
    public let build: String

    private let method: InstallMethod
    private let effects: Effects
    private let diagnostic: (DiagnosticEvent, DiagnosticSeverity, String?) -> Void
    private let onChange: () -> Void
    private let checker: UpdateChecker
    /// Set from the user's confirmation until the update ends.
    private var installing: (release: ReleaseVersion, stage: UpdateStage)?

    public init(
        build: String,
        method: InstallMethod,
        defaults: UserDefaults = .standard,
        isEnabled: @escaping () -> Bool,
        fetch: @escaping UpdateChecker.Fetch,
        effects: Effects,
        diagnostic: @escaping (DiagnosticEvent, DiagnosticSeverity, String?) -> Void,
        onChange: @escaping () -> Void
    ) {
        self.build = build
        self.method = method
        self.effects = effects
        self.diagnostic = diagnostic
        self.onChange = onChange
        checker = UpdateChecker(
            build: build, defaults: defaults, isEnabled: isEnabled, fetch: fetch,
            diagnostic: diagnostic, onChange: onChange)
    }

    public var status: UpdateStatus {
        if let installing { return .updating(installing.release, installing.stage) }
        return checker.available.map(UpdateStatus.available) ?? .none
    }

    public func checkIfDue() { checker.checkIfDue() }

    /// The menu's "Update to vX.Y.Z" was clicked: say what will happen, and
    /// start only when the user agrees. A copy that cannot be updated
    /// automatically gets the release page and the steps instead.
    public func installUpdate() {
        guard case .available(let release) = status else { return }
        if let steps = manualSteps() {
            if effects.ask(Self.manualPrompt(release, steps: steps)) {
                effects.openPage(Self.releasePage(release))
            }
            return
        }
        guard effects.ask(confirmationPrompt(release)) else { return }

        diagnostic(.updateStarted, .info, release.tag)
        setStage(.preparing, release)
        let (method, install) = (method, effects.install)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                try install(release, method) { stage in
                    // Waits, so the watchers are off before the new copy starts
                    // and a screenshot is never pasted twice.
                    DispatchQueue.main.sync { self?.setStage(stage, release) }
                }
            }
            DispatchQueue.main.async { self?.finish(release, result) }
        }
    }

    private func setStage(_ stage: UpdateStage, _ release: ReleaseVersion) {
        installing = (release, stage)
        if stage == .restarting { effects.pauseWatchers() }
        onChange()
    }

    private func finish(_ release: ReleaseVersion, _ result: Result<Void, Error>) {
        let stage = installing?.stage ?? .preparing
        switch result {
        case .success:
            diagnostic(.updateInstalled, .info, release.tag)
            effects.quit()
        case .failure(let error):
            diagnostic(.updateFailed, .error, "\(release.tag) stage=\(stage.rawValue)")
            installing = nil
            if stage == .restarting { effects.resumeWatchers() }
            onChange()
            let message = (error as? UpdateFailure)?.message ?? "Hotshot could not start the update."
            if effects.ask(Self.failurePrompt(release, message: message)) {
                effects.openPage(Self.releasePage(release))
            }
        }
    }

    // MARK: - Wording

    static func releasePage(_ release: ReleaseVersion) -> URL {
        URL(string: "https://github.com/hivecommons/hotshot/releases/tag/\(release.tag)")!
    }

    /// What the user has to do, when hotshot cannot do it for them.
    private func manualSteps() -> String? {
        switch method {
        case .homebrew:
            return nil
        case .appBundle:
            return effects.hasDeveloperTools()
                ? nil
                : "Hotshot is built on your Mac, and that needs Apple's command line developer tools. "
                    + "To install them, open Terminal and run:\n\nxcode-select --install\n\n"
                    + "Then choose the update again."
        case .manual(.runningAsRoot):
            return "Hotshot is running as an administrator (root), and it does not update itself that way. "
                + "Quit it, start it again without sudo, and choose the update again."
        case .manual(.appNotReplaceable):
            return "Hotshot can only update itself from an Applications folder you can change. "
                + "Move Hotshot.app to Applications, open it there, and choose the update again."
        case .manual(.copiedBinary):
            return "This copy of Hotshot was put in place by hand, so it has to be replaced by hand. "
                + "Follow \"From source\" in the project's README, then quit Hotshot and start it again."
        }
    }

    private static func manualPrompt(_ release: ReleaseVersion, steps: String) -> UpdatePrompt {
        UpdatePrompt(
            title: "Hotshot \(release.tag) is available", text: steps,
            buttons: ["Open Release Page", "Cancel"])
    }

    private func confirmationPrompt(_ release: ReleaseVersion) -> UpdatePrompt {
        let what: String
        if case .homebrew = method {
            what = "Homebrew will download Hotshot \(release.tag) and build it on this Mac, and then Hotshot "
                + "restarts. This can take a few minutes. You can keep working."
        } else {
            what = "Hotshot will download the ready-made app for \(release.tag) from its GitHub page, check "
                + "its checksum, replace the app and restart. When the release carries no ready-made app, "
                + "Hotshot downloads its source code and builds it on this Mac instead, which can take a "
                + "few minutes. You can keep working.\n\n"
                + "Afterwards macOS may treat Hotshot as a new app. If screenshots stop reaching your "
                + "terminal, open System Settings > Privacy & Security > Accessibility, remove Hotshot "
                + "from the list and add it again."
        }
        return UpdatePrompt(
            title: "Update Hotshot from \(displayVersion(build)) to \(release.tag)?", text: what,
            buttons: ["Update", "Cancel"])
    }

    private static func failurePrompt(_ release: ReleaseVersion, message: String) -> UpdatePrompt {
        UpdatePrompt(
            title: "Hotshot was not updated to \(release.tag)",
            text: message + "\n\nDetails are in Library/Logs/Hotshot/update.log in your home folder.",
            buttons: ["Open Release Page", "Close"])
    }
}
