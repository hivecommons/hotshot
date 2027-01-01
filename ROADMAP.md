# Hotshot Roadmap

Hotshot is a small cross-platform bridge from screenshots to AI terminals. This
roadmap records the near-term direction so contributors can align work across
the macOS app, Linux script, and Windows helper.

## Recently shipped

- macOS, Linux, and Windows screenshot-to-terminal flows with CLI-aware text
  injection for Claude Code, GitHub Copilot CLI, aider, opencode, and Gemini
  CLI (its `@path` file-reference form, added in v0.2.0).
- Clipboard enrichment with image data, file URLs, and shell-escaped text paths.
- Isolated Linux and Windows tests (with external tools replaced by test doubles) plus extracted `HotshotCore` helpers for
  shared macOS decision logic.
- Tagged releases (v0.1.0, v0.2.0, v0.2.1, v0.2.2, v0.3.0, v0.3.1) and a Homebrew install path
  via the `hivecommons/homebrew-hive` tap (`brew install hivecommons/hive/hotshot`).
- A per-user Windows MSI attached to releases from v0.3.0, and release automation that
  tags and publishes from the CHANGELOG.

- The macOS menu shows the running version and offers an update when a newer
  release is out (#541).
- Linux and Windows installs can report their version, check for a newer
  release, and update in place with `hotshot-capture --version` /
  `--check-update` / `--update` on Linux and `hotshot-capture.ps1 -Version` /
  `-CheckUpdate` / `-Update` on Windows (#542, #543).
- Each release publishes a ready-made universal `Hotshot.app` for Apple silicon
  and Intel Macs as `hotshot-X.Y.Z-macos.zip`, with a SHA-256 checksum, so
  installing or updating the app does not require a build (#544).

## Near term

1. **Package distribution:** keep the current install paths working — Homebrew
   and the ready-made app archive on macOS, the MSI and script on Windows, the
   script on Linux — and add another only in response to recorded demand. A
   Windows winget package is not planned: #422 was closed as not supported, and
   the manifest submission
   ([microsoft/winget-pkgs#517331](https://github.com/microsoft/winget-pkgs/pull/517331))
   is unmerged. The per-user MSI shipped in v0.3.0 and `windows/install.ps1`
   remain the Windows install paths. Linux distro packages (`.deb`, `.rpm`,
   AUR and similar) are not planned either: none has been requested, so
   `linux/install.sh` remains the Linux install path until a
   [feature request](https://github.com/hivecommons/hotshot/issues/new?template=feature_request.yml)
   records a need for one.
2. **Cross-platform parity (consistent behavior):** keep Linux Wayland/X11
   (Linux display systems) and Windows behavior aligned
   with macOS for clipboard modes, typed injection, warning paths, and safe
   fallback when helper tools are missing, such as keeping the saved image
   available even when typed injection cannot complete.
3. **More terminal and agent targets:** expand detection and examples for
   terminals and AI CLIs in response to recorded demand — each addition starts
   as a [terminal or AI CLI support request](https://github.com/hivecommons/hotshot/issues/new?template=target_request.yml)
   rather than a pre-picked list of next targets — while keeping unknown targets
   on safe, explicit fallback behavior.

## Non-goals for now

- Full screen recording, GIF capture, or video editing workflows.
- Remote desktop or SSH session discovery beyond terminal/tmux-oriented flows.
- Cloud storage or hosted screenshot processing; Hotshot should remain local by
  default.
