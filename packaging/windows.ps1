# Builds the hotshot Windows ZIP release asset: the capture script, its
# PowerShell module, the installer, the AutoHotkey helper, the terminal
# launcher and the Windows README, zipped at the archive root.
#
# The zip is what a package manager (winget, via packaging/winget.ps1) or a
# user downloads from a GitHub release, replacing the "clone the repo and
# run install.ps1" route with a single versioned artifact.
#
# Usage: pwsh packaging/windows.ps1 [-Version 0.2.2] [-OutDir <dir>] [-SourceDir <dir>]
# Run it from a release tag (the version defaults to `git describe` with the
# leading v stripped); outside a tagged checkout, pass -Version explicitly.
[CmdletBinding()]
param(
    # Release version embedded in the asset name; defaults to the checked-out
    # git tag (v0.2.2 -> 0.2.2).
    [string]$Version,

    # Where to write hotshot-<version>-windows.zip and its .sha256 sidecar.
    [string]$OutDir = (Join-Path (Join-Path $PSScriptRoot '..') 'dist'),

    # Directory holding the Windows scripts; overridable so tests can point
    # the builder at a sandboxed copy.
    [string]$SourceDir = (Join-Path (Join-Path $PSScriptRoot '..') 'windows')
)

$ErrorActionPreference = 'Stop'

if (-not $Version) {
    # Releases are v-prefixed semver tags, like scripts/bundle.sh. The git
    # call is best-effort: outside a checkout (or without git) it just means
    # -Version must be passed.
    try {
        $described = git -C (Join-Path $PSScriptRoot '..') describe --tags --always --dirty 2>$null
        if ($LASTEXITCODE -eq 0 -and $described) { $Version = "$described" -replace '^v', '' }
    } catch { $Version = '' }
}
if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    Write-Error ("packaging/windows.ps1: could not determine a clean release version " +
        "(got `"$Version`"); run from a v-prefixed release tag or pass -Version x.y.z")
    exit 1
}

$files = @(
    'hotshot-capture.ps1',
    'HotshotCapture.psm1',
    'install.ps1',
    'hotshot.ahk',
    'hotshot.cmd',
    'README.md'
)

foreach ($name in $files) {
    if (-not (Test-Path (Join-Path $SourceDir $name))) {
        Write-Error "packaging/windows.ps1: $name not found in $SourceDir"
        exit 1
    }
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$zipPath = Join-Path $OutDir "hotshot-$Version-windows.zip"

# Stage to a temp dir so the archive entries are exactly the file names at
# the archive root (no parent folder, no absolute paths), which the winget
# NestedInstallerFiles paths are written against.
$stage = Join-Path ([IO.Path]::GetTempPath()) ("hotshot-package-" + [guid]::NewGuid())
New-Item -ItemType Directory -Force -Path $stage | Out-Null
try {
    foreach ($name in $files) {
        Copy-Item -Force (Join-Path $SourceDir $name) $stage
    }
    Compress-Archive -Path ($files | ForEach-Object { Join-Path $stage $_ }) -DestinationPath $zipPath -Force
} finally {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $stage
}

$hash = (Get-FileHash -Algorithm SHA256 $zipPath).Hash.ToLowerInvariant()
"$hash  hotshot-$Version-windows.zip" | Set-Content -Path (Join-Path $OutDir "hotshot-$Version-windows.zip.sha256") -Encoding ascii

Write-Host "Package: $zipPath"
Write-Host "SHA256:  $hash"
Write-Host ''
Write-Host 'Attach the zip (and .sha256) to the GitHub release, then render the'
Write-Host 'winget manifest with packaging/winget.ps1 -- see packaging/README.md.'
