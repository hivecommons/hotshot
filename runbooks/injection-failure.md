# Runbook: screenshot is captured but nothing lands in the terminal

User impact: the screenshot is taken, but its path (or image paste) never appears in the terminal session. All diagnostics are local; nothing is sent anywhere, so triage starts on the affected machine.

## 1. Turn on verbose diagnostics

Diagnostics are stable event names and severities. Set `HOTSHOT_VERBOSE_LOGGING=1` before launching to include redacted values.

<<<<<<< Updated upstream
- macOS: quit hotshot, then launch the build you actually run from a terminal (or watch Console.app, filter on `Hotshot`, which shows only the redacted lines):
  - App bundle (`scripts/bundle.sh --install`): `HOTSHOT_VERBOSE_LOGGING=1 /Applications/Hotshot.app/Contents/MacOS/hotshot`.
  - Homebrew or other binary on your `PATH`: `HOTSHOT_VERBOSE_LOGGING=1 hotshot` (`command -v hotshot` shows which build runs).
  - Source checkout: `HOTSHOT_VERBOSE_LOGGING=1 .build/release/hotshot`.
  - An app started from Finder, the Dock or `open` does not inherit shell variables, so setting the variable in a shell does not reach it. To start it that way with verbose logging, run `launchctl setenv HOTSHOT_VERBOSE_LOGGING 1` and relaunch; undo it afterwards with `launchctl unsetenv HOTSHOT_VERBOSE_LOGGING`.
- Linux / Windows: set the variable before running `hotshot-capture.sh` / `hotshot-capture.ps1`; events go to `stderr` and are mirrored to a bounded per-user log — `${XDG_STATE_HOME:-$HOME/.local/state}/hotshot/capture.log` on Linux, `%LOCALAPPDATA%\Hotshot\capture.log` on Windows (override the location with `HOTSHOT_LOG_FILE` and the size cap with `HOTSHOT_LOG_MAX_BYTES`). A hotkey-launched capture has no terminal, so after a failed run read the last lines of that log instead of re-running from a terminal.
=======
- macOS: quit hotshot, run `HOTSHOT_VERBOSE_LOGGING=1 .build/release/hotshot` from a terminal (or watch Console.app, filter on `Hotshot`).
- Linux / Windows: set the variable before running `hotshot-capture.sh` / `hotshot-capture.ps1`; events go to `stderr` and are mirrored to a bounded per-user log — `${XDG_STATE_HOME:-$HOME/.local/state}/hotshot/capture.log` on Linux, `%LOCALAPPDATA%\Hotshot\capture.log` on Windows (override the location with `HOTSHOT_LOG_FILE` and the size cap with `HOTSHOT_LOG_MAX_BYTES`). A hotkey-launched capture has no terminal, so after a failed run read the last lines of that log instead of re-running from a terminal. Every line in that log starts with a local timestamp and `run=<start time>-<pid>`; concurrent captures append to the same file, so filter by the `run=` token of the failed run (`grep 'run=<token>' capture.log`) before matching its last event to a cause.
>>>>>>> Stashed changes

## 2. Match the last event to a cause

| Event | Meaning | Action |
|---|---|---|
| `watcher.open_failed` (error) | macOS could not open the screenshot directory, so nothing is watched. Logged once per folder: hotshot retries every 30 s without repeating it, and logs `watcher.started` when the folder can be opened again. | Check the screenshot location exists and is readable (`defaults read com.apple.screencapture location`). Once it is fixed, expect `watcher.started` within 30 s; restart hotshot only if it does not appear. |
| `watcher.list_failed` (error) | The screenshot folder is being watched but its contents could not be listed, so new screenshots are not noticed. Logged once per folder, until a listing succeeds again. | Check that your user can read the folder, and that hotshot is allowed to access it (System Settings, Privacy & Security, Files and Folders). Then turn watch mode off and on, and expect `watcher.started` with no `watcher.list_failed` after it. |
| `screenshot.list_failed` (error, macOS) | "Inject last screenshot" could not list the screenshot folder, so nothing was typed. The notification (when notifications are on) names the folder. | Check that the folder exists and your user can read it, and that hotshot is allowed to access it (System Settings, Privacy & Security, Files and Folders). Then choose "Inject last screenshot" again. |
| `watcher.directory_changed` (info) | The watch is being re-bound (path shown): either the screenshot location changed while watching, or the folder at the same path was deleted, renamed or recreated (checked every 30 s; a missing folder is created again). Files already in the folder at re-bind time are not injected. Not to be confused with `watcher.directory_change` (verbose-only), which is plain file activity in the watched folder. | Not a fault. Expect a `watcher.started` for the same path right after it. If the new folder cannot be opened you get `watcher.open_failed` (new path) instead and the previous folder stays watched. |
| `watcher.started` but no `watcher.new_screenshot` | Watching, but no new file matched. | Confirm the screenshot is saved to the watched directory, not the clipboard (clipboard mode uses `pasteboard.*` events). |
| `pasteboard.read_failed`, `pasteboard.png_conversion_failed`, `pasteboard.write_failed`, `clipboard.save_failed` | Clipboard image could not be read, converted, saved or written back to the pasteboard. hotshot refuses to auto-paste an image it could not save. | Retake the screenshot; check free disk space and write access to the screenshot folder. |
| `applescript.unavailable`, `applescript.error` (error) | macOS could not run the injection script. Most often Accessibility or Automation permission is missing or was revoked. The `applescript.error` detail is the AppleScript error number with a short classification (for example `code=-1743 automation permission denied`); the full error text, which can quote the script and name the terminal, appears only with `HOTSHOT_VERBOSE_LOGGING=1`. | System Settings > Privacy & Security > Accessibility (and Automation): remove and re-add hotshot, then relaunch. |
| `watcher.quarantined_skipped` (warn) | The new file carries `com.apple.quarantine` — it was downloaded or received (browser, Mail, Messages, AirDrop), not captured — so watch mode refused to inject it. | Not a fault. "Inject last screenshot" skips quarantined files too; paste or type the path yourself if you really want that file. Do not bypass the check. |
| `watcher.stale_skipped` (warn) | The new file became visible in the screenshot folder more than 10 s before watch mode checked it (age is measured from the rename that revealed the capture, not from the last write), so it was refused as stale. | Not a fault for old files. If you just took the capture, use "Inject last screenshot"; set `HOTSHOT_VERBOSE_LOGGING=1` to see the file names. |
| `injection.control_chars_refused`, `injection.shell_metachars_refused` (warn) | The filename was refused on purpose, to avoid typing something unsafe into a shell. | Not a fault. Fix the screenshot naming template so names contain no control characters or shell metacharacters. Do not bypass the check. |
| `clipboard.untrusted_refused` (warn) | macOS could not save the clipboard image, so auto-paste (or manual Ctrl-V inject) was skipped rather than pasting an image of unknown origin. | Check free disk space and write access to the screenshot folder, then copy the image again. Do not bypass the check. |
| `screenshot.no_terminal` (warn) | A new screenshot file was detected but no terminal has been tracked (or the tracked terminal has quit, which drops it), so nothing was typed. | Focus the target terminal once, then take the screenshot again (or use "Inject last screenshot"). |
| `clipboard.no_terminal` (warn) | A clipboard image was detected but no terminal has been tracked (or the tracked terminal has quit, which drops it). | Focus the target terminal once, then copy the image again. |
| `injection.focus_lost` (warn) | The terminal could not be brought back to the front after the capture (X11 and Windows), a different window held focus once the capture finished (Wayland on sway/hyprland), or the tracked terminal was not frontmost when the System Events keystrokes were about to be sent (macOS, every terminal except iTerm2), so nothing was typed. The screenshot is saved and on the clipboard. | Paste manually. Keep the terminal focused and avoid switching windows while selecting the region or while the capture is being delivered. |
| `injection.no_foreground_terminal` (warn, Windows) | No terminal window was focused when the hotkey was pressed. | Press the hotkey while the target terminal is focused. |
| `injection.sendkeys_failed` (warn, Windows) | SendKeys threw while typing the path. The detail is the .NET exception type plus whether the escaped keystroke string itself was rejected (`keystroke_parse=True` means hotshot built a string SendKeys refused to parse); the full error is added only with `HOTSHOT_VERBOSE_LOGGING=1`. | Run hotshot at the same privilege level as the terminal (for example when access is denied because the terminal runs elevated); rerun with `HOTSHOT_VERBOSE_LOGGING=1` to add the full error to the line. |
| `clipboard.rewrite_failed` (warn, Windows) | The screenshot was saved, but the clipboard could not be rewritten with it (another app held the clipboard open, for example a clipboard manager or remote-desktop session). The capture carries on and the path is still typed, but pasting gives whatever the clipboard held before, not the screenshot. The detail is the .NET exception type. | Paste the typed path or open the file from the screenshot folder instead. If it recurs, close the app that holds the clipboard, and rerun with `HOTSHOT_VERBOSE_LOGGING=1` to add the full error to the line. |
| `notify.user_failed` (warn, Windows) | hotshot could not surface a fatal capture failure to the user: the toast APIs were unavailable and the message-box fallback failed too. The detail is the .NET exception type from the failed fallback; the full error is added only with `HOTSHOT_VERBOSE_LOGGING=1`. | The fatal `hotshot: <message>` line (and this warning) are mirrored to the capture log named in section 1. Read the last lines of that log, then match the message in the capture-script table below. |
| `injection.ydotool_failed` (warn, Wayland) | `ydotool` could not type the path. | Start the `ydotoold` daemon and confirm the user can access its socket. |
| `injection.tool_missing`, `clipboard.tool_missing` (warn, Linux) | The typing or clipboard helper named in the detail is not installed. | Install the tool named in the message (`xdotool`, `wtype` or `ydotool`; `xclip` or `wl-clipboard`). |
| `injection.xdotool_failed`, `injection.wtype_failed` (Linux) | Typed injection tool failed. | Verify `xdotool` (X11) or `wtype` (wlroots) is installed and matches the session type (`echo $XDG_SESSION_TYPE`). |
| `clipboard.xclip_failed`, `clipboard.wl_copy_failed`, `clipboard.copyq_failed` (Linux) | Clipboard tool failed. | Verify `xclip` (X11) / `wl-clipboard` (Wayland) / CopyQ is installed and a display is reachable. |
| `cli.detection_unavailable` (warn, Linux, macOS, Windows) | Linux: neither `/proc/<pid>/task/*/children` nor the fallback (`pgrep -P`, then `/proc/*/stat`) was usable, so CLI detection could not walk the terminal's child processes; logged once per capture. macOS: `/bin/ps` could not be launched to list the terminal's tty processes; the detail is the launch error. Windows: the `Win32_Process` query failed or returned nothing; the detail is the PowerShell error id, or `no processes returned`. In each case the path is typed in the bracketed default form. | Informational. If the wrong path format is typed, on Linux run hotshot where `/proc` is readable (a kernel with `CONFIG_PROC_CHILDREN=y`) or `pgrep` is installed; on macOS check that `/bin/ps` runs from a terminal; on Windows run `Get-CimInstance Win32_Process` in PowerShell and repair WMI if it fails. See the platform README for the supported CLIs. |
| Log line `no terminal tracked` | No terminal has been focused since hotshot started, so there is nowhere to inject. | Focus the target terminal once, then take the screenshot again. |
| `terminal.tty_unknown` (warn, macOS) | hotshot has no tty for the target terminal, so it could not detect which CLI is running and typed the path in the bracketed default form. If `terminal.tty_fetch_failed` precedes it, the AppleScript that reads the tty failed and that line names the cause; on its own, the terminal exposes no tty to AppleScript. | Informational. If `terminal.tty_fetch_failed` precedes it, follow that row; otherwise there is no permission to fix. See the platform README for the supported CLIs. |
| `terminal.tty_fetch_failed` (warn, macOS) | The AppleScript that reads the target terminal's tty failed, so CLI detection fell back to the bracketed default (`terminal.tty_unknown` follows). The detail is the redacted error classification, for example `code=-1743 automation permission denied`, `code=-609 connection invalid` (terminal gone mid-event), or `script could not be compiled`; the full error text appears only with `HOTSHOT_VERBOSE_LOGGING=1`. | Grant Automation access (System Settings > Privacy & Security > Automation) for `-1743`; otherwise retry with the terminal focused. |

On macOS, if no event is logged at all, hotshot is probably not running: relaunch it and look for `app.launched`. Linux and Windows have no `app.launched`: each hotkey press runs the capture script once, and a run that stops early prints a single `hotshot: <message>` line instead of an event. Match it in the next table.

### Capture script stopped with a `hotshot:` message (Linux, Windows)

These lines have no event name and stop the run, so nothing reaches the terminal or the clipboard. On Linux the message is also shown as a desktop notification when `notify-send` is installed; on Windows it is also raised as a toast notification (or a message box when toasts are unavailable). When the script is started from a hotkey, read the message from the capture log named in section 1 — every fatal line is mirrored there verbatim, so the failed run can be triaged after the fact. The folder is shown as `<redacted>` unless `HOTSHOT_VERBOSE_LOGGING=1` is set.

| Message | Meaning | Action |
|---|---|---|
| `no graphical session detected (neither WAYLAND_DISPLAY nor DISPLAY is set)` (Linux) | The script was started outside the desktop session (for example from cron, ssh or a service that lacks the session environment). | Bind the hotkey in the desktop environment, or pass `WAYLAND_DISPLAY` / `DISPLAY` through to whatever launches the script. |
| `no capture tool found`, `region capture on Wayland needs 'slurp'` (Linux) | The capture helper for this session type is not installed. | Install the tool named in the message: `maim` (or `scrot`) on X11, `grim` and `slurp` on Wayland. `--full` skips region selection and does not need `slurp`. |
| `capture cancelled`, `capture cancelled or maim failed`, `capture cancelled or scrot failed`, `maim failed`, `scrot failed`, `grim failed` (Linux) | Region selection was aborted (Esc), or the capture tool exited with an error. | If it was not cancelled on purpose, run the same tool by hand from a terminal to see its own error. |
| `capture failed unexpectedly (<type>)` (Windows) | A step with no message of its own threw, for example reading the clipboard image or opening `ms-screenclip:`. `<type>` is the .NET exception type. | Rerun with `HOTSHOT_VERBOSE_LOGGING=1` to add the full error to the line. A screenshot saved before the failure stays in the screenshot folder. |
| `capture cancelled or timed out (no image appeared on the clipboard)` (Windows) | The Snipping overlay (`ms-screenclip:`) was dismissed, or no image reached the clipboard within 60 s. | If it was not cancelled on purpose, check that Snipping Tool is installed and that `ms-screenclip:` opens the overlay from Win+R. |
| `cannot create screenshot directory`, `cannot reserve a screenshot file in`, `screenshot file was not created` (Linux), `could not save screenshot in` (Windows) | The screenshot folder is missing, not a directory, not writable, or the disk is full. On Windows the exception type follows in parentheses. | Rerun with `HOTSHOT_VERBOSE_LOGGING=1` to see the folder (and on Windows the full error), then check it is a writable directory with free space. |

### Path typed with characters missing (Linux, Wayland with `ydotool`)

`ydotool` 1.0.4 and later treat backslashes in typed text as escapes and drop each pair they do not recognise. Copilot, Aider, OpenCode and Gemini get a shell-escaped path, so a screenshot folder with spaces arrives as a path that does not exist. `ydotool` exits 0, so no warning is logged. hotshot v0.3.0 is affected (issue #466).

Check the installed script with `grep -c -- '--escape=0' "$(command -v hotshot-capture)"`. A count of `0` means it lacks the fix: run `linux/install.sh` from an up-to-date `main` (or a release newer than v0.3.0), with the same `--prefix` as before. Until then, point the hotkey at a screenshot folder without spaces or other shell-special characters (`--dir`).

### AutoHotkey hotkey wrapper popup (Windows)

The optional AutoHotkey wrapper (`windows/hotshot.ahk`, see `windows/README.md`) is not a capture script: when something is wrong it shows a popup titled `hotshot` instead of writing a `hotshot:` line, and no capture runs at all. The popup shows the interpolated script path in parentheses.

| Message | Meaning | Action |
|---|---|---|
| `hotshot-capture.ps1 not found next to hotshot.ahk (<script path>)` | The wrapper found no `hotshot-capture.ps1` in its own folder (moved install, partial uninstall, or the wrapper run from a folder without the capture script), so the hotkey did nothing except show the popup. | Re-run `windows/install.ps1` so both files land in the same folder, or move the wrapper next to the installed `hotshot-capture.ps1` (by default `%LOCALAPPDATA%\Hotshot`). |

### Informational events

These info-level events show how far capture and injection progressed; they do not by themselves prove that anything appeared in the terminal. Match any following warning or error against the table above. Values such as terminal names and paths are redacted unless verbose logging is enabled. macOS emits all of the events below; the Linux and Windows capture scripts emit the capture-run subset (`terminal.cli_detected` and `injection.typed`).

| Event | Meaning | Triage use |
|---|---|---|
| `target.seeded` | The frontmost app was a supported terminal and became the initial target. | Confirms a target was selected; check the terminal name in verbose logs if delivery goes to an unexpected session. |
| `target.found_running` | No frontmost terminal was available, so a running supported terminal became the target. | Focus the intended terminal to update the target before retrying. |
| `target.changed` | A supported terminal was activated and recorded as the target. | Confirms which terminal activation updated the target; its name is visible in verbose logs. |
| `target.terminated` | The tracked terminal quit (or was found no longer running), so its target was cleared. | Focus a running terminal before retrying; otherwise capture can reach a no-terminal warning. |
| `clipboard.watch_started` | Clipboard polling started. | Confirms clipboard watch mode is active; look for an image-detected event after copying a new image. |
| `clipboard.watch_stopped` | Clipboard polling was stopped or reset before starting again. | Normal during a restart of polling. If no start follows, enable clipboard watch mode before expecting automatic injection. |
| `clipboard.image_detected` | A clipboard change containing an image reached the injection coordinator; the detail includes its change count. | Detection precedes saving/enriching the clipboard and target lookup; inspect subsequent events for save, trust or target failures. |
| `clipboard.manual_inject` | The manual clipboard-injection action found a target and an image and is about to save/enrich it. | Confirms the menu action reached the attempt stage; it can still be refused if enrichment fails. |
| `screenshot.inject_last` | The manual last-screenshot action found a target and a screenshot file and is about to inject its path. | The selected path is visible in verbose logs; inspect following injection events for the outcome. |
| `watcher.stopped` | A live screenshot-folder watch was stopped or reset before starting again. Not logged when no watch was running (first start, or a retry of a folder that could not be opened). | Normal when watch mode is turned off or during a directory rebind. If no start follows, enable screenshot watch mode and check for an open failure. |
| `watcher.new_files` | A debounced folder check found new screenshot filenames, before quarantine and age filtering. | Normal logs show a count; verbose logs add filenames. A nonzero count does not guarantee an injectable screenshot; check for skipped-file warnings. |
| `terminal.cli_detected` | Path injection resolved the target CLI and its path format (detail `cli=<name>`); emitted on macOS, Linux and Windows. `cli=unknown` means no known CLI was found and the bracketed default was typed (the same on all three platforms). A preceding `cli.detection_unavailable` warning means detection fell back to the bracketed default. | Check the logged CLI when the typed format is unexpected; `cli=unknown` means detection found nothing; a preceding `cli.detection_unavailable` warning means detection fell back to the bracketed default. |
| `injection.ctrl_v` | A Ctrl-V injection attempt is about to run against the tracked terminal. | Confirms paste was attempted, not completed; check for a following focus-loss warning or AppleScript error. |
| `injection.typed` (Linux, Windows) | A typed-injection attempt is about to run against the focused terminal (`xdotool`/`wtype`/`ydotool` on Linux, SendKeys on Windows). | Confirms typing was attempted, not completed; a following focus-loss, tool-missing or tool-failed warning explains why nothing landed. A refusal (control characters, shell metacharacters) or `-NoType`/`--no-type` logs no attempt event. |
| `injection.iterm2` | An iTerm2 injection via its own AppleScript is about to run against the tracked session. | Confirms iTerm2 attempt, not completion; detail is the typed path; check for a following `applescript.error`. |
| `injection.iterm2.script` (verbose-only) | The AppleScript source that was run for iTerm2 injection. | Use to see exactly what was sent when the typed text looks wrong. |
| `applescript.result` (verbose-only) | An AppleScript completed successfully; the detail is its string result, or `(none)`. | Can come from injection, focus or notification scripts. Correlate with nearby events and verify terminal contents rather than treating it alone as proof of delivery. |

## 3. Verify recovery

### macOS

1. Take a fresh screenshot while the target terminal is focused.
2. Confirm the matching `watcher.new_screenshot` (or `pasteboard.loaded`) event appears, with no error following it.
3. Confirm the path or image appears in the terminal.

### Linux and Windows

The capture scripts have no watcher, so they never log the macOS events above. Lines in the capture log named in section 1 carry a timestamp and a `run=` token, but renaming it first (keep it for escalation) still leaves only this test's lines in the new log.

1. Focus the target terminal and press the capture hotkey.
2. Confirm the new log has `terminal.cli_detected` followed by `injection.typed`, with no `hotshot:` line and no warning other than `cli.detection_unavailable`.
3. Confirm the complete path appears in the terminal. `injection.typed` records the attempt, not the delivery.

## 4. Escalate

If a regression follows a new build, follow [release-rollback.md](release-rollback.md) for that build and open an issue with the event names seen (not screenshot paths or clipboard contents). Review verbose logs before attaching them, as they may contain local paths.
