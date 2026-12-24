# Windows packaging (MSI + winget)

This directory is the source of truth for the Windows installer artifact and
the winget manifest behind the `HiveCommons.Hotshot` package ([#422]). The
MSI is what `windows/install.ps1` is for the clone route, in the shape winget
can drive: winget installs from manifests hosted in
[microsoft/winget-pkgs](https://github.com/microsoft/winget-pkgs), and a
manifest needs a downloadable installer at a stable URL — winget's ZIP
package type expects a portable `.exe` inside the archive, which the
PowerShell scripts are not, so the installer is a per-user MSI.

## Layout

- `hotshot.wxs` — WiX source for the per-user MSI. Installs
  `hotshot-capture.ps1`, `HotshotCapture.psm1` and `hotshot.ahk` to
  `%LOCALAPPDATA%\Hotshot` and creates the Start Menu shortcut with the
  global **Ctrl+Alt+H** hotkey, exactly like `install.ps1`. No elevation:
  the package scope is per-user. A `MajorUpgrade` makes any later version
  replace an older one in place.
- `build.ps1` — builds the MSI from `hotshot.wxs`
  (`build.ps1 -Version <major>.<minor>.<patch>`). Requires the WiX toolset:
  `dotnet tool install --global wix --version 6.0.2`.
- `make-manifest.ps1` — generates the three winget manifest YAML files
  (version / installer / defaultLocale) from a built MSI, reading the
  SHA-256, `ProductCode` and `UpgradeCode` out of the artifact so the
  manifest cannot drift from it. Validate the result with
  `winget validate --manifest <dir>`. An older winget — including the
  windows-latest runner's in-box client, which never self-updates — warns
  `The schema header URL does not match the expected pattern` on a manifest
  spec version newer than its newest embedded schema; the warning is a
  client artifact (the generated header matches what winget-pkgs manifests
  carry), and the CI validate step tolerates exactly that one.

## CI and the release flow

The **Windows MSI packaging** job in CI ([`.github/workflows/ci.yml`](../../.github/workflows/ci.yml))
builds the MSI on `windows-latest`, installs it, asserts the files, the
Start Menu shortcut and its `Ctrl+Alt+H` hotkey, major-upgrades it, uninstalls
it, and generates + validates the winget manifest — so a packaging change
that cannot build, install, upgrade or uninstall fails the PR.

[`release-windows.yml`](../../.github/workflows/release-windows.yml)
builds `hotshot-<version>-x64.msi` from the tag, attaches it to the
GitHub release, and uploads the generated winget manifest set as a workflow
artifact (`winget-manifest`). It fires on a `v*` tag push, and also accepts
`workflow_dispatch` (pass the tag, e.g. `v0.3.0`, as the `tag` input) and
`workflow_call` (same input), so a release workflow can run it as a job.

The extra triggers matter for automated tags: GitHub never starts a workflow
run from an event the repository's default `GITHUB_TOKEN` created, so a tag
published by a workflow using that token — as the release automation's
`scripts/release.sh cut` does, by git push with a Git Data API fallback for
the App-token workflows restriction — does **not** fire the tag-push
trigger. The Release
workflow ([`release.yml`](../../.github/workflows/release.yml)) therefore
calls this one via `workflow_call` with the tag `cut` just released. To
rebuild the MSI for an existing release, dispatch it by hand with the tag
(Actions → the "Release" workflow whose file is
`release-windows.yml` → Run workflow); a tag pushed by a person (or
any PAT) fires it directly.

## Submitting to winget-pkgs

winget-pkgs takes one submission per version, and the installer URL must
already resolve — so the first submission can only happen after the first
tagged release carries the MSI asset. Per release:

1. Take the manifest set the release workflow generated (artifact
   `winget-manifest`), or regenerate it locally against the released MSI:
   `packaging/winget/make-manifest.ps1 -Version <v> -MsiPath <msi>`.
2. Submit it to `microsoft/winget-pkgs` — with
   [winget-create](https://github.com/microsoft/winget-create)
   (`wingetcreate submit <manifest-dir>`) or a PR adding the files under
   `manifests/h/HiveCommons/Hotshot/<version>/`.
3. Once the submission is merged, `winget install HiveCommons.Hotshot` and
   `winget upgrade` work; the user-facing docs (`windows/README.md`, the
   README platform table, `runbooks/release-rollback.md`) are updated in
   that change, not before.

## Signing

The MSI ships unsigned (decision recorded on #422). An unsigned installer
installs fine, and winget itself does not surface a SmartScreen prompt
because it verifies the manifest's `InstallerSha256`; a user who downloads
the MSI from the releases page and double-clicks it does see the SmartScreen
warning on first run. Authenticode signing needs a certificate the hive
cannot buy or hold, so it is left to the owners as follow-up work; until
then the winget channel is the warning-free path.

[#422]: https://github.com/hivecommons/hotshot/issues/422
