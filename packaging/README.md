# Packaging and distribution

This directory tracks the roadmap's *package distribution* work: turning
hotshot's Windows install from "clone the repository and run a remote
script" into a single versioned artifact that a package manager can install
and upgrade.

The chosen channel is **winget** (ROADMAP.md, near term #1): Windows is a
first-class platform, and the Windows Package Manager gives it an install
path with discoverability and `winget upgrade` in one step. The pieces kept
here:

| File | What it is |
|---|---|
| `windows.ps1` | Builds the Windows ZIP release asset from `windows/` |
| `winget.template.yaml` | The winget manifest, with version/URL/hash placeholders |
| `winget.ps1` | Renders the template for a release into `dist/HiveCommons.Hotshot.yaml` |

The Linux side keeps `linux/install.sh` for now; a distro package (AUR or
similar) remains a follow-on candidate, and building on the zip asset below
is the first step either way.

## Release procedure (per version)

1. **Build the asset**, from the release tag:

   ```sh
   git checkout v0.2.2
   pwsh packaging/windows.ps1            # or: -Version 0.2.2
   ```

   This writes `dist/hotshot-<version>-windows.zip` (the capture script,
   its module, the installer, the AutoHotkey helper, the `hotshot` terminal
   launcher, and the Windows README, at the archive root) plus a `.sha256`
   sidecar.

2. **Publish it**: create the GitHub release for `v<version>` with the zip
   and the `.sha256` file as assets. *(Maintainer step — needs release
   permissions.)*

3. **Render the manifest** for that release:

   ```sh
   pwsh packaging/winget.ps1 -Version 0.2.2 -ZipPath dist/hotshot-0.2.2-windows.zip
   ```

4. **Validate locally** on a Windows machine before submitting:

   ```powershell
   winget validate dist\HiveCommons.Hotshot.yaml
   winget install --manifest dist\HiveCommons.Hotshot.yaml   # needs:
   # winget settings --enable LocalManifestFiles              # (admin, once)
   ```

   The local install check matters: the nested installer is
   `hotshot.cmd`, and a real install is what proves the winget client
   accepts a batch launcher as a nested portable command. If it refuses,
   the fallback is a small `hotshot.exe` launcher shipped in the zip
   instead (the manifest's `NestedInstallerFiles` entry is the only thing
   that changes); that launcher would need code signing to avoid
   SmartScreen warnings, which is a maintainer decision.

5. **Submit to the community repository**: open a PR to
   [microsoft/winget-pkgs](https://github.com/microsoft/winget-pkgs) adding
   `manifests/h/HiveCommons/Hotshot/<version>/` with the rendered manifest
   (`HiveCommons.Hotshot.yaml` in the singleton format, valid while there is
   a single installer and locale). The
   [wingetcreate](https://github.com/microsoft/winget-create) tool
   (`winget install wingetcreate`) can submit and open the PR for you from
   the rendered file. *(Maintainer step — submitted from a GitHub account,
   and the PR must pass the repository's validation pipeline.)*

Until step 5 lands for a version, `winget install HiveCommons.Hotshot` does
not work; the README install paths stay as they are, and this procedure is
the tracked work behind ROADMAP.md's package-distribution item.

## What the zip gives users meanwhile

A release carrying the asset gives Windows users an offline-friendly
alternative to cloning: download `hotshot-<version>-windows.zip`, extract it
anywhere, and run `install.ps1` (Start Menu shortcut and hotkey) or
`hotshot.cmd` (capture into the terminal it runs in) from the extracted
folder.
