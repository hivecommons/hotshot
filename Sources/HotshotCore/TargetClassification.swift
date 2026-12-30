import Foundation

public let TERMINAL_BUNDLE_IDS: Set<String> = [
    "com.googlecode.iterm2",
    "com.apple.Terminal",
    "net.kovidgoyal.kitty",
    "io.alacritty",
    "dev.warp.Warp-Stable",
    "com.mitchellh.ghostty",
]

public enum TargetCLI: Equatable {
    case claude  // expects "[path] " bracketed form
    case plainPath  // GitHub Copilot CLI, aider, ... expect a bare escaped path
    case atPath  // Gemini CLI reads "@path" references, with spaces backslash-escaped
}

/// Which AppleScript injection path a terminal bundle ID uses. iTerm2 gets
/// its own `write text` script (see `iterm2InjectionScript`); every other
/// terminal is typed via System Events (`genericInjectionScript`).
public enum InjectionTarget: Equatable {
    case iTerm2
    case generic
}

/// Decide the injection path for a terminal bundle ID. Pulled out of
/// `HotshotApp.injectPath` so the ctrl-v/iTerm2-vs-generic branching can be
/// unit-tested without executing AppleScript.
public func injectionTarget(forBundleID bid: String) -> InjectionTarget {
    switch bid {
    case "com.googlecode.iterm2":
        return .iTerm2
    default:
        return .generic
    }
}

/// Interpreters whose next token on a `ps -o command=` line is the wrapped
/// CLI's own command (`node …/claude`, `python3 …/aider`, `env opencode`):
/// the only non-first argv position that can name a command. Matched by leaf
/// name, so `/usr/bin/env` counts. Flags between the interpreter and the
/// command (`env -i claude`, `node --flag script.js`) are not skipped — the
/// per-argument data that would tell them apart is exactly what `ps` lacks.
let commandInterpreterNames: Set<String> = ["node", "python", "python3", "env"]

/// Classify the commands running on a tty per `contract/ai-cli-targets.json`.
/// `ps -o command=` carries no argument boundaries, so a token is matched
/// only at a position that can name a command: the first token of a command
/// line, or the token directly after a known interpreter (`node`,
/// `python3`, `env`, …). That rule is
/// stricter than the Linux and Windows classifiers, which read per-argument
/// argv from `/proc/<pid>/cmdline` and a quote-aware `CommandLine` split and
/// match a CLI name in any whole argument — `grep claude README.md` still
/// classifies there, while only a name embedded inside a larger argument
/// (a `claude` directory in a path, an edited `copilot-notes.md`) is
/// invisible to them. Such embedded names no longer classify here either.
///
/// A single CLI kind resolves to itself, but CLIs of two or more different
/// kinds in one tree (a multi-tab terminal whose focused tab is unknown)
/// resolve to the plain path, the one form every CLI accepts — the same rule
/// the Linux and Windows ports apply. Gemini CLI's `@path` form is used only
/// when it is the sole known CLI.
public func classifyCommands(_ commands: [String]) -> TargetCLI? {
    var sawClaude = false
    var sawPlainPathCLI = false
    var sawGemini = false
    for cmd in commands {
        var afterInterpreter = false
        for (index, token) in cmd.split(separator: " ").enumerated() {
            let name = (String(token) as NSString).lastPathComponent.lowercased()
            if index == 0 || afterInterpreter {
                if name == "claude" || name == "claude-code" { sawClaude = true }
                if name == "copilot" || name == "aider" || name == "opencode" {
                    sawPlainPathCLI = true
                }
                if name == "gemini" { sawGemini = true }
            }
            afterInterpreter = commandInterpreterNames.contains(name)
        }
    }
    if [sawClaude, sawPlainPathCLI, sawGemini].filter({ $0 }).count > 1 {
        return .plainPath
    }
    if sawClaude { return .claude }
    if sawPlainPathCLI { return .plainPath }
    return sawGemini ? .atPath : nil
}

/// Resolve which CLI is running in a terminal's focused session from an
/// already-fetched tty path (or nil/empty when it could not be determined),
/// deferring only the `ps` lookup to `commandsForTTY`. Falls back to
/// `.claude` when the tty is unknown or no known CLI is running, matching
/// `HotshotApp`'s historical default. Pulled out of `HotshotApp.detectTargetCLI`
/// so the tty-to-CLI decision can be unit-tested with a fake `commandsForTTY`
/// instead of shelling out to `ps`.
public func resolveTargetCLI(
    ttyPath: String?,
    commandsForTTY: (String) -> [String]
) -> TargetCLI {
    detectTargetCLIOrNil(ttyPath: ttyPath, commandsForTTY: commandsForTTY) ?? .claude
}

/// The pre-default answer behind `resolveTargetCLI`: nil when the tty is
/// unknown or no known CLI is running. Lets the caller log "found nothing"
/// (`cli=unknown`, as Linux and Windows do) instead of a fabricated claude
/// detection.
public func detectTargetCLIOrNil(
    ttyPath: String?,
    commandsForTTY: (String) -> [String]
) -> TargetCLI? {
    guard let ttyPath, !ttyPath.isEmpty else { return nil }
    let tty = (ttyPath as NSString).lastPathComponent
    return classifyCommands(commandsForTTY(tty))
}

/// Log name for a detection result: the CLI, or `unknown` when nothing was found.
public func cliDetectionLogName(_ cli: TargetCLI?) -> String {
    cli.map { String(describing: $0) } ?? "unknown"
}

/// Split `ps -t <tty> -o command=` output into one command per line,
/// dropping empty lines (mirrors `String.split`, which omits empties).
public func parsePSOutput(_ output: String) -> [String] {
    output.split(separator: "\n").map(String.init)
}
