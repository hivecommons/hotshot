# Changelog

All notable changes to hotshot are documented in this file. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project uses [semantic versioning](https://semver.org/) with `v`-prefixed tags.

## [Unreleased]

### Added

- macOS: the menu now shows the running version, and offers "Update to vX.Y.Z" when a newer release is published. One click and a confirmation update hotshot in place and restart it: through Homebrew for a Homebrew install, or by building the tagged source for `Hotshot.app` in an Applications folder; other installs get the steps and the release page. The previous version is kept until the new one has started and is put back if it does not start. hotshot looks for a release at launch and at most once a day; the new "Check for updates" option (on by default) turns that off (#541).
- Linux: `hotshot-capture --version` prints the installed version (`hotshot dev` for a checkout copy; `linux/install.sh` records the release it installs, the same git-describe release `scripts/build.sh` stamps into the macOS binary), `--check-update` says whether a newer release is published — one short anonymous HTTPS request, made only when run — and `--update` replaces the script in place with the newest release when one is newer: a development copy or one ahead of the latest release is never moved backwards, the download is HTTPS from this project's own releases only, the install prefix is kept, no `sudo` is run, and the old copy stays until the new one has been verified as the release asked for (and is put back if it is not). The capture hotkey never contacts the network or waits for an update; `linux/README.md` documents the commands, `runbooks/release-rollback.md` covers the new Linux update channel (its Linux Verify step uses `--version` instead of the byte comparison the stamped install copy broke) and `runbooks/postmortem-template.md` and the root README's internet answer no longer say Linux makes no requests (#542).
- macOS: each release now publishes a ready-made `Hotshot.app` — `hotshot-X.Y.Z-macos.zip`, one universal build for Apple silicon and Intel Macs, so installing or updating the app is a download instead of a build — with its SHA-256 checksum `hotshot-X.Y.Z-macos.zip.sha256` beside it. The release workflow (`release-macos.yml`, `scripts/release-macos.sh`) builds it from the tagged commit with `scripts/bundle.sh --universal`, checks the built version and both architectures before uploading, and signs and notarizes only when the `HOTSHOT_MACOS_SIGNING_*` / `HOTSHOT_NOTARY_*` secrets are set; until the project has an Apple Developer signing identity the zip is unsigned, the release notes and README say so plainly, and the README's new "Download the app" install section covers the checksum and what macOS shows (#544).

- Linux / Windows: every line mirrored into the capture log now starts with a local timestamp and a `run=<start time>-<pid>` token, so lines from concurrent or successive hotkey captures sharing one log can be told apart; `runbooks/injection-failure.md` says to filter by run token (#517).

- Guard: `scripts/runbook-events.sh` now also checks runbook table rows whose first cell is marked `Log line` — free-form log text neither event-named nor fatal — and requires the quoted text to appear in `Sources/`, `linux/` or `windows/`, so a rename cannot leave a runbook row that matches no line any build writes (#489).
- `contract/ai-cli-targets.json` states the cross-platform CLI-detection contract (recognized names, typed-text form per kind, multi-CLI tie-break) and `contract/ai-cli-fixtures.json` holds golden process-tree fixtures that the Swift, Linux and Pester suites all replay, so a platform that disagrees with the spec fails its own CI (#480).
- Guard: `contract/typed-text-fixtures.json` pins the typing/refusal rules — which path may be typed for each CLI kind, how it is escaped or quoted, and which characters cause a refusal — as golden fixtures the Swift, Linux and Pester suites replay against `typedScreenshotText`, the Linux `typed_text` helper (extracted from the script's inline composition with no behavior change) and `Get-HotshotTypedText`, so a platform that drifts from the other two fails its own CI instead of all three suites passing against their own hardcoded cases; the contract's `typing` field now points at the fixture file (#508).

### Changed

- Tests: the nine live-watch `ScreenshotWatcherTests` no longer each block on the production 1.5s `WATCH_DEBOUNCE_SECONDS` — `ScreenshotWatcher` takes its debounce interval as an initializer parameter (the default stays the constant, so app behavior is unchanged) and the tests arm a 0.05s interval, cutting `swift test` on macOS from ~15.8s to ~2s while still running the real `DispatchSource` → debounce-timer → check pipeline (#529).
- `claude-code` is recognized as the Claude Code CLI on macOS and Linux, as it already was on Windows; Windows additionally now matches that name as a process name (`claude-code.exe`), not only as a command-line token (#480). (The macOS multi-CLI plain-path tie-break this PR's contract also states shipped separately — see the #481 entry under Fixed.)

### Fixed

- CI: the "Generate and validate the winget manifest" step of the Windows MSI packaging job now retries the `winget validate` invocation up to 3 times (10s, then 20s backoff, the same shape the gallery-install retries use) when the runner's `winget` WindowsApps app-execution alias launches the client with its own alias path as the command word — winget prints `Unrecognized command: <alias path>`, its usage text and exit 0x8A150002 without validating anything, a runner transient that cost an unrelated PR a red job; the invocation is the only thing retried, every other warning and error still fails the job unchanged, and a failure that persists through all three attempts still fails the step (#537).
- Runbooks: the injection-failure informational-events intro no longer says macOS emits all of the events below — macOS never emits `injection.typed` (the table's "(Linux, Windows)" label was right; the closed `DiagnosticEvent` set has no such case), so an operator triaging a macOS capture waited for an event that never appears on any terminal. The intro now names macOS's closest counterparts (`injection.iterm2` for iTerm2 typing, `injection.ctrl_v` for the Ctrl-V paste, and no attempt event for typing into any other terminal), and the Linux and Windows README Logging sections claim parity with the macOS app only for `terminal.cli_detected`, the one informational event all three platforms share, describing `injection.typed` as the Linux/Windows attempt event with no macOS equivalent (#533).
- CI: the Pester and PSScriptAnalyzer jobs now cache the user-scope PowerShell module directory (keyed on the pinned module version and the runner OS) and install from the PowerShell Gallery only when the restore misses — `Install-Module -Force` re-downloads even an already-present module, so the guard, not just the cache, is what saves the ~25s Pester and ~12s PSScriptAnalyzer gallery downloads every run paid; the retry loop added for #113 still guards the cold install (#528).
- Linux: a `HOTSHOT_LOG_MAX_BYTES` that is not a positive integer no longer silently disables the capture-log size cap: the value is validated once at startup, a `WARN config.invalid_log_max_bytes` line naming the rejected value is mirrored to the log and stderr, and the 65536-byte default is used — parity with the Windows module's guard; `linux/README.md` and `runbooks/injection-failure.md` document it. A value with leading zeros is normalized to its plain decimal (`080` caps at 80 bytes) instead of tripping bash's octal arithmetic in the trim, which skipped the trim branch and silently disabled the cap the same way (#525).
- macOS: `applescript.error` and `applescript.unavailable` now end with the script that failed (`script=injection`, `script=focus` or `script=notify`), so a failure to bring the terminal to the front or to post a notification is no longer mistaken for an injection failure; `runbooks/injection-failure.md` gives each its own row (#518).
- Release automation: `scripts/release.sh cut` now replaces a generated "What's Changed" release body (the notes the Windows MSI job's `--generate-notes` fallback leaves when it wins the tag race) with the version's `CHANGELOG.md` section — on every published release carrying one, not only the newest — so a release stranded with generated notes (v0.3.0's stayed that way for five days because every later `cut` inspected only the then-newest version) is repaired by re-running `cut`, or the release workflow, instead of only by the runbook's by-hand `gh release edit`; a body a person curated is left alone (#516).
- CI: the Label Helper workflow now checks that the commenter has triage permission or higher before a `/help-wanted`, `/good-first-issue` or `/hacktober-fest` comment adds its label; previously any GitHub account could label any issue or PR. The reply-only `/kind` and `/area` validation stays open to everyone (#514).
- Linux: the end-of-run notification no longer says "Screenshot captured" when an injection or clipboard warning was logged; it now says the screenshot was saved but typing or the clipboard failed and points at the hotshot log. Warning events and fatal `die` notifications are unchanged (#506).
- macOS: `terminal.cli_detected` now logs `cli=unknown` when no known CLI was found (or the tty was unknown) instead of `cli=claude`, matching Linux and Windows; the typed format is unchanged, and the runbook row documents it (#501).
- macOS: a failed tty AppleScript fetch during CLI detection now logs `WARN terminal.tty_fetch_failed` with the redacted error classification (for example `code=-1743 automation permission denied`) before `terminal.tty_unknown`, instead of being swallowed so the cause could not be told from a terminal with no tty; `runbooks/injection-failure.md` documents it (#500).
- Docs: the macOS verbose-logging step in `runbooks/injection-failure.md` now covers an installed `Hotshot.app` (`/Applications/Hotshot.app/Contents/MacOS/hotshot`), a `PATH` binary and `launchctl setenv` for Finder/Dock launches, instead of only a source checkout's `.build/release/hotshot`; the macOS verify step in `runbooks/release-rollback.md` points at it (#499).
- CI: the ShellCheck job now installs a pinned, checksum-verified shellcheck 0.12.0 instead of running whichever version the runner image carries, and the scripts lint clean on 0.9.0 through 0.12.0, so the command in CONTRIBUTING.md no longer fails on releases other than 0.11.x. `scripts/bundle.sh --install`, and the manual command it prints, now copy the app with `cp -R`, whose handling of symlinks POSIX specifies, instead of `cp -r` (#498).
- Windows: the `injection.sendkeys_failed` and `notify.user_failed` warnings no longer log the full raw exception (whose message can echo material built from the screenshot path, and which is one distinct string per possible .NET error); they now use the bounded shape `clipboard.rewrite_failed` established in #477 — the .NET exception type, plus a `keystroke_parse` flag on `injection.sendkeys_failed` saying whether SendKeys rejected the escaped keystroke string itself — with the exception message added only when `HOTSHOT_VERBOSE_LOGGING=1`. The `runbooks/injection-failure.md` rows for both events now name what the detail contains (#494).
- macOS: a failed injection AppleScript now logs `ERROR applescript.error` with the error number and a short classification (for example `code=-1743 automation permission denied`; the full error dictionary only with `HOTSHOT_VERBOSE_LOGGING=1`), instead of the raw `NSAppleScript` error text, which can quote the generated script and name the target terminal and so bypassed the #77 redaction every other diagnostic detail goes through — the same rule `clipboard.save_failed` already follows for write errors; `runbooks/injection-failure.md` documents the detail shape (#493).
- Docs: the README "From source" block no longer pins the release tag to check out (it said `v0.3.0` while `v0.3.1` was out, so a reader following it verbatim built a release behind the Homebrew formula); it now checks out the newest `v`-prefixed tag, so it cannot go stale per release. The ROADMAP "Recently shipped" release list includes v0.3.1, and a release-notes PR now also appends the new version to that list, per the Releases section of CONTRIBUTING.md (#490).
- Runbooks: the injection-failure triage table no longer tells an operator to match the log line `cannot determine tty ... defaulting to bracketed format`, which no build has emitted since the line became the `terminal.tty_unknown` event — a row the next table entry already documents — so "CLI detection failed" triage no longer dead-ends on a grep that returns nothing (#489).
- macOS: CLI detection on the target terminal's tty no longer classifies an AI CLI from a name that appears only inside another command's arguments (a `claude` directory in a path, an edited `copilot-notes.md`) — `ps -o command=` output is now matched only at positions that can name a command, the first token of a command line and the token after an interpreter such as `node`, `python3` or `env`, a stricter rule than the Linux and Windows per-argument reads, which still match a CLI name that forms a whole argument (`grep claude README.md`). Two different known CLIs on one tty (a multi-tab terminal whose focused tab is unknown) now type the bare escaped path, the one form every known CLI accepts, instead of the bracketed form, restoring the parity the README documents (#481).
- Windows: a failed clipboard rewrite after a capture now logs `WARN clipboard.rewrite_failed` with the exception type (the message only with `HOTSHOT_VERBOSE_LOGGING=1`), instead of a free-text `hotshot: could not rewrite the clipboard:` line with no severity or event name that filtering the capture log for `[WARN]` missed and that logged the raw exception text by default; `runbooks/injection-failure.md` documents it (#477).

## [0.3.1] - 2026-12-28

### Added

- Release automation: the merge of a release-notes PR (entries moved from `[Unreleased]` into a new `## [X.Y.Z] - YYYY-MM-DD` section) now tags `vX.Y.Z` at the commit that introduced the section, publishes the GitHub Release from the section text, builds and attaches the Windows MSI, and pushes the Homebrew tap formula bump branch with the `HOMEBREW_TAP_DEPLOY_KEY` deploy key, for which the tap opens the bump PR (#456), so tagged releases no longer lag behind `main` until someone notices (#405).

### Fixed

- Runbooks: the recovery check in `runbooks/injection-failure.md` now has its own Linux and Windows steps; it told every platform to wait for watcher and pasteboard events that only macOS logs.
- Runbooks: `runbooks/injection-failure.md` now covers a Linux Wayland path typed with characters missing and no warning, which v0.3.0 does with `ydotool` 1.0.4 or later, including how to check whether the installed script has the fix (#466).
- Linux: the ydotool typing fallback now passes `--escape=0` when the installed ydotool advertises the option. ydotool 1.0.4 escape-processes typed command-line strings by default and silently drops both the backslash and the character after it for every escape it does not know, so a shell-escaped path from a directory containing spaces (`/home/u/My\ Pictures/...`) was typed with those pairs missing and the AI CLI received a path that does not exist while ydotool exited 0; older releases that lack the option (v0.1.8 rejects it without typing) are detected via their own `ydotool type --help` and left untouched (#466).
- CI: the FOSSA license-scan workflow now rides out a transient FOSSA CLI download outage (a second analyze attempt after a four-minute wait) and, on PRs, backfills the diff-base revision to the FOSSA org before retesting when main's own push run failed to upload it — a single failed scan on `main` (a CLI-download 503) previously left every PR based on that commit red with "Revision for locator … was not found" until a person re-ran main's job (#462).
- macOS: when "Inject last screenshot" cannot list the screenshot folder, it now logs `ERROR screenshot.list_failed` and says the folder could not be listed, instead of reporting that it holds no screenshot files.
- macOS: when the watched screenshot folder cannot be listed, watch mode now logs `ERROR watcher.list_failed` instead of reporting `watcher.started` and then silently never noticing a screenshot.
- Windows: when the `Win32_Process` query fails or returns nothing during CLI detection, hotshot now logs `WARN cli.detection_unavailable` (the macOS and Linux event name) instead of falling back to the bracketed format behind an ordinary `cli=unknown` line.
- Windows: an unexpected error during a hotkey capture (for example the clipboard image could not be read) now logs `hotshot: capture failed unexpectedly (<type>)` and raises the failure notification, instead of ending the hidden window with no trace.
- Release automation: `scripts/release.sh cut` now retries a refused release-tag push through the Git Data API, and fails with the by-hand recovery (`git tag -s … && git push origin <tag>`) when both are refused. GitHub rejects a tag push by the default `GITHUB_TOKEN` whenever the tagged commit's `.github/workflows/` tree differs from any branch tip — a workflows permission that token can never hold — and the tag deliberately lands on the release-notes commit, so any workflow change merged after the notes leaves the trees different; the automation's own first run hit exactly that and cut no release (#405).
- Release automation: when the release tag cannot be published, `scripts/release.sh cut` now prints the whole by-hand recovery. The tag push alone starts only the Windows MSI build, so the message also gives the `cut` and `tap` runs that publish the CHANGELOG notes and open the Homebrew bump PR, and `runbooks/release-rollback.md` gains a "When a release did not cut" section (#447).

## [0.3.0] - 2026-12-23

### Added

- Guard: `scripts/changelog-tags.sh` (new, in the shell coverage gate, the Linux capture tests job and the release workflow) fails when a `v`-prefixed release tag has no matching `## [x.y.z] - <date>` section in `CHANGELOG.md` — at `HEAD` or at the tagged commit — so a release can no longer be cut while its changes still sit under `[Unreleased]` with every gate green, and the rollback runbook's per-tag record stays trustworthy (#432).
- Linux / Windows: diagnostics and fatal `hotshot:` messages are now mirrored, best-effort, into a size-capped per-user log (`${XDG_STATE_HOME:-$HOME/.local/state}/hotshot/capture.log` on Linux, `%LOCALAPPDATA%\Hotshot\capture.log` on Windows; override the location with `HOTSHOT_LOG_FILE` and the cap with `HOTSHOT_LOG_MAX_BYTES`), because the documented primary launch mode is a global hotkey whose hidden window makes `stderr` unreachable — so a failed hotkey capture can be triaged after the fact instead of only from a terminal re-run. Every mirrored line keeps its existing redaction and a broken sink never fails the capture (#414).
- Windows: releases now carry a per-user MSI (`hotshot-<version>-x64.msi`) built from `packaging/winget/` — it installs the capture scripts to `%LOCALAPPDATA%\Hotshot` and creates the Start Menu shortcut with the Ctrl+Alt+H hotkey, exactly like `windows/install.ps1`, no elevation needed — and a tag push builds and attaches it automatically. It is the installer artifact for the `HiveCommons.Hotshot` winget package, whose manifest is generated from the built MSI; CI builds, installs, major-upgrades and uninstalls the MSI so the packaging cannot rot (#422).
- macOS: the `app.launched` diagnostic now ends with the build version, e.g. `Hotshot [INFO] app.launched: <redacted>, version 0.2.1`, so a binary built with `scripts/build.sh` or `scripts/bundle.sh`, with no Info.plist to read, can be verified from the log during a rollback; a plain `swift build` reports `version dev` (#413).
- Build: `scripts/build.sh` is a release build with the `git describe` version stamped into the binary (the same string the app bundle's Info.plist records as `CFBundleVersion`), restoring the committed placeholder afterwards so the checkout stays clean; `scripts/bundle.sh` builds through it, and a plain `swift build -c release` still works but reports `version dev` (#413).
- Runbook: `runbooks/release-rollback.md` Verify (macOS) now words the binary-install check — `cmp "$(command -v hotshot)" .build/release/hotshot` from the good checkout, mirroring the Linux step — and names the version in the launch diagnostic (#413).

### Fixed

- Windows: a fatal capture failure (a dismissed or timed-out Snipping overlay, a screenshot folder that cannot be created, reserved in, or saved to) now raises a toast notification carrying the already-redacted `hotshot:` message, falling back to a message box where toast APIs are unavailable, so it no longer reaches only the hidden console window that the Start Menu shortcut and `hotshot.ahk` launch (#415).
- Runbooks: `runbooks/injection-failure.md` now covers the AutoHotkey wrapper's `hotshot-capture.ps1 not found next to hotshot.ahk` popup — shown when `windows/hotshot.ahk` cannot find the capture script beside it, so the hotkey does nothing except pop up — which previously matched no runbook entry (#433).
- Guard: `scripts/runbook-events.sh` now also extracts the fixed text of `MsgBox "..."` popups from `*.ahk` files and requires it in a runbook, so the hotkey wrapper's user-visible failure mode can no longer drift from the runbooks unseen (#433).
- Linux / Windows: the capture scripts now log `INFO terminal.cli_detected` (the detected CLI, and so the path format chosen) and `INFO injection.typed` (a typed injection was attempted), matching the macOS app's informational events, so triaging a Linux or Windows report against `runbooks/injection-failure.md` no longer has to rely on the transient desktop notification as the only success signal (#416).

## [0.2.2] - 2026-12-22

### Fixed

- Guard: `scripts/runbook-events.sh` now also checks the reverse direction — every diagnostic event a source emits (`DiagnosticEvent` raw values, `log_event` names, `Format-HotshotDiagnostic` event literals) must be named in a runbook — so a newly emitted event can no longer ship with no runbook entry; quoted dotted literals that are not events (CLI file names, macOS UTIs, SF Symbol names) are skipped through an explicit `NON_EVENT_LITERALS` allowlist (#409).

- macOS: when the screenshot folder cannot be opened, `ERROR watcher.open_failed` is now logged once per folder instead of every 30 s (with a `watcher.stopped` line each time) for as long as the app runs; `watcher.stopped` is now only logged when a live watch is dropped (#401).
- macOS: a screenshot folder override stored with a leading `~` (e.g. `defaults write` with `~/Shots`) is now expanded once where it is read, so the folder created at launch is the real one instead of a literal `~` directory relative to the working directory (#399).
- macOS: the menu's `Save to:` line is now refreshed each time the menu opens, so after the macOS screenshot location changes it no longer names the old folder while hotshot saves to and watches the new one.
- macOS: watch mode now reattaches when the screenshot folder is deleted, renamed or recreated at the same path, instead of silently ignoring new screenshots until auto-watch is toggled or the app relaunched (#391).
- macOS: when `/bin/ps` cannot be launched during CLI detection, hotshot now logs `WARN cli.detection_unavailable` (the Linux event name) instead of falling back to the bracketed format silently behind a normal-looking `terminal.cli_detected` line (#388).

## [0.2.1] - 2026-12-01

### Changed

- CI: the Swift, Pester and shell coverage gates now also fail when a floor lags the measured figure by more than 5 points, telling the author to raise the floor in the same PR; the Pester floor for `windows/HotshotCapture.psm1` rises from 88% to 90% (#348).

### Fixed

- macOS: **Inject last screenshot** now skips quarantined files (browser/Mail/Messages/AirDrop downloads) the same way watch mode already does, so it can no longer type the path of a received file into the AI CLI session instead of the user's own screenshot (#380).
- macOS: watch mode and **Inject last screenshot** now recognise `.heic` captures, so users who set `defaults write com.apple.screencapture type heic` get their screenshots injected (#376).
- macOS: **Change screenshot folder…** now expands a leading `~` in the configured screenshot folder, so the picker opens at the folder instead of a non-existent `~` path (#374).
- Linux: the screenshot name keeps its milliseconds on busybox `date` (Alpine/postmarketOS), where `%3N` is unsupported and used to produce `hotshot-YYYYMMDD-HHMMSS-.png` (#368).
- Guard: `scripts/runbook-events.sh` now keeps its reverse-DNS exclusion list in a documented `REVERSE_DNS_TLDS` variable (adding `co`, `uk`, `de`) and fails if an excluded prefix collides with an emitted event category, so the list can neither misclassify identifiers nor hide a real event (#345).
- Runbooks: `runbooks/injection-failure.md` now documents the `injection.iterm2` and `injection.iterm2.script` diagnostic events emitted by iTerm2 injection on macOS, so operators triaging iTerm2 captures have event entries in the runbook.
- Guard: `scripts/runbook-events.sh` now recognises event names with digits (e.g. `iterm2`) and more than two segments (e.g. `injection.iterm2.script`) so the runbook/source guard can validate them, matching the documented events in the runbooks.
- Runbook: the Linux `cli.detection_unavailable` warning is now listed in `runbooks/injection-failure.md`, so operators who see it have a triage entry.
- Linux: the screenshot filename is now reserved atomically before capture, so two captures in the same millisecond can no longer overwrite each other; the empty reservation is removed if the capture fails or is cancelled (#329).
- Windows: the screenshot filename is now reserved atomically (`CreateNew`) before the PNG is saved, so two captures in the same millisecond can no longer overwrite each other; the empty reservation is removed if the save fails (#333).
- Windows: when the screenshot file cannot be reserved for a reason other than a name collision (e.g. a read-only folder), the capture script now exits with a `hotshot: cannot reserve a screenshot file in <redacted> (<error type>)` message, matching the Linux port, instead of an unwrapped PowerShell exception that printed the full folder path (#335).
- Windows: when the screenshot directory cannot be created (e.g. a parent path that is a file), the capture script now exits with `hotshot: cannot create screenshot directory <redacted> (<error type>)`, matching the Linux port, instead of a PowerShell error that printed the full folder path (#359).
- Windows: when the PNG cannot be saved after the filename was reserved (e.g. the folder was removed in between), the capture script now exits with `hotshot: could not save screenshot in <redacted> (<error type>)`, like the reservation error, instead of echoing the .NET message, which can name the folder and file; `HOTSHOT_VERBOSE_LOGGING=1` keeps the full message.
- macOS: a screenshot watch whose first `start()` could not open the folder (not yet creatable, privacy permission not yet granted, volume not mounted) is now retried by the 30 s reconcile timer instead of staying dead until auto-watch is toggled or the app relaunched; the same retry re-arms a watch lost to a failed folder rebind (#327).

## [0.2.0] - 2026-10-29

### Added

- macOS and Linux: Gemini CLI is recognised and gets its `@path` form (`@` plus the backslash-escaped path) instead of the bracketed fallback (#307).
- Windows: Gemini CLI is recognised and gets `@"path"` (`@` plus the always double-quoted raw path), which Gemini CLI accepts on win32 without backslash unescaping (follow-up to #307).
- Menu action "Use macOS default folder" (shown while a custom screenshot folder is set) reverts the override, and the `Save to:` line now says whether the folder is the macOS default or custom (#297).
- Homebrew install via the `hivecommons/homebrew-hive` tap: `brew install hivecommons/hive/hotshot`; the README Install section now leads with it.

### Fixed

- Linux: CLI detection falls back to `pgrep -P` or `/proc/*/stat` on kernels without `CONFIG_PROC_CHILDREN`, and logs `WARN cli.detection_unavailable` when no process-tree source is usable.
- macOS: hotshot now recognises its own enriched clipboard text when the screenshot folder path contains a backslash, instead of saving a duplicate PNG each time (#301).
- Linux and Windows: when a terminal process tree runs both claude and a plain-path CLI (multi-tab terminal servers), classification now returns the escaped bare path instead of the bracketed claude format (#294).
- Windows: `Get-TargetCli` no longer classifies `CLAUDE.md` or a `claude\` path segment in a child command line as the claude CLI (#290).
- Linux and Windows: target classification now matches CLI names per command-line argument, so a `claude <x>` path component no longer selects the claude format (#292).
- Watch mode now follows an external change of the macOS screenshot location instead of staying on the old folder, and reading that location no longer forks `defaults` on every lookup.
- A focus-lost or refused-filename injection now posts only its own notification instead of also telling you to re-allow Automation.
- Linux: the CopyQ clipboard entry now also carries a `text/uri-list` file URI alongside the PNG and the plain path (#309).
- macOS: `scripts/bundle.sh` now derives `CFBundleShortVersionString` from the git tag (`v0.2.0` gives `0.2.0`) instead of a hard-coded `1.0.0`, and sets `CFBundleVersion` to the full `git describe` string (#300).

## [0.1.0] - 2026-10-23

First tagged release. Full auto-generated notes are on the [GitHub Release](https://github.com/hivecommons/hotshot/releases/tag/v0.1.0).

### Added

- macOS menu-bar app, Linux shell script (X11 and Wayland) and Windows PowerShell helper (with optional AutoHotkey v2) that turn a screenshot into a path in your AI terminal.
- CLI-aware text injection for Claude Code, GitHub Copilot CLI, aider and opencode, with safe fallback for unknown targets.
- Clipboard enrichment with image data, file URLs and shell-escaped text paths.
- `scripts/bundle.sh` to build and install a macOS app bundle, and `--uninstall` support in the Linux and Windows installers.
- Hermetic Linux and Windows test suites and extracted `HotshotCore` helpers for shared macOS decision logic.
- Runbooks for injection failures, release rollback and postmortems.

[Unreleased]: https://github.com/hivecommons/hotshot/compare/v0.3.1...HEAD
[0.3.1]: https://github.com/hivecommons/hotshot/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/hivecommons/hotshot/compare/v0.2.2...v0.3.0
[0.2.2]: https://github.com/hivecommons/hotshot/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/hivecommons/hotshot/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/hivecommons/hotshot/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/hivecommons/hotshot/releases/tag/v0.1.0
