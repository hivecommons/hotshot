# Runbook: rolling back to a known-good hotshot build

On macOS hotshot is built from source on each machine (`scripts/build.sh`, or `scripts/bundle.sh` for an app bundle; both stamp the `git describe` version into the binary so the Verify step below can name the build), or downloaded ready-made: from v0.4.0 each GitHub Release carries `hotshot-X.Y.Z-macos.zip`, a universal `Hotshot.app` (one binary for Apple silicon and Intel) with its SHA-256 checksum `hotshot-X.Y.Z-macos.zip.sha256` beside it, built and attached by `scripts/release-macos.sh`. Linux and Windows install scripts from a checkout, and from v0.3.0 each GitHub Release also carries a Windows MSI. Releases are tagged `v`-prefixed semver versions (starting at v0.1.0) on GitHub, and no channel updates a machine unattended, so a bad change only reaches a machine when its user pulls and reinstalls, upgrades through Homebrew, downloads a newer app zip, runs a newer MSI, accepts the update the macOS menu offers, or runs `hotshot-capture --update` on Linux / `hotshot-capture.ps1 -Update` on Windows. That menu offers the latest published GitHub Release to every running copy within a day, so pull a bad release back quickly. Rolling back means checking out the previous tag (or, between releases, an earlier commit) and reinstalling it on that machine.

Releases are cut automatically: when a release-notes PR merges (entries move from `[Unreleased]` into a new version section of `CHANGELOG.md`), the Release workflow tags that commit, publishes the GitHub Release, and opens the Homebrew tap formula bump PR (see CONTRIBUTING.md, "Releases"). To pull back a bad release, fix forward: merge the fix to `main`, then merge a new release-notes PR to cut the next release; the next tap bump pins that tag. Delete the bad GitHub Release and its tag (`git push origin :refs/tags/vX.Y.Z`) only in the same step as, or after, that release-notes PR merges. While the bad version's section is still the newest released section in `CHANGELOG.md`, the Release workflow re-tags and re-publishes it (and rebuilds its MSI and re-attaches the macOS app zip) on the next merge that touches `CHANGELOG.md`, so deleting the tag first just brings the bad release back. If the bad release must disappear before a fix is ready, also disable the Release workflow (Actions → the "Release" workflow defined in `.github/workflows/release.yml` → Disable workflow; the MSI workflow in `.github/workflows/release-windows.yml` shares the name "Release" — as does the macOS app workflow in `.github/workflows/release-macos.yml` — and both can stay enabled) until the replacement release-notes PR merges.

## When a release did not cut

A dated section in `CHANGELOG.md` does not prove the release exists. After a release-notes PR merges, and before telling anyone a fix has shipped, check `gh release view vX.Y.Z --repo hivecommons/hotshot`. If it is missing, open the failed run (`gh run list --repo hivecommons/hotshot --workflow release.yml`). When the tag push was refused, the log prints these steps with the version and the release-notes commit filled in; run them from a clone with your own credentials:

```sh
git checkout main && git pull
git tag -s vX.Y.Z -m 'hotshot X.Y.Z' <commit-from-log>
git push origin vX.Y.Z          # starts the Windows MSI and macOS app builds
bash scripts/release.sh cut     # run right away: publishes the Release with the CHANGELOG notes
bash scripts/release.sh tap     # opens the Homebrew bump PR; needs HOTSHOT_TAP_TOKEN exported (write access to hivecommons/homebrew-hive)
```

If the MSI job finishes before `cut` runs, it creates the Release with generated notes; `cut` then finds the release already there and replaces that generated "What's Changed" body with the CHANGELOG section instead of publishing its own. Re-running `bash scripts/release.sh cut` makes the same repair on **any** published release whose body is still generated, not only the newest one — v0.3.0's notes stayed generated for five days precisely because every later `cut` inspected only the then-newest version. To do it by hand instead, copy the version's `CHANGELOG.md` section into a file and run `gh release edit vX.Y.Z --repo hivecommons/hotshot --notes-file <file>`; `tap` is still needed.

## When a release cut but a channel is missing

A published GitHub Release, and a green run, do not prove that every channel has the version. The macOS app zip, the MSI build and the Homebrew tap bump run as separate jobs after the release is published, and the tap job passes without doing anything when neither the `HOMEBREW_TAP_DEPLOY_KEY` nor the `HOMEBREW_TAP_TOKEN` secret is set. Check all three, with `vX.Y.Z` as the release tag:

```sh
gh release view vX.Y.Z --repo hivecommons/hotshot --json assets --jq '.assets[].name'   # expect hotshot-X.Y.Z-macos.zip, hotshot-X.Y.Z-macos.zip.sha256 and hotshot-X.Y.Z-x64.msi (+ hotshot-X.Y.Z-x64.msi.sha256 from the release that added it)
gh api repos/hivecommons/homebrew-hive/contents/Formula/hotshot.rb -H 'Accept: application/vnd.github.raw' | grep 'url '   # expect vX.Y.Z
```

- No macOS app zip (check again once the run has finished; releases cut before the zip job existed never carry one): build and attach it with `gh workflow run release-macos.yml --repo hivecommons/hotshot -f tag=vX.Y.Z`. Do not re-run all jobs of the Release run: `cut` finds the release already published, outputs no tag, and the zip and MSI jobs are skipped.
- No MSI (check again once the run has finished): build and attach it with `gh workflow run release-windows.yml --repo hivecommons/hotshot -f tag=vX.Y.Z`. Do not re-run all jobs of the Release run: `cut` finds the release already published, outputs no tag, and the MSI job is skipped.
- Formula still on an older tag: look for an open bump PR on [hivecommons/homebrew-hive](https://github.com/hivecommons/homebrew-hive/pulls) and get it merged. If there is none but the tap has a `hotshot-vX.Y.Z` branch, the release pushed the bump and the tap did not open its PR: check the tap's "hotshot bump PR" workflow run for that branch, or open the PR from the branch by hand. If there is no branch either, the tap job's log says why (a push refused with a permission error means the `hotshot release tap bump` deploy key was removed from the tap or the `HOMEBREW_TAP_DEPLOY_KEY` secret no longer matches it); then run `HOTSHOT_TAP_TOKEN=<token with write access to the tap> bash scripts/release.sh tap` from an up-to-date `main`. It bumps to the newest released section in `CHANGELOG.md`. Until the PR merges, `brew install` and `brew upgrade` still deliver the older version, including after a fix-forward release.

## Detect

- After a pull and rebuild, the symptoms in [injection-failure.md](injection-failure.md) appear: screenshots are captured but nothing lands in the terminal, or diagnostics such as `watcher.open_failed` or `applescript.error` appear that did not before.
- `hotshot` does not show a menu-bar icon, or logs no `app.launched` event.
- CI on `main` is red for the commit that was built (`gh run list --repo hivecommons/hotshot --branch main`).

## When an update from the macOS menu went wrong

The menu's update keeps the old copy until the new one has started and reported its version, and puts it back otherwise, so a failed update normally leaves the user on the version they had. For a `Hotshot.app` install it first tries the release's ready-made app download (`hotshot-X.Y.Z-macos.zip`), checked against the SHA-256 checksum published beside it and, once releases carry one, its code signature; when the release has none, or the download does not check out, it builds the tagged source instead — a `downloading` step followed by a build in the update log is that fallback, not a fault. Everything the update ran is in `~/Library/Logs/Hotshot/update.log`. The log can contain local paths; review it before attaching it anywhere.

| Event | Meaning | Action |
|---|---|---|
| `update.available` | The daily check found a newer release; the detail names it. | Not a fault. |
| `update.check_failed` (warn) | The releases address could not be reached or gave an unusable answer. The detail is the system error code. The next check is a day later. | Not a fault when offline. To check again sooner, quit hotshot and clear the time of the last check: `defaults delete io.hivecommons.hotshot hotshotLastUpdateCheck` for the app, `defaults delete hotshot hotshotLastUpdateCheck` for the Homebrew command. |
| `update.started` | The user confirmed the update; the detail names the release. | Expect `update.installed` or `update.failed` within a few minutes. |
| `update.installed` | The new version is running and the old copy is quitting. | Not a fault. If screenshots stop arriving afterwards, macOS wants Accessibility granted again: remove Hotshot from System Settings > Privacy & Security > Accessibility and add it again. |
| `update.failed` (error) | The update stopped. The detail names the release and the step: `preparing`, `downloading`, `building`, `checking` or `restarting`. The old copy keeps running. | Read the end of the update log — unless there is none to read: a `preparing` failure whose alert names the update log path means the log itself could not be created (broken permissions on `~/Library/Logs/Hotshot`, or a full disk), so repair the folder's permissions or make room on the disk and choose the update again. For `preparing` on Homebrew, check that the tap has the release ([above](#when-a-release-cut-but-a-channel-is-missing)). For `building`, build the tag by hand as in [Contain](#contain) to see the error. For `restarting`, the new version did not start: treat the release as bad. |

If hotshot was interrupted between removing the old app and starting the new one, the old app is at `~/Library/Application Support/Hotshot/update/Hotshot.app`: move it back to Applications. For Homebrew, run `brew reinstall hivecommons/hive/hotshot`.

The menu offers the bad release again after a rollback. Until a fixed release is out, turn off "Check for updates" in the menu.

## When a Linux `--update` went wrong

On Linux the update is a command, not a background process: `hotshot-capture --update` runs only when the user runs it, and the capture hotkey never contacts the network, so a bad release reaches a Linux machine only through that command (or a manual reinstall). The update keeps the previous script until the downloaded copy has been checked — it must parse, run, and print exactly the release asked for — and checks the installed copy again after replacing it, putting the previous copy back if that check fails. The replacement itself is a rename within the install directory: the new bytes are written to a `.hotshot-capture.new.<pid>` file beside the installed script and moved over it, and a rename in one directory cannot be interrupted halfway, so a replacement that fails, is killed or is interrupted leaves either the previous version or the complete new one at the install path, never a partial script. (The put-back after a failed check of the installed copy is still an in-place copy, so a kill during that restore can leave a partial script — re-run `linux/install.sh` from a good tag as below if in doubt.) An update that was killed mid-write may leave its `.hotshot-capture.new.<pid>` staging file beside the script; it is safe to delete. `hotshot-capture --version` says which version is installed. There is no update log and no periodic check, so a user who hit the failure saw the `hotshot: ...` error line in their terminal.

To return to the previous release by hand, re-run `linux/install.sh` from a checkout of the good tag as in [Contain](#contain) below. `--update` never runs by itself, so there is nothing to turn off; a user who wants the next release can simply re-run `--update` once a fixed release is out.

## When a Windows `-Update` went wrong

On Windows the update is a command, not a background process: `hotshot-capture.ps1 -Update` runs only when the user runs it, and the capture hotkey never contacts the network, so a bad release reaches a Windows machine only through that command (or a manual reinstall). The update matches how hotshot was installed and never runs one over the other. For a `windows\install.ps1` install it keeps the previous scripts until the downloaded copy has been checked — it must parse, run, and print exactly the release asked for — and checks the installed copy again after replacing it, putting the previous copy back if that check fails. Each script is replaced by an atomic swap within the install folder (staged as a `<name>.new` file beside the installed copy, then exchanged with it through the Win32 `ReplaceFile` API), so a kill or power loss during a swap leaves that script as the previous version or the complete new one, never a partial script. The scripts are swapped one at a time, so an update killed between two swaps can leave a mixed install (a new script beside the old module); `-Version` reads the script's version stamp, and re-running `-Update` once the release is good finishes the replacement. An update that was killed mid-copy may leave its `<name>.new` staging files (`hotshot-capture.ps1.new`, `HotshotCapture.psm1.new`, and the `hotshot.ahk` one when the install has it) beside the installed scripts; they are safe to delete. The put-back after a failed install or check is still an in-place copy, so a kill during that restore can leave a partial script — re-run `windows\install.ps1` from a good tag as below if in doubt. For an MSI install it downloads the release's `hotshot-X.Y.Z-x64.msi`, checks it against the SHA-256 published with the release, and runs it per-user; Windows Installer rolls a failed major upgrade back, so the previous version stays installed. A failed or interrupted update therefore normally leaves the previous version in place; `hotshot-capture.ps1 -Version` says which version is installed. There is no update log and no periodic check, so a user who hit the failure saw the `hotshot: ...` error line in their terminal.

To return to the previous release by hand, re-run `windows/install.ps1` from a checkout of the good tag as in [Contain](#contain) below (an MSI install must be uninstalled first, next step); a machine-wide MSI install is updated from Settings > Apps instead. `-Update` never runs by itself, so there is nothing to turn off; a user who wants the next release can simply re-run `-Update` once a fixed release is out.

## Contain

1. Find the last good version: list tags with `git tag --sort=-v:refname` and pick the previous release tag. Each tag's `CHANGELOG.md` section says what that tag changed (`scripts/changelog-tags.sh` in CI keeps the tags and the sections consistent). Between releases, use `git log --oneline` or the last green commit of CI on `main`.
2. Check out the previous tag and rebuild. Use a detached checkout so your branch is untouched:
   ```sh
   git fetch origin
   git checkout <previous-tag>   # e.g. v0.1.0; or <good-sha> between releases
   bash scripts/build.sh
   ```
   `scripts/build.sh` is `swift build -c release` with the `git describe` version stamped into the binary (the placeholder is restored after the build, so the checkout stays clean). A plain `swift build -c release` also works, but that binary reports `version dev` in the Verify step below. Tags older than the first release that carries `scripts/build.sh` (v0.2.2 and earlier) do not have the script, so on those use `swift build -c release`.
3. Reinstall it, matching how it was installed originally:
   - App installed from the release download: if the good release carries `hotshot-X.Y.Z-macos.zip`, download it and its checksum (`gh release download vX.Y.Z --repo hivecommons/hotshot --pattern 'hotshot-X.Y.Z-macos.zip*'`), verify it (`shasum -a 256 -c hotshot-X.Y.Z-macos.zip.sha256`), unzip it, quit hotshot and replace `/Applications/Hotshot.app` with the unzipped `Hotshot.app`. Releases cut before the app download existed carry no zip: build the good tag as under "App bundle" below instead.
   - Binary: `sudo cp .build/release/hotshot /usr/local/bin/`
   - App bundle: `scripts/bundle.sh --install` (stops any running instance, replaces `/Applications/Hotshot.app`, relaunches)
   - Linux: re-run `linux/install.sh` from the good checkout, with the same `--prefix` (and `--gnome-hotkey`) used originally. Without `--prefix` it installs to `~/.local/bin`, so a build installed elsewhere stays in place and may still be first on `PATH`.
   - Windows: re-run `windows/install.ps1` from the good checkout; it overwrites the scripts in `%LOCALAPPDATA%\Hotshot`. If hotshot was installed from the MSI, uninstall that first (next item).
   - Windows MSI (`hotshot-X.Y.Z-x64.msi`): the MSI refuses to install over a newer version, so uninstall **hotshot** under Settings > Apps > Installed apps first. Then, if the good release is v0.3.0 or later, download and run its MSI (`gh release download vX.Y.Z --repo hivecommons/hotshot --pattern '*.msi'`). Releases before v0.3.0 have no MSI: run `windows/install.ps1` from a checkout of that tag. Do not run `windows/install.ps1` over an installed MSI: Windows still records the bad version as installed, and uninstalling it later removes the same files and shortcut.
   - Homebrew (`brew install hivecommons/hive/hotshot`): the tap formula builds only the current tagged release from source, so `brew uninstall hotshot` and install the previous tag from a source checkout as above until the tap is fixed.
4. Quit and relaunch hotshot so the old process is not still running.

## Verify

macOS:

1. Relaunch with `HOTSHOT_VERBOSE_LOGGING=1` (for an installed `Hotshot.app` or a `PATH` binary, launch it from a terminal as shown in [injection-failure.md](injection-failure.md) section 1; `open` does not pass the variable) and confirm `app.launched`, then `watcher.started`. The `app.launched` detail ends with the build version, e.g. `Hotshot [INFO] app.launched: <redacted>, version 0.1.0`: the `git describe` string `scripts/build.sh` stamped into the binary, the same string `scripts/bundle.sh` records as `CFBundleVersion`. `version dev` means the binary came from a plain `swift build`, which stamps nothing.
2. Confirm the installed build is the rolled-back one, matching how it was installed:
   - App bundle: `CFBundleShortVersionString` in `Hotshot.app/Contents/Info.plist` is derived by `scripts/bundle.sh` from the git tag (`v0.1.0` gives `0.1.0`), and `CFBundleVersion` is the full `git describe` string (which the launch log also reports, per step 1).
   - Binary: from the good checkout, `cmp "$(command -v hotshot)" .build/release/hotshot` prints nothing. The executable has no `--version` flag; the byte comparison against the build you just made is the check, and the version in the `app.launched` line (step 1) confirms it. If `command -v` names a different directory than the one you reinstalled to, remove the stale copy.
   - Homebrew: `brew list --versions hotshot` prints nothing once the uninstall in [Contain](#contain) has run. If it still prints a version, the tap's build is still linked and can shadow the binary you installed (the brew prefix comes first on `PATH` when `brew shellenv` is evaluated); rerun `brew uninstall hotshot`, then repeat the binary check to confirm which build `command -v hotshot` resolves to.
3. Take a screenshot with the target terminal focused. The `watcher.new_screenshot` (or `pasteboard.loaded`) event appears with no error after it, and the path or image lands in the terminal.

Linux and Windows (`hotshot-capture` runs once per hotkey press and logs only warnings, so there is no launch event to wait for):

1. Confirm the installed script is the one from the good checkout:
   - Linux: `hotshot-capture --version` prints `hotshot` and the tag you rolled back to (e.g. `hotshot 0.3.1`); `hotshot dev` means the copy was installed from a checkout that is not exactly at a release tag, so re-run `linux/install.sh` from the good tag. A byte comparison no longer works here: `linux/install.sh` stamps the release into the installed copy, so `cmp "$(command -v hotshot-capture)" linux/hotshot-capture.sh` reports a difference exactly when the install succeeded. If `command -v` names a different directory than the one you reinstalled to, remove the stale copy.
   - Windows: `powershell -ExecutionPolicy Bypass -File $env:LOCALAPPDATA\Hotshot\hotshot-capture.ps1 -Version` prints `hotshot` and the tag you rolled back to (e.g. `hotshot 0.3.1`); `hotshot dev` means the copy was installed from a checkout that is not exactly at a release tag, so re-run `windows/install.ps1` from the good tag. A line comparison no longer works here either, for the same reason as Linux: `windows/install.ps1` stamps the release into the installed copy, so `Compare-Object (Get-Content $env:LOCALAPPDATA\Hotshot\hotshot-capture.ps1) (Get-Content windows\hotshot-capture.ps1)` reports a difference exactly when the install succeeded. The module (`HotshotCapture.psm1`) is copied unstamped, so `Compare-Object (Get-Content $env:LOCALAPPDATA\Hotshot\HotshotCapture.psm1) (Get-Content windows\HotshotCapture.psm1)` still prints nothing. An install made from the `hotshot-X.Y.Z-x64.msi` package reports the version Windows recorded for the package (Settings > Apps) instead.
2. Run a capture with `HOTSHOT_VERBOSE_LOGGING=1` set and the target terminal focused. No `hotshot [WARN]` line is printed (`stderr` on Linux, the warning stream on Windows), and the path lands in the terminal. Match any warning against [injection-failure.md](injection-failure.md).

## Fix forward

- Do not skip or weaken a safety check (quarantine skip, control-character or shell-metacharacter refusal) to restore behavior; those refusals are deliberate.
- Open an issue with the commit range, the platform, and the diagnostic event names seen. Do not attach screenshot paths or clipboard contents, and review verbose logs first because they can contain local paths.
- Once a fix has merged, `git checkout main && git pull`, rebuild, and reinstall.

After the incident is resolved, record it using [postmortem-template.md](postmortem-template.md).
