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
- Tagged releases (v0.1.0, v0.2.0, v0.2.1) and a Homebrew install path via the
  `hivecommons/homebrew-hive` tap (`brew install hivecommons/hive/hotshot`).

## Near term

1. **Package distribution:** extend first-class install paths beyond Homebrew
   on macOS. The next channel is **winget**: the Windows ZIP release asset
   and manifest tooling live in [`packaging/`](packaging/), with the release
   procedure tracked in [`packaging/README.md`](packaging/README.md); what
   remains is publishing the asset on a release and submitting the manifest
   to [microsoft/winget-pkgs](https://github.com/microsoft/winget-pkgs)
   (maintainer steps). Distro packages for Linux remain a follow-on
   candidate.
2. **Cross-platform parity (consistent behavior):** keep Linux Wayland/X11
   (Linux display systems) and Windows behavior aligned
   with macOS for clipboard modes, typed injection, warning paths, and safe
   fallback when helper tools are missing, such as keeping the saved image
   available even when typed injection cannot complete.
3. **More terminal and agent targets:** expand detection and examples for
   terminals and AI CLIs as the ecosystem changes, while keeping unknown targets
   on safe, explicit fallback behavior.

## Non-goals for now

- Full screen recording, GIF capture, or video editing workflows.
- Remote desktop or SSH session discovery beyond terminal/tmux-oriented flows.
- Cloud storage or hosted screenshot processing; Hotshot should remain local by
  default.
