import Foundation
import HotshotCore

/// The update's outermost wiring: the log every update's commands go to and
/// the work folder it stages files in, both under the user's Library, and
/// the `Updater` that runs the update. It lived in the app delegate
/// (`Sources/hotshot/main.swift`), which the test bundle cannot link, so
/// none of it was covered or measured by the coverage gate; it lives here
/// for the same reason the watchers (#106) and the injection coordinator
/// (#120) do. The delegate only supplies the library and the launches.
public enum UpdateInstaller {
    /// Where an update's commands are logged, under `library`.
    public static func logURL(library: URL) -> URL {
        library.appendingPathComponent("Logs/Hotshot/update.log")
    }

    /// Where an update stages its files, under `library`.
    public static func workDirectory(library: URL) -> URL {
        library.appendingPathComponent("Application Support/Hotshot/update")
    }

    /// Update the running copy to `release` the way `method` says. Blocks
    /// for minutes; call it off the main thread. Throws `UpdateFailure` —
    /// including when the log cannot be written, so the user is told what
    /// is actually wrong instead of the generic "could not start" message.
    public static func install(
        _ release: ReleaseVersion,
        method: InstallMethod,
        library: URL,
        launch: @escaping (LaunchTarget, [String: String]) throws -> LaunchedCopy,
        progress: @escaping (UpdateStage) -> Void
    ) throws {
        let runner: CommandRunner
        do {
            runner = try CommandRunner(logURL: logURL(library: library))
        } catch {
            // A broken permission on ~/Library/Logs or a full disk: only the
            // logging is impossible, and the user must be told that, not
            // that the update could not start.
            throw UpdateFailure(
                stage: .preparing,
                message: "Hotshot could not create its update log at \(logURL(library: library).path). "
                    + "Check the folder's permissions or free up disk space, then choose the update again.")
        }
        try Updater(
            workDirectory: workDirectory(library: library),
            run: runner.run,
            launch: launch,
            progress: progress
        ).update(to: release, method: method)
    }
}
