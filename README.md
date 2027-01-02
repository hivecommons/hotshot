# hotshot

Take a screenshot, and it lands in your terminal. That's it.

**hotshot** is a tiny app that watches for new screenshots and automatically injects them into whichever terminal session you were last using. Built for AI coding assistants like [Claude Code](https://claude.ai/code), GitHub Copilot CLI, aider, OpenCode, and Gemini CLI that accept image paths as input.

If you're like me, you use screenshots constantly to debug your work — a broken UI, a weird error message, a dashboard that doesn't look right. Normally you'd screenshot it, find the file, copy the path, switch to your terminal, paste it in. **hotshot** skips all of that — just take a screenshot the way you always do and it lands in your terminal.

## Platforms

| Platform | Form | Trigger | Install | Docs |
|---|---|---|---|---|
| **macOS** | Menu bar app (Swift, zero deps) | Native ⌘⇧3/4/5 + ⌃⌘⇧3/4 shortcuts (file/clipboard watcher) | [below](#install) | this page |
| **Linux** | Shell script (X11 & Wayland) | Hotkey you bind in your DE (e.g. Ctrl+Shift+Print) | `linux/install.sh` | [linux/README.md](linux/README.md) |
| **Windows** | PowerShell script (+ optional AutoHotkey v2) | Global hotkey (default Ctrl+Alt+H) → Snipping overlay | `windows\install.ps1` | [windows/README.md](windows/README.md) |

Choose your platform's install guide above. A **CLI** is the command-line
coding assistant running in your terminal; install and sign in to it first.

<details>
<summary>Advanced reference: cross-platform clipboard and process-detection contract</summary>

All platforms honor the same contract (tty means terminal session; process-tree
checks look for the CLI running inside that terminal). The normative statement
lives in [`contract/ai-cli-targets.json`](contract/ai-cli-targets.json) —
recognized names, the typed-text form per CLI kind, and the multi-CLI
tie-break — with golden process-tree fixtures in
[`contract/ai-cli-fixtures.json`](contract/ai-cli-fixtures.json) that the
Swift, Linux and Pester suites all replay, and the typing/refusal rules
(which path each CLI kind accepts, how it is escaped or quoted, and which
characters cause a refusal) pinned the same way in
[`contract/typed-text-fixtures.json`](contract/typed-text-fixtures.json);
this table is only a summary of it.

| | macOS | Linux | Windows |
|---|---|---|---|
| PNG saved to a known folder | ✅ | ✅ | ✅ |
| Clipboard: image | ✅ | ✅ | ✅ |
| Clipboard: plain-text path | ✅ | with CopyQ (single-owner clipboard otherwise) | ✅ |
| Clipboard: file URL / drop list | ✅ file URL | with CopyQ | ✅ file drop list |
| CLI detection (focused terminal's processes) | `ps -t <tty>` | `/proc` descendants | Win32_Process tree |
| Claude Code (`claude`, `claude-code`) → typed `[path] ` | ✅ | ✅ | ✅ |
| Copilot CLI / aider / OpenCode → bare escaped path | ✅ backslash-escaped | ✅ backslash-escaped | double-quoted if it contains spaces or shell metacharacters; refused if it contains `"`, `$` or `` ` `` |
| Gemini CLI → `@` + escaped path | ✅ backslash-escaped | ✅ backslash-escaped | `@"path"` (always double-quoted, no escaping); refused if it contains `"` |
| Unknown CLI → bracketed default | ✅ | ✅ | ✅ |

</details>

The rest of this page documents the **macOS** app.

## What it looks like

**File mode (default, ⌘⇧3 / ⌘⇧4 / ⌘⇧5):**
1. You're working in Claude Code (or any AI CLI) in your terminal
2. You switch to a browser and spot a bug
3. Take a screenshot the way you always do
4. hotshot detects the new file and injects the path into your terminal session
5. Review the pasted path and press Return to submit it; **Auto-press Return is off by default**

**Clipboard mode (⌃⌘⇧3 / ⌃⌘⇧4):**
1. Take a screenshot to clipboard (Control-Command-Shift instead of Command-Shift)
2. hotshot saves a PNG copy in your screenshot folder, then sends Ctrl-V to your terminal
3. Whether your assistant receives image data or a path depends on the CLI and paste method; review the input and submit it when ready

Clipboard mode can help with remote sessions (tmux, zellij, OpenShell) when
image clipboard data is shared. A local file path alone will not make the
image available on a remote machine. The saved PNG remains on your Mac.

No dragging files around. No copy-pasting paths. No "here let me find where that screenshot went."

## Install

Requires macOS 13+. The download needs nothing else; building from source by hand also needs Swift (comes with Xcode or Xcode Command Line Tools). The Homebrew formula builds from source too, but it requires a full Xcode 15+ install; the Command Line Tools alone are not enough for it.

### Homebrew (recommended)

```bash
brew install hivecommons/hive/hotshot
```

The formula lives in the [`hivecommons/homebrew-hive`](https://github.com/hivecommons/homebrew-hive) tap and builds the tagged release from source on your machine. It installs the `hotshot` command only; for a double-clickable app see [Download the app](#download-the-app) or [Build as an app bundle](#build-as-an-app-bundle-optional). Upgrade later from the menu (see [Updating](#updating)) or with `brew upgrade hotshot`.

### Download the app

From v0.4.0 each [release](https://github.com/hivecommons/hotshot/releases/latest) carries a ready-made `Hotshot.app` — one universal build that runs on both Apple silicon and Intel Macs — so installing or updating it is a download instead of a build (releases before v0.4.0 carry no app; build those from source):

1. Download `hotshot-X.Y.Z-macos.zip` from the release page and unzip it (double-click, or `unzip hotshot-X.Y.Z-macos.zip`).
2. Verify the download against the checksum published beside it:
   ```bash
   shasum -a 256 -c hotshot-X.Y.Z-macos.zip.sha256
   ```
3. Drag `Hotshot.app` to `/Applications` (or wherever you want it) and open it.

The download is **not signed**: hotshot has no Apple Developer signing identity yet, so the first time you open it macOS blocks it with a message that it "cannot verify the developer". To open it anyway, go to System Settings > Privacy & Security, scroll down, and click **Open Anyway** (on older macOS, control-click `Hotshot.app` and choose **Open**). Grant Accessibility as in [First-time setup](#first-time-setup) afterwards. The release notes carry the same note on every release that ships an unsigned app.

### From source

Releases are tagged with `v`-prefixed semantic versions; see the [latest release](https://github.com/hivecommons/hotshot/releases/latest) (first release: [v0.1.0](https://github.com/hivecommons/hotshot/releases/tag/v0.1.0)) and the [CHANGELOG](CHANGELOG.md). Check out a release tag to build that version — the command below checks out the newest one, so it does not need bumping per release:

```bash
git clone https://github.com/hivecommons/hotshot.git
cd hotshot
git checkout "$(git tag --list 'v*' --sort=-v:refname | head -1)"
bash scripts/build.sh
sudo cp .build/release/hotshot /usr/local/bin/
```

`scripts/build.sh` is a release build with the `git describe` version stamped into the binary, so the launch diagnostic names the build (`version dev` means a plain `swift build -c release`, which stamps nothing). Tags older than the first release that carries `scripts/build.sh` (v0.2.2 and earlier) do not have the script: on those, build with `swift build -c release` instead.

### Run it

Either way, just run it:

```bash
hotshot
```

A small camera icon appears in your menu bar — that's hotshot running. It stays out of your way until you need it.

> Tip: Run `hotshot &` to background it so it doesn't hold your terminal.

### Build as an app bundle (optional)

To get a double-clickable `Hotshot.app` (menu-bar only, no Dock icon) instead of a bare binary, run the bundle script from the repository root on macOS:

```bash
scripts/bundle.sh              # builds a release binary and creates ./Hotshot.app
scripts/bundle.sh --install    # also stops any running hotshot, copies the app to /Applications and launches it
scripts/bundle.sh --universal  # builds one binary for both Apple silicon and Intel (what the release download uses)
```

The script runs a release build via `scripts/build.sh`, so the same requirements as above apply.

To go back to an earlier build after a bad update, see [runbooks/release-rollback.md](runbooks/release-rollback.md).

### Updating

The bottom of the menu shows the version you are running, for example **Hotshot v0.3.1**. When a newer release is out, **Update to vX.Y.Z…** appears above it. Click it, read what will happen, and confirm. Nothing is downloaded or installed before that.

What happens next depends on how you installed hotshot:

| Installed as | What the update does |
|---|---|
| Homebrew | Runs `brew update`, then `brew upgrade` for hotshot only, and restarts it. A new release can take a while to reach Homebrew; until then hotshot says so and changes nothing. |
| `Hotshot.app` in an Applications folder | Downloads the release's ready-made app ([#544](https://github.com/hivecommons/hotshot/issues/544)), checks its SHA-256 checksum (and its signature, once releases carry one), replaces the app and restarts it — no build needed. A release without a ready-made app, or one whose download does not check out, falls back to downloading the source and building it on your Mac, which takes a few minutes and needs Apple's command line developer tools (`xcode-select --install`). |
| Anything else, such as a copy in `/usr/local/bin` | Shows the steps and offers to open the release page. hotshot never asks for administrator rights. |

The version you have stays in place until the new one has started, and comes back if the new one does not start. The menu shows progress. If an update fails, hotshot says why, and the full output is in `~/Library/Logs/Hotshot/update.log`.

After an app update, macOS may treat hotshot as a new app. If screenshots stop reaching your terminal, open System Settings > Privacy & Security > Accessibility, remove Hotshot from the list and add it again.

hotshot looks for a new release when it starts and at most once a day. It asks GitHub for the project's latest release and sends nothing about you or your screenshots. Turn off **Check for updates** in the menu to stop it. A development build (`Hotshot dev`) never checks.

### First-time setup

macOS will ask for Accessibility permission the first time — this lets hotshot type the path into your terminal. Grant it in System Settings > Privacy & Security. You only have to do this once.

For a first check, start your coding assistant in a supported terminal and click
that terminal once so hotshot knows its target. Capture a harmless test image.
Expect a saved PNG and an image or path in the terminal input; review it before
pressing Return. If nothing arrives, check the camera icon and Accessibility
permission, then follow [injection failure recovery](runbooks/injection-failure.md).
Accessibility allows hotshot to control keyboard input, so enable it only for a
build you trust.

## How it works

hotshot remembers which terminal you last clicked on. It supports two injection modes:

**File mode** (on by default):
1. macOS saves the screenshot to your configured folder (Desktop, Downloads, etc.)
2. hotshot detects the new file within a couple of seconds
3. Detects which CLI is running in the target terminal session (via its tty) and injects the matching format — `[bracketed]` for Claude Code, a bare shell-escaped path for GitHub Copilot CLI/aider/OpenCode, `@path` for Gemini CLI — and also loads the clipboard with the image + file URL + plain-text path so you can ⌘V it anywhere

File mode picks up any capture format `com.apple.screencapture type` can produce, plus `webp` — see [the FAQ](#faq) for the full list.

**Clipboard mode** (on by default):
1. You take a screenshot to clipboard with ⌃⌘⇧3 or ⌃⌘⇧4
2. hotshot detects the new image on the clipboard, saves it to your screenshot folder as `hotshot-YYYYMMDD-HHMMSS-mmm.png` (a `-N` suffix is added if that name is already taken), and rewrites the clipboard with the image **plus** the file's plain-text path and file URL
3. Sends Ctrl-V to your last active terminal — Claude Code reads the image data; CLIs like GitHub Copilot CLI get the file path when you paste as text (⌘V)

Both modes bring the terminal back to the front automatically. No servers, no browser extensions.

## Configuring

Click the camera icon in your menu bar. Everything is configurable:

| Option | Default | What it does |
|--------|---------|--------------|
| **Auto-focus terminal** | On | With iTerm2, Off writes the text without changing focus; every other terminal (and Ctrl-V clipboard injection) is always brought forward first because System Events keystrokes require the target to be frontmost |
| **Auto-press Return** | Off | Sends Enter after the path (so your CLI processes it immediately) |
| **Show notifications** | Off | Desktop notification after each capture |
| **Auto-inject new screenshots (file)** | On | Watches your screenshot folder for new files and auto-injects the path |
| **Auto-inject from clipboard (⌃⌘⇧3/4)** | On | Watches clipboard for new images and sends Ctrl-V to your terminal |
| **Check for updates** | On | Looks for a newer release at most once a day; see [Updating](#updating) |
| **Inject last screenshot** | — | Menu action: injects the most recent screenshot file path |
| **Inject clipboard image** | — | Menu action: sends Ctrl-V to paste current clipboard image |
| **Change screenshot folder** | Your macOS default | Pick any folder — opens a standard folder picker |
| **Use macOS default folder** | — | Menu action, shown only while a custom folder is set: reverts to the macOS screenshot location |
| **Update to vX.Y.Z** | — | Menu action, shown only while a newer release is available: updates and restarts hotshot |

Overriding the folder only changes where hotshot saves and watches; ⌘⇧3/4 files still go to the macOS location unless you change that too (System Settings › Screenshot app › Options › Save to, or `defaults write com.apple.screencapture location`).

## Works with these terminals

- **iTerm2** (recommended — uses native AppleScript for reliable injection)
- Terminal.app
- Kitty
- Alacritty
- Warp
- Ghostty

## Works with these AI assistants

Any CLI tool that accepts image file paths as input:

- [Claude Code](https://claude.ai/code)
- [GitHub Copilot CLI](https://github.com/github/copilot-cli)
- [aider](https://aider.chat)
- [OpenCode](https://github.com/anomalyco/opencode)
- [Gemini CLI](https://github.com/google-gemini/gemini-cli)
- Any tool where you can paste a file path and it reads the image

## FAQ

**Does it conflict with the Mac's built-in screenshot shortcuts?**
No — it works *with* them. Your normal ⌘⇧3/4/5 shortcuts work exactly as before (file mode). And ⌃⌘⇧3/4 clipboard shortcuts work with clipboard mode. hotshot watches for the results and injects automatically.

**I took a screenshot and nothing appeared in my terminal.**
Make sure hotshot is running (look for the camera icon in your menu bar). Also make sure you've clicked on a terminal window at least once since launching hotshot — it needs to know which terminal to target. If it still doesn't work, follow [runbooks/injection-failure.md](runbooks/injection-failure.md), which maps hotshot's diagnostic events to causes.

**Where do the screenshots go?**
By default, wherever your Mac saves screenshots (usually Desktop or Downloads). hotshot reads your macOS screenshot location setting automatically. You can override it from the menu bar > "Change screenshot folder..."

**Which image formats does file mode pick up?**
`png`, `jpg`/`jpeg`, `tiff`, `bmp`, `gif` and `heic` — every format `com.apple.screencapture type` can produce — plus `webp`. Watch mode and the **Inject last screenshot** menu action inject a new file only when its extension is in that list, so whichever of those values you set `defaults write com.apple.screencapture type` to, your captures land in the terminal; files in any other format are left alone. Clipboard mode always saves its own capture as a PNG. The list mirrors `SCREENSHOT_EXTENSIONS` in `Sources/HotshotCore/ScreenshotFiles.swift`, and a drift test keeps this answer in step with that constant.

**I downloaded an image into my screenshot folder and it was not injected.**
That's on purpose. Watch mode only injects screenshots you took: files written by a browser, Mail, Messages or AirDrop carry macOS's quarantine attribute (`com.apple.quarantine`), which screen captures never do, so hotshot skips them rather than typing an image you didn't capture into your AI session. The "Inject last screenshot" menu action skips quarantined files too, so if you really want that image, paste or type its path into your AI CLI yourself.

**What format is the path injected in?**
hotshot inspects the processes on the target terminal session's tty (iTerm2 and Terminal.app) and picks the format that CLI understands: Claude Code gets `[/path/to/screenshot.png]`, while GitHub Copilot CLI, aider, and OpenCode get a bare backslash-escaped path (what Finder drag-and-drop inserts), and Gemini CLI gets the same path prefixed with `@` (`@/path/to/screenshot.png`, its file-reference syntax). On Windows Gemini CLI gets the double-quoted form instead (`@"C:\path\to\screenshot.png"`), since it does no backslash unescaping there. When two different known CLIs are running on the same terminal (a multi-tab terminal whose focused tab can't be told apart), every platform types the bare escaped path, the one form all of them accept. If the CLI can't be determined, the historical bracketed format is used. The clipboard simultaneously carries the PNG image, a file URL, and the escaped plain-text path, so pasting (⌘V, or Ctrl-V in Claude Code) works everywhere.

**Does it work over SSH / remote sessions?**
Clipboard mode works with remote sessions (tmux, zellij, OpenShell) as long as the clipboard is shared between your Mac and the remote terminal. For sessions without shared clipboard, check out [clipssh](https://github.com/samuellawrentz/clipssh) or [clipaste](https://github.com/hqhq1025/clipaste).

**Can I use it with VS Code's integrated terminal?**
Not yet — VS Code's terminal isn't a standalone app. For VS Code, try [vscode-terminal-image-paste](https://github.com/cybersader/vscode-terminal-image-paste).

**What does hotshot log, and where does it go?**
Diagnostics stay local (Console.app on macOS; `stderr` plus a size-capped local `capture.log` on Linux and Windows, never sent anywhere) and normally omit screenshot directory paths, filenames, generated AppleScript, clipboard contents, and terminal names/bundle ids — just stable event names (the closed `DiagnosticEvent` set in `Sources/HotshotCore/Diagnostics.swift`) and severities, e.g. `Hotshot [WARN] injection.control_chars_refused`. The Linux/Windows log mirror exists because a hotkey-launched capture has no terminal to read `stderr` from; see the platform READMEs for its location. Set `HOTSHOT_VERBOSE_LOGGING=1` before launching hotshot (or the Linux/Windows capture scripts) to include the redacted values for local debugging.

**Does hotshot connect to the internet?**
The macOS app makes one kind of request by itself: at most once a day it asks GitHub which hotshot release is the latest. Turn off **Check for updates** to stop that. An update you start from the menu also downloads from GitHub (and, for a Homebrew install, from wherever Homebrew does). Your screenshots are never sent anywhere. The Linux and Windows scripts make no requests on their own either; their `--check-update`/`--update` (Linux) and `-CheckUpdate`/`-Update` (Windows) commands ask GitHub which release is the latest, and download it, only when you run them — the capture hotkey contacts nothing.

## Technical details

A small Swift package (`HotshotCore` for pure logic, `HotshotApp` for the watchers and terminal injection, and the `hotshot` executable target), compiled to a native macOS binary. Zero dependencies — no frameworks, no packages, no runtime requirements. Just Apple's built-in APIs:

- `DispatchSource` file system watcher for auto-detecting new screenshots
- `NSPasteboard` polling for clipboard image detection
- `NSWorkspace` notifications to track terminal focus
- `NSAppleScript` to inject paths and keystrokes into terminal sessions
- `UserDefaults` to persist your preferences
- `URLSession` to look for a newer release

## Contributing & community

- **Contribute:** [CONTRIBUTING.md](CONTRIBUTING.md) covers setup, the checks CI runs on each platform, coverage floors and DCO sign-off.
- **Where it's heading:** [ROADMAP.md](ROADMAP.md) lists near-term work: package distribution, cross-platform parity, and more terminal and AI CLI targets.
- **Report a problem or ask for support:** open a [bug report](https://github.com/hivecommons/hotshot/issues/new?template=bug_report.yml), a [terminal or AI CLI support request](https://github.com/hivecommons/hotshot/issues/new?template=target_request.yml), or a [feature request](https://github.com/hivecommons/hotshot/issues/new?template=feature_request.yml).
- **Security:** please don't file vulnerabilities as public issues. Follow [SECURITY.md](SECURITY.md).
- **Chat:** ask setup and contributor questions in the [Hive Commons Discord](https://hivecommons.dev/discord), or watch the hive live on [Twitch](https://www.twitch.tv/hivecommons). To talk to the maintainers live, join the biweekly [Hive Commons community meeting](https://docs.hivecommons.dev/docs/community/meetings).
- **Code of Conduct:** hotshot follows the [Hive Commons Code of Conduct](https://github.com/hivecommons/.github/blob/main/CODE_OF_CONDUCT.md).

## License

Apache-2.0 — see [LICENSE](LICENSE).
