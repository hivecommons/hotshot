# hotshot Windows installer — copies the scripts to %LOCALAPPDATA%\Hotshot and
# creates a Start Menu shortcut with a global hotkey (default Ctrl+Alt+H).
# The version of the checkout's release is recorded into the installed copy,
# so `hotshot-capture.ps1 -Version` reports it and `-Update` can compare
# against published releases (#543).
#
# Usage: powershell -ExecutionPolicy Bypass -File install.ps1 [-Hotkey 'Ctrl+Alt+H'] [-Uninstall]
[CmdletBinding()]
param(
    [string]$Hotkey = 'Ctrl+Alt+H',
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'

$installDir = Join-Path $env:LOCALAPPDATA 'Hotshot'
$startMenu = [Environment]::GetFolderPath('StartMenu')
$shortcutPath = Join-Path $startMenu 'Programs\hotshot.lnk'
$scriptSrc = Join-Path $PSScriptRoot 'hotshot-capture.ps1'
$moduleSrc = Join-Path $PSScriptRoot 'HotshotCapture.psm1'

if ($Uninstall) {
    Remove-Item -Force -ErrorAction SilentlyContinue $shortcutPath
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $installDir
    Write-Host 'hotshot uninstalled.'
    exit 0
}

foreach ($src in @($scriptSrc, $moduleSrc)) {
    if (-not (Test-Path $src)) {
        Write-Error "install.ps1: $(Split-Path -Leaf $src) not found next to the installer ($src)"
        exit 1
    }
}

# The version stamping below uses the module's placeholder rewrite and
# release-version check (the same functions hotshot-capture.ps1 -Update
# uses), so the two stamp the same line the same way.
Import-Module $moduleSrc -Force

# --- version stamping (#543) ---------------------------------------------------
# The release this checkout is at — the same git-describe release
# scripts/build.sh stamps into the macOS binary's BuildVersion.swift. A
# checkout not exactly at a release tag (or without git) installs as 'dev',
# which hotshot-capture.ps1 -Update refuses to touch.
function Get-SourceVersion {
    param([string]$RepoRoot)
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return 'dev' }
    # git's "no tag exactly matches" answer goes to stderr; redirecting a
    # native command's stderr under $ErrorActionPreference 'Stop' turns it
    # into a terminating error on Windows PowerShell 5.1, so relax it for
    # the call.
    $ErrorActionPreference = 'Continue'
    $tag = (git -C $RepoRoot describe --tags --exact-match 2>$null)
    $ErrorActionPreference = 'Stop'
    if ($LASTEXITCODE -ne 0) { return 'dev' }
    $tag = "$tag" -replace '^v', ''
    if (-not (Test-HotshotReleaseVersion -Version $tag)) { return 'dev' }
    return $tag
}

# Stamp the release into the installed copy's placeholder line (the same
# rewrite hotshot-capture.ps1 -Update performs), so the installed copy can
# answer -Version and compare against published releases (#543). A source
# without the placeholder would silently install with a stale stamp, so
# refuse instead (Set-HotshotVersionStamp throws) — before anything is
# created, so a refused install leaves no directory behind.
$version = Get-SourceVersion -RepoRoot (Split-Path -Parent $PSScriptRoot)
$stamped = Set-HotshotVersionStamp -Text ([System.IO.File]::ReadAllText($scriptSrc)) -Version $version
New-Item -ItemType Directory -Force -Path $installDir | Out-Null
[System.IO.File]::WriteAllText((Join-Path $installDir 'hotshot-capture.ps1'), $stamped)
Copy-Item -Force $moduleSrc $installDir
$ahkSrc = Join-Path $PSScriptRoot 'hotshot.ahk'
if (Test-Path $ahkSrc) { Copy-Item -Force $ahkSrc $installDir }

# A Start Menu shortcut's Hotkey property gives us a global hotkey with zero
# extra dependencies (Windows dispatches it to the shortcut's target).
$shell = New-Object -ComObject WScript.Shell
$sc = $shell.CreateShortcut($shortcutPath)
$sc.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$sc.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$installDir\hotshot-capture.ps1`""
$sc.WorkingDirectory = $installDir
$sc.WindowStyle = 7   # minimized
$sc.Hotkey = $Hotkey
$sc.Description = 'hotshot — screenshot straight into your AI CLI'
$sc.Save()

Write-Host "Installed to:  $installDir"
Write-Host "Version:       $version"
Write-Host "Shortcut:      $shortcutPath"
Write-Host "Global hotkey: $Hotkey  (press it, snip a region, done)"
Write-Host ''
Write-Host 'Note: shortcut hotkeys can take a moment to launch. For an instant'
Write-Host 'response, install AutoHotkey v2 and run hotshot.ahk instead (it binds'
Write-Host 'Ctrl+Shift+PrintScreen). See windows\README.md.'
