# hotshot for Linux

Take a screenshot, and it lands in your terminal — the Linux port of hotshot.
One dependency-light shell script; no daemon. You bind it to a hotkey with
your desktop environment, press the hotkey, select a region, and hotshot:

1. Saves the PNG to `~/Pictures/hotshot/hotshot-YYYYMMDD-HHMMSS-mmm.png`
   (milliseconds, plus a `-N` suffix if the name is already taken; override
   the folder with `HOTSHOT_DIR` or `--dir`; `~/Pictures` is resolved with
   `xdg-user-dir PICTURES` when available, or an exported `XDG_PICTURES_DIR`)
2. Loads the clipboard with the image (and the text path too when CopyQ is
   running — see [Parity notes](#parity-notes))
3. Detects which AI CLI is running in the terminal that was focused when you
   pressed the hotkey (by walking its child processes under `/proc`) and
   types the format that CLI understands:

| CLI in focused terminal | Typed injection |
|---|---|
| Claude Code (`claude`, `claude-code`) | `[/path/to/shot.png] ` (bracketed) |
| GitHub Copilot CLI / aider / OpenCode | bare backslash-escaped path + space |
| Gemini CLI | `@` + backslash-escaped path + space |
| unknown | bracketed (historical default) |

claude + copilot/aider/opencode in the same terminal process tree (e.g. gnome-terminal / kitty / Windows Terminal tabs) -> escaped bare path, because the focused tab cannot be told apart and every supported CLI accepts the escaped path. Gemini CLI gets its `@path` form only when it is the only known CLI in the tree.

This is the same clipboard/typing contract as the macOS app, stated normatively in [`contract/ai-cli-targets.json`](../contract/ai-cli-targets.json).

## Install

First choose helpers for your desktop environment (DE: GNOME, KDE, sway, etc.)
and display system. X11 and Wayland are two systems Linux uses to display
windows. In a terminal, `echo "$XDG_SESSION_TYPE"` and
`echo "$XDG_CURRENT_DESKTOP"` can help identify your session.
The Wayland example below is for wlroots-based desktops such as sway and
hyprland, not every Wayland desktop.

Before installing, read [focus tracking](#parity-notes): X11, sway and hyprland
can identify the target window's process ID (PID). Other Wayland compositors
cannot query focus here and use the bracketed default, typing into whichever
window receives focus. Start with `--no-type` if that is unsuitable.

### Dependencies

Install Git for the clone route and the helpers for **one** matching session type.

| | X11 | Wayland |
|---|---|---|
| Capture | `maim` (or `scrot`) | `grim` + `slurp` |
| Clipboard | `xclip` | `wl-clipboard` (`wl-copy`) |
| Typed injection | `xdotool` | `wtype` (wlroots) or `ydotool` |
| Focused-window PID | `xdotool` | `swaymsg`/`hyprctl` + `jq` |
| Multi-format clipboard (optional) | CopyQ | CopyQ |

Debian/Ubuntu one-liners:

```bash
# X11
sudo apt install maim xclip xdotool
# Wayland (wlroots: sway, hyprland, ...)
sudo apt install grim slurp wl-clipboard wtype jq
```

### Install the script

```bash
git clone https://github.com/hivecommons/hotshot.git
cd hotshot/linux
./install.sh                 # ordinary install: ~/.local/bin/hotshot-capture
```

Choose **one** installer variant. Instead of the last command, GNOME users
can run `./install.sh --gnome-hotkey` to also bind Ctrl+Shift+PrintScreen.
For a custom destination, use `./install.sh --prefix DIR` instead.
The installer reports missing helpers for your session type, and records the
checkout's release into the installed copy (a checkout not exactly at a
release tag installs as `dev`) so `hotshot-capture --version` can report it —
see [Version and updates](#version-and-updates).
Uninstall from this checkout with `./install.sh --uninstall`.

## Hotkey binding

`install.sh` prints per-DE instructions. Examples:

- **GNOME**: `./install.sh --gnome-hotkey` (binds Ctrl+Shift+PrintScreen), or
  Settings > Keyboard > Custom Shortcuts
- **KDE**: System Settings > Shortcuts > Custom Shortcuts
- **sway**: `bindsym Ctrl+Shift+Print exec ~/.local/bin/hotshot-capture`
- **hyprland**: `bind = CTRL SHIFT, Print, exec, ~/.local/bin/hotshot-capture`
- **sxhkd**:

  ```
  ctrl + shift + Print
      ~/.local/bin/hotshot-capture
  ```

## Usage

```
hotshot-capture [--region|--full] [--no-type] [--dir DIR]
                [--version] [--check-update] [--update]
```

The version and update flags are described in
[Version and updates](#version-and-updates) below.

- `--region` (default): drag-select a region
- `--full`: capture the whole screen
- `--no-type`: skip the typed injection (clipboard + file only)
- `--dir DIR`: save screenshots to DIR (a relative path or leading `~` is resolved to an absolute path)

For a first capture, focus the terminal with your signed-in AI CLI, press the
bound hotkey, and select a harmless region. Confirm a PNG in the configured
folder and a path in the terminal input; press Enter when ready. With
`--no-type`, expect only the file and clipboard image. If capture fails, check
the installer's missing-helper report and the dependencies for your session;
if only typing fails, read [focus tracking](#parity-notes) and [Logging](#logging).

When `notify-send` is installed, every capture run also posts a desktop
notification under the `hotshot` title: `"Screenshot captured (CLI: …)"` on a
clean run, or `"Screenshot saved, but typing or the clipboard failed (CLI: …);
see the hotshot log"` when an `injection.*` or `clipboard.*` warning was logged
(see [Logging](#logging) for the log's location). Fatal failures that stop the
run early are also shown as a desktop notification.

## Version and updates

The script has no menu, so showing the version and updating are commands:

```bash
hotshot-capture --version        # prints the installed version, e.g. "hotshot 0.3.1"
hotshot-capture --check-update   # says whether a newer release is published
hotshot-capture --update         # updates to the newest release when one is newer
```

- `linux/install.sh` records the release it installs, so `--version` can
  report it. A copy with no recorded version — a git checkout, or one
  installed from a checkout that is not exactly at a release tag — prints
  `hotshot dev`.
- `--check-update` looks only when you run it: one short anonymous HTTPS
  request to this project's releases (five seconds by default; override the
  ceiling with `HOTSHOT_UPDATE_TIMEOUT`), sending nothing about you.
- `--update` does nothing when the installed copy is already current, and
  never moves backwards: a development copy, or one ahead of the latest
  release, is left alone. To move a development copy to a release, install
  one with `linux/install.sh` from a release tag.
- The update downloads only over HTTPS from this project's own releases,
  replaces the script where it is installed — the `--prefix` you installed
  with is kept — and never uses `sudo`: it only ever writes the file it is.
- Nothing touches the installed script until the downloaded one has been
  checked: the staged copy must parse, run, and report exactly the release
  asked for. After it is installed, the installed copy is verified the same
  way, and the previous copy is put back if that check fails. The
  replacement is a rename within the install directory (the new bytes are
  written to a temporary file beside the installed script and moved over
  it), so a kill or power loss during the replacement cannot leave a
  partial script at the install path. The put-back after a failed
  verification is still an in-place copy.
- Pressing the capture hotkey never contacts the network and never waits
  for an update: the capture path makes no request at all.

## Parity notes

- **Clipboard**: MIME identifies a clipboard data format, such as `image/png`.
  X11/Wayland clipboards have a single owner and `xclip` /
  `wl-copy` serve one MIME target per invocation, so by default the clipboard
  carries the **image only** (paste with Ctrl-V in Claude Code or GUI apps);
  the typed injection delivers the path. If [CopyQ](https://hluk.github.io/CopyQ/)
  is running, hotshot puts `image/png`, the `text/plain` path, and a percent-encoded
  `text/uri-list` file URL on a single clipboard entry, matching macOS.
- **Focus tracking**: instead of a menu-bar app that remembers your last
  terminal, the Linux port captures the focused window at hotkey press time —
  press the hotkey while your terminal is focused, then select the region.
  On X11, if that window cannot be brought back to the front afterwards,
  nothing is typed (`injection.focus_lost`); the screenshot is still saved
  and on the clipboard. On Wayland, focused-window PID detection is implemented for sway and
  hyprland, and the same check applies there: if a different window has
  focus once the capture finishes, nothing is typed (`injection.focus_lost`).
  On other compositors there is no focus query, so CLI detection falls back
  to the bracketed default (Claude-compatible) and the path is typed into
  the window the compositor returns focus to.
- **No file watcher**: the hotkey performs capture + inject in one step, so
  there is nothing to watch. Your DE's native screenshot shortcuts are
  unaffected.

## Logging

Diagnostics go to `stderr` as stable event names and severities (e.g.
`hotshot [WARN] injection.control_chars_refused`) and normally omit the
screenshot directory, filenames, and other local values — matching the macOS
app. Every run also logs two INFO events — `terminal.cli_detected` (the
detected CLI, so the chosen path format leaves a greppable line) and
`injection.typed` (a typed injection was attempted). `terminal.cli_detected`
is the one informational event the macOS app also emits; `injection.typed` is
the Linux and Windows attempt event and has no macOS counterpart — the macOS
app logs `injection.iterm2` for iTerm2 typing, `injection.ctrl_v` for the
Ctrl-V paste, and no attempt event when typing into any other terminal.
Because the documented primary launch mode is a global
hotkey, which gives the process no terminal, every diagnostic and fatal line
is also mirrored to a size-capped per-user log at
`${XDG_STATE_HOME:-$HOME/.local/state}/hotshot/capture.log`
(override the location with `HOTSHOT_LOG_FILE` and the cap with
`HOTSHOT_LOG_MAX_BYTES`, which must be a positive integer byte count — a
non-numeric value is warned about and falls back to the 65536 default, and
leading zeros are read as decimal, so `080` caps the log at 80 bytes), so a
failed capture can still be diagnosed after the
fact. Set `HOTSHOT_VERBOSE_LOGGING=1` before running `hotshot-capture.sh` to
include the redacted values for local debugging. This stays local only; no
telemetry is sent anywhere.
