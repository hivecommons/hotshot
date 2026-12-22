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
- Tagged releases (v0.1.0, v0.2.0, v0.2.1, v0.2.2) and a Homebrew install path via the
  `hivecommons/homebrew-hive` tap (`brew install hivecommons/hive/hotshot`).

## Near term

1. **Package distribution:** extend first-class install paths beyond Homebrew
   on macOS. The next channel is a Windows winget package, tracked in
   #422 (installer artifact, release pipeline, manifest submission, docs);
   Linux distro packages are the follow-on candidate after that.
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
