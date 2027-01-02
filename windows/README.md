# hotshot for Windows

Take a screenshot, and it lands in your terminal — the Windows port of
hotshot. A dependency-light PowerShell script driven by a global hotkey:
press the hotkey while your terminal is focused, snip a region with the
built-in Snipping Tool overlay, and hotshot:

1. Saves the PNG to `%USERPROFILE%\Pictures\hotshot\hotshot-YYYYMMDD-HHMMSS-mmm.png`
   (milliseconds, plus a `-N` suffix if the name is already taken; override
   the folder with the `HOTSHOT_DIR` environment variable or `-Dir`; relative paths and a leading `~` are resolved to an absolute path)
2. Rewrites the clipboard with one multi-format entry: the **image**, the
   **plain-text path**, and a **file drop list** (the Explorer-copy
   equivalent of macOS' file URL) — so Ctrl-V works in Claude Code, GUI
   apps, and CLIs that paste text
3. Detects which AI CLI is running in the terminal that was focused before
   the overlay (by walking its child processes — Windows Terminal, conhost,
   etc.), brings the terminal back to the front, and — only if it really is
   in the foreground again — types the format that
   CLI understands:

<details>
<summary>Advanced reference: CLI process detection and Windows path formats</summary>

| CLI in focused terminal | Typed injection |
|---|---|
| Claude Code (`claude`, `claude-code`) | `[C:\path\to\shot.png] ` (bracketed) |
| GitHub Copilot CLI / aider / OpenCode | bare path (double-quoted if it contains spaces or shell metacharacters; refused if it contains `"`, `$` or `` ` ``) + space |
| Gemini CLI (`gemini`) | `@"C:\path\to\shot.png" ` (`@` plus the always double-quoted raw path; refused if it contains `"`) |
| unknown | bracketed (historical default) |

Two or more of claude / copilot / aider / opencode / gemini in the same terminal process tree (e.g. gnome-terminal / kitty / Windows Terminal tabs) -> bare path, because the focused tab cannot be told apart and every supported CLI accepts the escaped path.

This is the same clipboard/typing contract as the macOS app, stated normatively in [`contract/ai-cli-targets.json`](../contract/ai-cli-targets.json).

</details>

## Install

Capture uses built-in Windows components (PowerShell 5.1+, Snipping Tool on
Windows 10 1809+). The clone route also requires Git. Have a supported coding
assistant installed and signed in before your first capture.
Run the following commands in **PowerShell**. `-ExecutionPolicy Bypass` applies
to that PowerShell process only; it does not permanently change your policy.
Review the downloaded scripts before allowing them to run, and respect any
organization-enforced policy.

```powershell
git clone https://github.com/hivecommons/hotshot.git
cd hotshot\windows
powershell -ExecutionPolicy Bypass -File install.ps1
```

The installer copies the scripts (including the required `HotshotCapture.psm1` module) to `%LOCALAPPDATA%\Hotshot` and creates a
Start Menu shortcut with the global hotkey **Ctrl+Alt+H** (shortcut hotkeys
are limited to Ctrl+Alt/Ctrl+Shift combos — pick another with
`-Hotkey 'Ctrl+Shift+F12'` etc.). Uninstall with `install.ps1 -Uninstall`.

There is no `winget` package: `winget install` does not work for Hotshot, and
no package is currently planned (the tracking issue, #422, was closed as not
supported). `install.ps1` above is the install path. The MSI attached to
releases from v0.3.0 can also be installed directly.

### Optional: AutoHotkey v2 for an instant hotkey

Start Menu shortcut hotkeys can take a second to launch. If you have
[AutoHotkey v2](https://www.autohotkey.com) installed, press Win+R and enter
`%LOCALAPPDATA%\Hotshot\hotshot.ahk`. To launch it at sign-in, enter
`shell:startup` in Win+R and put a shortcut to that file in the folder that
opens. Press **Ctrl+Shift+PrintScreen** instead.

## Usage

1. Focus the terminal running your AI CLI.
2. Press the hotkey.
3. Snip a region with the Snipping Tool overlay.
4. hotshot saves the PNG, loads the clipboard, refocuses your terminal, and
   types the path in the right format. Press Enter.

Confirm the PNG exists in your Pictures `hotshot` folder and the terminal input
contains the path before submitting. If it does not, confirm you focused the
terminal before capture and check [Logging](#logging); a focus failure can leave
the file and clipboard intact without typing anything.

Manual invocation from the **installed folder**, not the checkout:

```powershell
cd "$env:LOCALAPPDATA\Hotshot"
powershell -ExecutionPolicy Bypass -File .\hotshot-capture.ps1
```

Optionally append `-NoType` to save and copy without typing, or `-Dir C:\shots`
to choose a destination folder.

## Version and updates

The script has no menu, so showing the version and updating are commands:

```powershell
powershell -ExecutionPolicy Bypass -File .\hotshot-capture.ps1 -Version      # prints the installed version, e.g. "hotshot 0.3.1"
powershell -ExecutionPolicy Bypass -File .\hotshot-capture.ps1 -CheckUpdate  # says whether a newer release is published
powershell -ExecutionPolicy Bypass -File .\hotshot-capture.ps1 -Update       # updates to the newest release when one is newer
```

- `windows\install.ps1` records the release it installs, so `-Version` can
  report it. A copy with no recorded version — a git checkout, or one
  installed from a checkout that is not exactly at a release tag — prints
  `hotshot dev`.
- An install made from the `hotshot-X.Y.Z-x64.msi` package reports the
  version Windows recorded for the package (the one under Settings > Apps).
- `-CheckUpdate` looks only when you run it: one short anonymous HTTPS
  request to this project's releases (ten seconds by default; override the
  ceiling with the `HOTSHOT_UPDATE_TIMEOUT` environment variable, which
  must be a plain positive integer — `0` or a non-numeric value keeps the
  default), sending
  nothing about you.
- `-Update` does nothing when the installed copy is already current, and
  never moves backwards: a development copy, or one ahead of the latest
  release, is left alone.
- The update matches how hotshot was installed, and never runs one over the
  other (see [`runbooks/release-rollback.md`](../runbooks/release-rollback.md)):
  an install made from the `hotshot-X.Y.Z-x64.msi` package downloads that
  package from the new release, checks it against the SHA-256 published with
  the release, and installs it the same per-user way — no administrator
  rights — while an install made with `windows\install.ps1` replaces the
  scripts in `%LOCALAPPDATA%\Hotshot` with the ones from the release.
- The new scripts are checked before anything replaces the old ones — they
  must parse, run, and report the release asked for — and the previous copy
  is put back if that check of the installed copy fails. Each script is
  replaced by an atomic swap within the install folder (staged as a
  `<name>.new` file beside the installed copy, then exchanged with it
  through the Win32 `ReplaceFile` API), so a kill or power loss during the
  replacement cannot leave a partial script at the install path. The
  put-back after a failed install or check is still an in-place copy. A
  package that does not install leaves the previous version
  installed (Windows Installer rolls a failed upgrade back).
- Pressing the capture hotkey never contacts the network and never waits for
  an update: the capture path makes no request at all.

## Parity notes

- **Capture UI**: uses the native `ms-screenclip:` Snipping Tool overlay
  (Windows 10 1809+) instead of custom capture code — same
  select-a-region experience as macOS ⌘⇧4.
- **Focus tracking**: the foreground window at hotkey press time is treated
  as the target terminal (the macOS app tracks the last-clicked terminal).
  Press the hotkey while the terminal is focused.
- **Typed path format**: Windows shells don't use POSIX backslash escaping,
  so the "bare escaped path" becomes a double-quoted path when it contains
  spaces or shell metacharacters — the Windows drag-and-drop equivalent. A
  path containing `"`, `$` or `` ` `` is not typed at all (the screenshot is
  still saved and on the clipboard), because double quotes cannot protect a
  literal quote and PowerShell interpolates `$(...)` and backtick escapes
  inside them.
- **No file watcher**: the hotkey performs capture + inject in one step.
  Win+Shift+S and other native shortcuts are unaffected.

## Logging

Diagnostics are written to `stderr` as stable event names and severities and
normally omit the screenshot directory, filenames, and other local values —
matching the macOS app. Every run also logs two INFO events —
`terminal.cli_detected` (the detected CLI, so the chosen path format leaves a
greppable line) and `injection.typed` (a typed injection was attempted).
`terminal.cli_detected` is the one informational event the macOS app also
emits; `injection.typed` is the Linux and Windows attempt event and has no
macOS counterpart — the macOS app logs `injection.iterm2` for iTerm2 typing,
`injection.ctrl_v` for the Ctrl-V paste, and no attempt event when typing
into any other terminal. Because the Start Menu shortcut and the AutoHotkey
binding launch the script with a hidden window
(its `stderr` is unreachable), every diagnostic and fatal line is also
mirrored to a size-capped per-user log at
`%LOCALAPPDATA%\Hotshot\capture.log` (override the location with
`HOTSHOT_LOG_FILE` and the cap with `HOTSHOT_LOG_MAX_BYTES`, which must be
a positive integer byte count — `0` or a non-numeric value falls back to
the 65536-byte default), so a failed
capture can still be diagnosed after the fact. Set the
`HOTSHOT_VERBOSE_LOGGING=1` environment variable before running
`hotshot-capture.ps1` to include the redacted values for local debugging.
This stays local only; no telemetry is sent anywhere.

A fatal capture failure (a dismissed or timed-out Snipping overlay, a
screenshot folder that cannot be created or written to) also raises a
Windows toast notification carrying the same redacted message — or a
message box when toast notifications are unavailable — because both the
Start Menu shortcut and `hotshot.ahk` hide the console window, so the error
text alone would never be seen.
