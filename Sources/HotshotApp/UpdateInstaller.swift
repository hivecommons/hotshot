import Foundation
import HotshotCore

/// The wiring `UpdateController.Effects.install` runs: where an update
/// logs, where it works, and how each kind of new copy is started. Lives in
/// HotshotApp — not the app delegate — so the test bundle covers it; the
/// executable target cannot be linked into the bundle, so wiring left in
/// `main.swift` is invisible to the coverage floor (issue #556). The
/// delegate supplies only the AppKit-dependent app launch.
public enum UpdateInstaller {

    /// How an update starts what it installed: an app bundle through
    /// `launchApp`, the way Finder does, so the new copy gets its own
    /// permissions; a bare binary as a child of this process, so macOS
    /// keeps applying the permissions of the terminal hotshot was started
    /// from.
    public static func launcher(
        launchApp: @escaping (URL, [String: String]) throws -> LaunchedCopy
    ) -> (LaunchTarget, [String: String]) throws -> LaunchedCopy {
        { target, environment in
            switch target {
            case .app(let url): return try launchApp(url, environment)
            case .binary(let url): return try launchBinary(url, environment: environment)
            }
        }
    }

    /// Install `release` over the copy installed by `method`, logging to
    /// `<library>/Logs/Hotshot/update.log` and working in
    /// `<library>/Application Support/Hotshot/update`. Blocks for minutes;
    /// call it off the main thread. An update log that cannot be written
    /// fails before anything is run, as an `UpdateFailure` that names the
    /// log — not as a bare error the controller can only describe as
    /// "Hotshot could not start the update" (issue #556).
    public static func install(
        _ release: ReleaseVersion,
        method: InstallMethod,
        library: URL,
        launchApp: @escaping (URL, [String: String]) throws -> LaunchedCopy,
        progress: @escaping (UpdateStage) -> Void
    ) throws {
        let logURL = library.appendingPathComponent("Logs/Hotshot/update.log")
        let runner: CommandRunner
        do {
            runner = try CommandRunner(logURL: logURL)
        } catch {
            throw UpdateFailure(
                stage: .preparing,
                message: "Hotshot could not write its update log at \(logURL.path). Check the "
                    + "folder's permissions, or make room on the disk, and choose the update again.")
        }
        try Updater(
            workDirectory: library.appendingPathComponent("Application Support/Hotshot/update"),
            run: runner.run,
            launch: launcher(launchApp: launchApp),
            progress: progress
        ).update(to: release, method: method)
    }
}
