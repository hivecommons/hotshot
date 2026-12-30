import Foundation

/// Set to enable verbose local diagnostics that may include screenshot
/// directory paths, filenames, generated AppleScript, or clipboard text.
/// Diagnostics stay local-only either way; this only widens what appears
/// in NSLog/stderr for debugging (see issue #77).
public let VERBOSE_LOGGING_ENV_VAR = "HOTSHOT_VERBOSE_LOGGING"

/// Stable severities for local diagnostic lines, independent of the
/// human-readable event text so failures stay filterable/identifiable.
public enum DiagnosticSeverity: String {
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"
}

/// True when verbose local diagnostics were explicitly requested via
/// `HOTSHOT_VERBOSE_LOGGING=1`. Verbose mode is local-only (no exporter or
/// network flow is introduced) and should be documented as potentially
/// containing local paths, filenames, generated scripts, or clipboard text.
public func verboseDiagnosticsEnabled(
    environment: [String: String] = ProcessInfo.processInfo.environment
) -> Bool {
    environment[VERBOSE_LOGGING_ENV_VAR] == "1"
}

/// Redact a value that may reveal screenshot directory paths, filenames,
/// generated AppleScript, or clipboard text so it never appears in normal
/// diagnostics. Returns the raw value unchanged only when `verbose` is true.
public func redacted(_ value: @autoclosure () -> String, verbose: Bool) -> String {
    verbose ? value() : "<redacted>"
}

/// Reduce an `NSAppleScript` failure to the bounded `applescript.error`
/// detail: the error number plus a stable classification. The raw error
/// dictionary can quote fragments of the generated script and name the
/// target application (issue #493), so it reaches the log only in verbose
/// mode, like every other value the issue #77 redaction guards.
public func appleScriptErrorDetail(
    number: Int?,
    verbose: Bool,
    fullDetail: @autoclosure () -> String
) -> String {
    if verbose { return fullDetail() }
    guard let number else { return "code=unknown" }
    return "code=\(number) \(appleScriptErrorClassification(number))"
}

/// Stable classifications for the AppleScript error numbers behind most
/// injection failures, so `applescript.error` stays filterable without its
/// raw message. Names follow `MacErrors.h`.
func appleScriptErrorClassification(_ number: Int) -> String {
    switch number {
    case -1743:  // errAEEventNotPermitted: Automation permission missing or revoked
        return "automation permission denied"
    case -600:  // procNotFound: the target application is not running
        return "application not running"
    case -609:  // connectionInvalid: the target application went away mid-event
        return "connection invalid"
    case -1708:  // errAEEventNotHandled: the target did not handle the event
        return "event not handled"
    default:
        return "other"
    }
}

/// Format a stable, bounded diagnostic line of the form
/// "Hotshot [SEVERITY] event.name: detail" so common capture, clipboard,
/// watcher, and injection failures stay identifiable by event name and
/// severity even though `detail` is redacted by default. Pass an already
/// redacted (or non-sensitive) `detail`.
public func diagnosticLine(
    event: String,
    severity: DiagnosticSeverity = .info,
    detail: String? = nil
) -> String {
    guard let detail, !detail.isEmpty else {
        return "Hotshot [\(severity.rawValue)] \(event)"
    }
    return "Hotshot [\(severity.rawValue)] \(event): \(detail)"
}

/// The closed set of stable diagnostic event names. Every `diagnosticLine`
/// call site uses one of these (directly via `rawValue`, or as the matching
/// string literal passed to a `diagnostic` seam), so log filters can rely on
/// a bounded, lowercase dotted vocabulary. Add a case here before emitting a
/// new event; `DiagnosticEventTests` enforces this.
public enum DiagnosticEvent: String, CaseIterable {
    case appLaunched = "app.launched"

    /// The daily check found a release newer than the running build.
    case updateAvailable = "update.available"
    case updateCheckFailed = "update.check_failed"
    /// The user confirmed an update from the menu.
    case updateStarted = "update.started"
    /// The new version is running; this copy quits next.
    case updateInstalled = "update.installed"
    /// The update stopped; the previous version keeps running.
    case updateFailed = "update.failed"

    case targetSeeded = "target.seeded"
    case targetFoundRunning = "target.found_running"
    case targetChanged = "target.changed"
    case targetTerminated = "target.terminated"

    case clipboardWatchStarted = "clipboard.watch_started"
    case clipboardWatchStopped = "clipboard.watch_stopped"
    case clipboardImageDetected = "clipboard.image_detected"
    case clipboardManualInject = "clipboard.manual_inject"
    case clipboardUntrustedRefused = "clipboard.untrusted_refused"
    case clipboardNoTerminal = "clipboard.no_terminal"
    case clipboardSaveFailed = "clipboard.save_failed"

    case pasteboardLoaded = "pasteboard.loaded"
    case pasteboardReadFailed = "pasteboard.read_failed"
    case pasteboardWriteFailed = "pasteboard.write_failed"
    case pasteboardPNGConversionFailed = "pasteboard.png_conversion_failed"

    case screenshotInjectLast = "screenshot.inject_last"
    /// "Inject last screenshot" could not list the screenshot folder.
    case screenshotListFailed = "screenshot.list_failed"
    case screenshotNoTerminal = "screenshot.no_terminal"

    case watcherStarted = "watcher.started"
    case watcherStopped = "watcher.stopped"
    case watcherOpenFailed = "watcher.open_failed"
    /// Verbose-only: the kqueue fired for any file activity in the watched folder.
    /// Not the re-bind event; see `watcherDirectoryChanged`.
    case watcherDirectoryChange = "watcher.directory_change"
    /// The macOS screenshot location changed while watching; the watch was re-bound.
    /// Not plain file activity; see `watcherDirectoryChange`.
    case watcherDirectoryChanged = "watcher.directory_changed"
    /// The watched folder could not be listed, so new screenshots go unnoticed.
    case watcherListFailed = "watcher.list_failed"
    case watcherNewFiles = "watcher.new_files"
    case watcherNewScreenshot = "watcher.new_screenshot"
    case watcherQuarantinedSkipped = "watcher.quarantined_skipped"
    case watcherStaleSkipped = "watcher.stale_skipped"

    case terminalTTYUnknown = "terminal.tty_unknown"
    /// The AppleScript that reads the target terminal's tty failed (detail is the
    /// redacted error classification); `terminal.tty_unknown` follows.
    case terminalTTYFetchFailed = "terminal.tty_fetch_failed"
    case terminalCLIDetected = "terminal.cli_detected"
    /// `ps` could not be launched to list the target tty's processes, so CLI
    /// detection fell back to the bracketed default. Same name as the Linux event.
    case cliDetectionUnavailable = "cli.detection_unavailable"

    case injectionCtrlV = "injection.ctrl_v"
    case injectionITerm2 = "injection.iterm2"
    case injectionITerm2Script = "injection.iterm2.script"
    case injectionControlCharsRefused = "injection.control_chars_refused"
    case injectionShellMetacharsRefused = "injection.shell_metachars_refused"
    case injectionFocusLost = "injection.focus_lost"

    case appleScriptResult = "applescript.result"
    case appleScriptError = "applescript.error"
    case appleScriptUnavailable = "applescript.unavailable"
}
