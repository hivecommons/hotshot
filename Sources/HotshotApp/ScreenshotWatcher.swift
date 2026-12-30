import AppKit
import HotshotCore

/// Owns the screenshot-folder file-system watch, its debounce timer, and the
/// set of already-seen files, extracted from the app delegate.
public final class ScreenshotWatcher {
    public typealias Diagnostic = (
        _ event: String, _ severity: DiagnosticSeverity, _ path: String?, _ count: Int?
    ) -> Void

    private let screenshotDirectory: () -> String
    private let verboseDiagnostics: () -> Bool
    private let diagnostic: Diagnostic
    private let visibilityDate: (String) -> Date?
    private let listFiles: (String) throws -> Set<String>
    /// Debounce interval for the timer armed in `handleDirectoryChange`.
    /// Injectable so the live-watch tests can run the real timer pipeline
    /// without waiting the production 1.5s; the app constructs the watcher
    /// without an override, so the default is the app's behavior. Internal
    /// (not private) so the tests can pin that default.
    let debounceSeconds: TimeInterval
    private var source: DispatchSourceFileSystemObject?
    private var debounceTimer: DispatchSourceTimer?
    private var lastSeen: Set<String> = []
    /// The folder the live fd and `lastSeen` baseline are bound to; nil when
    /// not watching. `screenshotDirectory` can change underneath a running
    /// watch (e.g. the macOS location default), so the diff must not re-read it.
    private var watchedDirectory: String?
    /// Descriptor owned by `source`; compare its identity with the path on reconcile.
    private var watchedFD: Int32?
    /// Whether the caller wants a watch (set by the public `start()`, cleared
    /// by the public `stop()`), tracked apart from the live fd so a `start()`
    /// that failed to open the folder is retried by `reconcileDirectory()`.
    private var wantsWatch = false
    /// The folder whose open failure was last reported. The reconcile timer
    /// retries every WATCH_DIRECTORY_RECONCILE_SECONDS, so without this an
    /// unopenable folder logs the same ERROR every tick for as long as the
    /// app runs. Cleared when a watch starts or the caller stops watching.
    private var reportedOpenFailure: String?
    /// The folder whose listing failure was last reported, so a folder that
    /// stays unlistable is not reported again on every debounced check.
    /// Cleared when a listing succeeds or the caller stops watching.
    private var reportedListFailure: String?

    /// Called with the full path of a new, injectable screenshot.
    public var onNewScreenshot: ((_ path: String) -> Void)?

    public init(
        screenshotDirectory: @escaping () -> String,
        verboseDiagnostics: @escaping () -> Bool,
        diagnostic: @escaping Diagnostic,
        visibilityDate: @escaping (String) -> Date? = fileVisibilityDate(atPath:),
        listFiles: @escaping (String) throws -> Set<String> = listScreenshotFiles(in:),
        debounceSeconds: TimeInterval = WATCH_DEBOUNCE_SECONDS
    ) {
        self.screenshotDirectory = screenshotDirectory
        self.verboseDiagnostics = verboseDiagnostics
        self.diagnostic = diagnostic
        self.visibilityDate = visibilityDate
        self.listFiles = listFiles
        self.debounceSeconds = debounceSeconds
    }

    deinit { teardown() }

    private var directory: String {
        (screenshotDirectory() as NSString).expandingTildeInPath
    }

    public func start() {
        wantsWatch = true
        teardown()

        let dir = directory
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let baseline = Result { try listFiles(dir) }
        lastSeen = (try? baseline.get()) ?? []

        let fd = open(dir, O_EVTONLY)
        guard fd >= 0 else {
            reportOpenFailure(dir)
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .link, .attrib],
            queue: DispatchQueue.main
        )

        source.setEventHandler { [weak self] in
            self?.handleDirectoryChange()
        }

        source.setCancelHandler {
            close(fd)
        }

        source.resume()
        self.source = source
        watchedFD = fd
        watchedDirectory = dir
        reportedOpenFailure = nil
        diagnostic("watcher.started", .info, dir, nil)
        noteListing(baseline, of: dir)
    }

    /// Re-binds when the configured path or the directory at that path changes.
    /// A failed probe leaves the existing watch in place; a failed start is
    /// retried on the next reconcile while watching is wanted.
    public func reconcileDirectory() {
        guard wantsWatch else { return }
        guard source != nil else {
            start()
            return
        }
        let dir = directory
        if dir == watchedDirectory, let fd = watchedFD {
            var watched = stat()
            var current = stat()
            if fstat(fd, &watched) == 0, stat(dir, &current) == 0,
                watched.st_dev == current.st_dev, watched.st_ino == current.st_ino {
                return
            }
        }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let probe = open(dir, O_EVTONLY)
        guard probe >= 0 else {
            reportOpenFailure(dir)
            return
        }
        close(probe)
        diagnostic(DiagnosticEvent.watcherDirectoryChanged.rawValue, .info, dir, nil)
        start()
    }

    public func stop() {
        wantsWatch = false
        reportedOpenFailure = nil
        reportedListFailure = nil
        teardown()
    }

    /// Logs `watcher.open_failed` once per folder until a watch starts, so a
    /// folder that stays unopenable is reported once instead of on every
    /// reconcile tick. A different folder failing is reported again.
    private func reportOpenFailure(_ dir: String) {
        guard dir != reportedOpenFailure else { return }
        reportedOpenFailure = dir
        diagnostic(DiagnosticEvent.watcherOpenFailed.rawValue, .error, dir, nil)
    }

    /// Logs `watcher.list_failed` once per folder until a listing succeeds.
    /// The folder can open for watching and still refuse to be listed, which
    /// otherwise looks exactly like a folder that never gets a screenshot.
    private func noteListing(_ listing: Result<Set<String>, Error>, of dir: String) {
        guard case .failure = listing else {
            reportedListFailure = nil
            return
        }
        guard dir != reportedListFailure else { return }
        reportedListFailure = dir
        diagnostic(DiagnosticEvent.watcherListFailed.rawValue, .error, dir, nil)
    }

    /// Drops the live watch and its debounce timer without clearing the
    /// caller's intent to watch (`start()` re-binds through it).
    /// Logs `watcher.stopped` only when a live watch was dropped, so retrying
    /// a start that never opened the folder does not log a stop every tick.
    private func teardown() {
        let wasWatching = source != nil
        debounceTimer?.cancel()
        debounceTimer = nil
        source?.cancel()
        source = nil
        watchedDirectory = nil
        watchedFD = nil
        if wasWatching {
            NSLog(diagnosticLine(event: DiagnosticEvent.watcherStopped.rawValue))
        }
    }

    func handleDirectoryChange() {
        // Verbose-only: this fires on every filesystem event, so normal
        // diagnostics stay bounded to the debounced outcome logged below.
        if verboseDiagnostics() {
            diagnostic("watcher.directory_change", .info, nil, nil)
        }
        debounceTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(deadline: .now() + debounceSeconds)
        timer.setEventHandler { [weak self] in
            self?.checkForNewScreenshots()
        }
        timer.resume()
        debounceTimer = timer
    }

    func checkForNewScreenshots() {
        let dir = watchedDirectory ?? directory
        let listing = Result { try listFiles(dir) }
        noteListing(listing, of: dir)
        let current = (try? listing.get()) ?? []
        let newFiles = newScreenshotFiles(previous: lastSeen, current: current)
        lastSeen = current

        // Bounded, per-debounced-cycle: only log when there is something to
        // report, and only a count in normal diagnostics — filenames may be
        // revealing and are never included unless HOTSHOT_VERBOSE_LOGGING=1.
        guard !newFiles.isEmpty else { return }
        diagnostic("watcher.new_files", .info, nil, newFiles.count)
        if verboseDiagnostics() {
            diagnostic("watcher.new_files", .info, newFiles.sorted().joined(separator: ", "), nil)
        }

        let candidates = screenshotCandidates(
            for: newFiles, directory: dir, isQuarantined: isQuarantinedFile(atPath:)
        ) { visibilityDate($0) }

        // Downloaded/received files (browser, Mail, Messages, AirDrop) carry
        // the quarantine xattr; screen captures never do. They are refused
        // in `newestInjectableScreenshot`; surface the refusal, count only.
        let quarantined = candidates.filter(\.quarantined)
        if !quarantined.isEmpty {
            diagnostic("watcher.quarantined_skipped", .warn, nil, quarantined.count)
            if verboseDiagnostics() {
                diagnostic(
                    "watcher.quarantined_skipped", .warn,
                    quarantined.map(\.fileName).sorted().joined(separator: ", "), nil)
            }
        }

        guard let path = newestInjectableScreenshot(from: candidates, directory: dir) else {
            // Every remaining candidate was too old; say so rather than drop it silently.
            let stale = staleScreenshotCandidates(from: candidates)
            if !stale.isEmpty {
                diagnostic("watcher.stale_skipped", .warn, nil, stale.count)
                if verboseDiagnostics() {
                    diagnostic(
                        "watcher.stale_skipped", .warn, stale.sorted().joined(separator: ", "), nil)
                }
            }
            return
        }

        diagnostic("watcher.new_screenshot", .info, path, nil)
        onNewScreenshot?(path)
    }
}
