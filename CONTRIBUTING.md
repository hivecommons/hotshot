# Contributing to hotshot

Thanks for helping improve hotshot. This repository contains the macOS menu-bar app plus Linux and Windows helper scripts, so please keep platform-specific behavior aligned with the contract documented in the README.

## Finding something to work on

- Issues labelled [`good first issue`](https://github.com/hivecommons/hotshot/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) are scoped for a first PR; [`help wanted`](https://github.com/hivecommons/hotshot/issues?q=is%3Aissue+is%3Aopen+label%3A%22help+wanted%22) issues are open to anyone.
- Support for another terminal or AI CLI starts with a [terminal or AI CLI support request](https://github.com/hivecommons/hotshot/issues/new?template=target_request.yml); [ROADMAP.md](ROADMAP.md) lists the near-term direction.
- Not sure where to start, or want to check an approach before writing code? Ask in the [Hive Commons Discord](https://hivecommons.dev/discord) or bring it to the biweekly [Hive Commons community meeting](https://docs.hivecommons.dev/docs/community/meetings).

## Development setup

Clone the repository and work on a branch:

```sh
git clone https://github.com/hivecommons/hotshot.git
cd hotshot
git checkout -b your-branch-name
```

Requirements by platform:

- macOS: Xcode or Xcode Command Line Tools with Swift 5.9 or newer.
- Linux: Bash plus the optional runtime tools listed in `linux/README.md` for manual testing.
- Windows: PowerShell 5+ for the capture scripts; AutoHotkey v2 is optional.

## Build, test, and lint

Run the checks that apply to your change before opening a PR:

```sh
swift test --enable-code-coverage
bash scripts/shell-coverage.sh
shellcheck -S warning linux/hotshot-capture.sh linux/install.sh linux/tests/hotshot-capture.test.sh linux/tests/install.test.sh scripts/bundle.sh scripts/tests/bundle.test.sh scripts/build.sh scripts/tests/build.test.sh scripts/shell-coverage.sh scripts/smoke.sh scripts/tests/smoke.test.sh scripts/runbook-events.sh scripts/tests/runbook-events.test.sh scripts/changelog-tags.sh scripts/tests/changelog-tags.test.sh scripts/release.sh scripts/tests/release.test.sh scripts/release-macos.sh scripts/tests/release-macos.test.sh
pwsh -NoProfile -Command "Install-Module PSScriptAnalyzer -Force -Scope CurrentUser; Invoke-ScriptAnalyzer -Path windows -Recurse -Severity Error; Invoke-ScriptAnalyzer -Path packaging -Recurse -Severity Error"
pwsh -NoProfile -Command "Install-Module Pester -Force -Scope CurrentUser; Invoke-Pester -Path windows/tests -CI"
```

CI (`.github/workflows/ci.yml`) runs the same checks and additionally enforces coverage floors, so a change that passes its tests can still fail CI if it adds untested lines:

- Swift: `HotshotCore` must stay at or above 99% line coverage and `HotshotApp` at or above 98% (the `floors` dict in the *Swift build* job). Read the per-file figures from `llvm-cov report` as the CI job does, or from the `.profdata` that `swift test --enable-code-coverage` writes under `swift build --show-bin-path`/codecov.
- Shell: `scripts/shell-coverage.sh` runs `linux/tests/hotshot-capture.test.sh`, `linux/tests/install.test.sh`, `scripts/tests/bundle.test.sh`, `scripts/tests/build.test.sh`, `scripts/tests/smoke.test.sh`, `scripts/tests/runbook-events.test.sh`, `scripts/tests/changelog-tags.test.sh`, `scripts/tests/release.test.sh` and `scripts/tests/release-macos.test.sh` under xtrace and requires 95% line coverage of `linux/hotshot-capture.sh`, `linux/install.sh`, `scripts/bundle.sh`, `scripts/build.sh`, `scripts/smoke.sh`, `scripts/runbook-events.sh`, `scripts/changelog-tags.sh`, `scripts/release.sh` and `scripts/release-macos.sh`. Each suite can still be run on its own with `bash <suite>`; override a floor while iterating with `HOTSHOT_FLOOR_CAPTURE`, `HOTSHOT_FLOOR_INSTALL`, `HOTSHOT_FLOOR_BUNDLE`, `HOTSHOT_FLOOR_BUILD`, `HOTSHOT_FLOOR_SMOKE`, `HOTSHOT_FLOOR_RUNBOOK_EVENTS`, `HOTSHOT_FLOOR_CHANGELOG_TAGS`, `HOTSHOT_FLOOR_RELEASE` or `HOTSHOT_FLOOR_RELEASE_MACOS`. It also fails when any `*.sh` in the repo is missing from its `SUITES`/`GATED` lists or from the `shellcheck` line in `.github/workflows/ci.yml`, so a new script cannot ship unlinted or unmeasured: register a `*.test.sh` in `SUITES` or any other script in `GATED` (with a floor), and add it to the `shellcheck` line either way. That check reads the `shellcheck` step text-level, so the step must stay a single explicit-list `run: shellcheck …` line; rewriting it (for example to `git ls-files -z '*.sh' | xargs -0 shellcheck`) means dropping the `unlinted` half of `ungated_scripts` in the same change.
- ShellCheck: CI installs a pinned release (`SHELLCHECK_VERSION` in the *ShellCheck* job), not the runner image's copy. Findings differ between releases, so if your local result disagrees with CI, compare `shellcheck --version` with the pin and install that [release](https://github.com/koalaman/shellcheck/releases). A PR that bumps the pin updates `SHELLCHECK_SHA256` with it and fixes what the new version reports.
- Runbooks: every backticked `category.event` name in `runbooks/*.md` must be emitted by `Sources/`, `linux/` or `windows/`, and every event a source emits must be named in a runbook; `bash scripts/runbook-events.sh` lists the orphans in both directions. Renaming a `DiagnosticEvent` (or a `log_event` / `Format-HotshotDiagnostic -Event` literal) means updating the runbook in the same change, and adding one means documenting it in the same change — the only escape is the script's `NON_EVENT_LITERALS` allowlist, which holds quoted dotted literals that are not events (CLI file names, macOS UTIs, SF Symbol names). The same script also requires every fatal `die "..."` / `Fail '...'` message in `linux/hotshot-capture.sh` and `windows/hotshot-capture.ps1`, and the fixed text of every `MsgBox "..."` popup in `*.ahk` (the AutoHotkey wrapper's only failure surface), to be quoted in a runbook (the text before the first `$` or spaced em dash; for AutoHotkey, the first quoted literal), since those exits log no event. A table row whose first cell is marked `Log line` quotes free-form log text — neither an event name nor a fatal message — and the script requires that text to appear in `Sources/`, `linux/` or `windows/` too, so a rename cannot leave a row that matches no line any build writes.
- Changelog: every `v`-prefixed release tag must have its `## [x.y.z] - <date>` section in `CHANGELOG.md`, both at `HEAD` and in the changelog as it was at the tagged commit — a release cut while its changes still sit under `[Unreleased]` fails the check; `bash scripts/changelog-tags.sh` prints an `ok`/`MISSING` line per tag per check (two lines per tag: working tree and tagged commit). The Linux capture tests job fetches tags for it (`fetch-tags: true`), and the release workflow runs it on the tag before building the MSI.
- PowerShell: the Pester job measures `windows/HotshotCapture.psm1` with an 86% command-coverage floor (`$floor` / `CodeCoverage.CoveragePercentTarget` in the *Pester* job). The job fails explicitly when the command figure (printed as `Covered N% / target%`) is under the floor, or more than 5 points above it, and does not use the line counters in `coverage-pester.xml`. `install.ps1` and `hotshot-capture.ps1` run in a child `pwsh`, so their suites exercise them without contributing to that figure.
- Windows packaging: the *Windows MSI packaging* job builds the per-user MSI with `packaging/winget/build.ps1` (needs the WiX toolset: `dotnet tool install --global wix --version 6.0.2`), installs it, asserts the Start Menu shortcut and its Ctrl+Alt+H hotkey, major-upgrades and uninstalls it, and generates the winget manifest with `packaging/winget/make-manifest.ps1` plus `winget validate` (there is no winget package to publish it to — see [packaging/winget/README.md](packaging/winget/README.md)). See that README for the local equivalents and the release flow.

The floors sit a few points under what `main` measures; when your PR lifts coverage, raise them in the same PR. All three gates enforce this: a floor more than 5 points under the measured figure fails the step with a `raise the floor in this PR` message, so a PR that lifts coverage must also bump the floor it outgrew.

Notes:

- The Linux test suites are hermetic and do not need a display server, capture tools, or a real gsettings; they do need `jq` on the host (the shared contract fixtures and the sway/hyprland focus stubs use it).
- `swift test` requires macOS because the app targets import AppKit; it runs the suites in `Tests/HotshotCoreTests` (pure decisions) and `Tests/HotshotAppTests` (the pasteboard/watcher/injector shells, the injection coordinator, the menu model and its `NSMenu` builder, and the target tracker in `Sources/HotshotApp`). `Tests/HotshotAppTests/MenuActionHandlerTests.swift` also reads `Sources/hotshot/main.swift` to check that every `MenuAction` selector has an `@objc` handler on the app delegate, since the executable target itself cannot be linked into the test bundle.
- The Pester suite (`windows/tests/hotshot-capture.tests.ps1`) exercises the Windows capture script logic — including the capture orchestration (clipboard wait loop, multi-format clipboard, typed-injection fallbacks) via injectable scriptblock collaborators, so no Snipping Tool, clipboard, or foreground window is needed — and runs on `windows-latest` in CI; it's independent of the PSScriptAnalyzer lint check above. `windows/tests/hotshot-capture.e2e.tests.ps1` runs the real `hotshot-capture.ps1` in a child `pwsh` against a recording stub of `HotshotCapture.psm1` to check the script's own wiring (parameter defaults, step order, failure exits); like `install.tests.ps1` it needs Windows because the script loads WinForms and `System.Drawing`. `windows/tests/hotshot-capture.winps.tests.ps1` re-runs the module, the entry script and the installer in a child `powershell.exe` (Windows PowerShell 5.1 — the host both the Start Menu shortcut and `hotshot.ahk` launch), so a pwsh-only construct cannot pass CI and break the installed product; it skips where `powershell.exe` is absent. `windows/tests/hotshot.ahk.tests.ps1` reads `windows/hotshot.ahk` statically and pins its launch contract — the `#Requires AutoHotkey v2.0` and `#SingleInstance Force` directives, the `A_ScriptDir` capture path (checked against the filename `install.ps1` copies, so the two cannot drift apart), the `powershell.exe -File` launch line and its double-quoted path, and the single Ctrl+Shift+PrintScreen hotkey — because AutoHotkey is not installed on the CI runner, the same approach `MenuActionHandlerTests.swift` takes for the macOS app delegate; it is plain file reads, so it runs on any host that runs Pester. `windows/tests/winget-validate.tests.ps1` takes the same static approach for the "Generate and validate the winget manifest" step of the Windows MSI packaging job: it reads `.github/workflows/ci.yml` and pins the step's retry contract — that the `winget validate` invocation sits in a bounded retry loop keyed on the WindowsApps alias launch failure (`Unrecognized command`, exit 0x8A150002), and that every other warning and error still fails the job — because no gate executes that workflow snippet directly.
- If you cannot run a platform-specific check locally, say so in the PR and describe the manual validation you did run.

## Runbooks

The [`runbooks/`](runbooks/) directory holds [injection-failure.md](runbooks/injection-failure.md) (triage for "nothing lands in the terminal"), [release-rollback.md](runbooks/release-rollback.md), and [postmortem-template.md](runbooks/postmortem-template.md) for regressions that reached users.

## App icon assets

The menu-bar app icon ships as three artifacts under `resources/`, and a change to the icon must keep all three in step:

- [`resources/icon.svg`](resources/icon.svg) — the source of truth: a 512×512 SVG drawing of the icon.
- [`resources/AppIcon.iconset/`](resources/AppIcon.iconset/) — the PNG renders of that SVG at the sizes macOS expects (`icon_16x16.png` through `icon_512x512.png`, plus `@2x` variants and a `icon_64x64.png` entry; ten files total). macOS matches on these filenames, so keep them unchanged.
- [`resources/AppIcon.icns`](resources/AppIcon.icns) — the prebuilt icon that `scripts/bundle.sh` copies into `Hotshot.app/Contents/Resources` (the `CFBundleIconFile` key in the generated `Info.plist` points at it). The bundle script does **not** rebuild it, so an edited SVG or iconset ships a stale icon unless the `.icns` is regenerated too.

To change the icon:

1. Edit `resources/icon.svg`.
2. Re-export every PNG in `resources/AppIcon.iconset/` from the edited SVG at its named size (any SVG rasterizer works — for example `rsvg-convert -w <size> -h <size>` or an Inkscape export — as long as the existing filenames and pixel dimensions are preserved).
3. Rebuild the `.icns` from the iconset (macOS only):

   ```sh
   iconutil -c icns resources/AppIcon.iconset -o resources/AppIcon.icns
   ```

4. Commit the SVG, the iconset PNGs and the `.icns` together in one change, so the three artifacts cannot drift apart.

`iconutil` ships with macOS, so Linux and Windows contributors cannot regenerate the `.icns` locally — say so in the PR and keep the SVG/iconset half of the change reviewable on its own. A rebuild also rewrites the `.icns` wholesale (the checked-in file carries Xcode asset-catalog metadata and PNG encodings `iconutil` will not reproduce byte-for-byte), so a full-file binary diff there is expected.

## Releases

The release trigger is the merge of a release-notes PR, not a calendar or a maintainer remembering to tag: move the entries under `[Unreleased]` in [CHANGELOG.md](CHANGELOG.md) into a new `## [X.Y.Z] - YYYY-MM-DD` section and update the compare links at the bottom of the file (the `[0.2.1]` section shows the shape). The same PR also appends the new version to the tagged-release list in the "Recently shipped" section of [ROADMAP.md](ROADMAP.md), so the list keeps naming the current release (the README's "From source" block checks out the newest tag and needs no bump). When that PR merges, [`.github/workflows/release.yml`](.github/workflows/release.yml) runs [`scripts/release.sh`](scripts/release.sh):

1. `cut` tags `vX.Y.Z` at the commit that introduced the section (fixes merged after the release-notes PR stay out of the release), pushes the tag — retrying through the Git Data API when GitHub refuses the App token's tag push over its workflows restriction, and failing with the by-hand recovery when both are refused — and publishes the GitHub Release with the section text as its notes. When it publishes a release, the workflow then calls [`release-windows.yml`](.github/workflows/release-windows.yml) with that tag to build and attach the Windows MSI, and [`release-macos.yml`](.github/workflows/release-macos.yml) to attach the ready-made Mac app (a tag pushed with the default `GITHUB_TOKEN` does not fire either workflow's own tag trigger). A tag that already exists without a release (an earlier run pushed it, then failed to publish) gets its release published on the next run. An existing release whose body is still the generated "What's Changed" notes (the MSI job's fallback created the release first) is repaired to the section text on the next run — on any published release carrying them, not only the newest; a curated body is kept.
2. `release-macos.yml` runs [`scripts/release-macos.sh`](scripts/release-macos.sh) on a macOS runner: it builds the universal `Hotshot.app` (one binary for Apple silicon and Intel) from the tagged commit with `scripts/bundle.sh --universal`, checks the built version and architectures against the tag, and attaches `hotshot-X.Y.Z-macos.zip` plus its SHA-256 checksum `hotshot-X.Y.Z-macos.zip.sha256` to the release (issue #544). The app is signed and notarized only when the `HOTSHOT_MACOS_SIGNING_*` and `HOTSHOT_NOTARY_*` secrets are set (the project has no Apple Developer signing identity yet); until then the script appends a plain not-signed note to the release notes, and the README's install section says what macOS shows.
3. `tap` pushes a `hotshot-vX.Y.Z` branch to the [hivecommons/homebrew-hive](https://github.com/hivecommons/homebrew-hive) tap that pins the new tag's tarball url and sha256 in `Formula/hotshot.rb`; the tap's `hotshot-bump.yml` workflow opens the bump PR for that branch, and the tap's own CI builds and audits the formula on it. It runs in its own job beside the MSI and macOS app builds, so a tap failure (a removed deploy key, a tarball not yet served) never costs the release its MSI or app zip; rerun the failed job once the cause is fixed.

Both steps are idempotent, so the workflow also runs after any other merge that touches `CHANGELOG.md`, and `workflow_dispatch` re-runs it on demand; the only write a re-run can do is `cut`'s generated-notes repair described above. `tap` needs a credential for the tap, since the hotshot `GITHUB_TOKEN` cannot write cross-repo. The workflow uses the `HOMEBREW_TAP_DEPLOY_KEY` secret: the private half of a write deploy key on the tap (titled `hotshot release tap bump` there), which can push the branch but not open the PR, so the tap opens it. The `HOMEBREW_TAP_TOKEN` secret is the optional alternative, a token that can push branches and open PRs on the tap; when it is set, `tap` opens the PR itself. With neither secret that step skips with a notice and the tap's weekly upstream check files its tracking issue as before. To finish a release by hand instead, run `bash scripts/release.sh cut` and `bash scripts/release.sh tap` with `HOTSHOT_TAP_TOKEN` set.

## Coding guidelines

- Preserve README behavior parity across macOS, Linux, and Windows when changing path injection or CLI detection; CLI names and the multi-CLI tie-break live in `contract/ai-cli-targets.json` with golden fixtures in `contract/ai-cli-fixtures.json`, and the typing/refusal rules are pinned in `contract/typed-text-fixtures.json` — all three fixtures files are replayed by every platform's test suite, and each suite also asserts its classifier recognises exactly the contract's `kinds` names, so a CLI name added to one platform's classifier without a contract edit fails that platform's CI (edit the spec and fixtures first). The self-update release-version rules are pinned the same way: which `tag_name` strings name a release (exactly `vX.Y.Z`) and how two versions compare live in `contract/version-fixtures.json`, replayed by every platform's suite, so a release tag one port's updater accepts and another's rejects fails that port's CI.
- Keep scripts dependency-light and fail with actionable messages when optional runtime tools are missing.
- Quote paths and escape text before handing it to shells, AppleScript, PowerShell, or terminal automation.
- Prefer small, focused PRs. Include tests when changing testable script logic.

## Pull requests

Every PR should include:

1. A short description of the user-visible change.
2. The checks you ran and their results.
3. Linked issues using `Fixes #123` when the PR resolves an issue.

This repository uses DCO sign-off. Commit with `git commit -s` so each commit contains a `Signed-off-by:` line.

Maintainers may ask for `/approve` and `/lgtm` labels before merging through the repository's Prow/Tide workflow. Bot-generated PRs still need human review before merge.
