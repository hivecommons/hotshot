# Renders the winget manifest for a hotshot release from
# packaging/winget.template.yaml, filling in the version, the installer URL
# and the SHA256 of the Windows zip built by packaging/windows.ps1.
#
# Usage:
#   pwsh packaging/winget.ps1 -Version 0.2.2 -ZipPath dist/hotshot-0.2.2-windows.zip
#   pwsh packaging/winget.ps1 -Version 0.2.2 -Sha256 <hash> -InstallerUrl <url>
#
# Writes dist/HiveCommons.Hotshot.yaml by default (-OutPath to override).
# Validate the result on a Windows machine with `winget validate <file>`
# before submitting it -- see packaging/README.md.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^\d+\.\d+\.\d+$')]
    [string]$Version,

    # Path to the Windows zip; its SHA256 is computed when -Sha256 is not given.
    [string]$ZipPath,

    # SHA256 of the installer, as 64 lowercase or uppercase hex characters.
    [string]$Sha256,

    # Installer URL; defaults to the GitHub release asset for the version.
    [string]$InstallerUrl,

    # Where to write the rendered manifest.
    [string]$OutPath = (Join-Path (Join-Path (Join-Path $PSScriptRoot '..') 'dist') 'HiveCommons.Hotshot.yaml')
)

$ErrorActionPreference = 'Stop'

if (-not $Sha256) {
    if (-not $ZipPath) {
        Write-Error 'packaging/winget.ps1: pass either -ZipPath (hash computed from the file) or -Sha256'
        exit 1
    }
    if (-not (Test-Path $ZipPath)) {
        Write-Error "packaging/winget.ps1: zip not found ($ZipPath)"
        exit 1
    }
    $Sha256 = (Get-FileHash -Algorithm SHA256 $ZipPath).Hash
}
if ($Sha256 -notmatch '^[0-9a-fA-F]{64}$') {
    Write-Error "packaging/winget.ps1: -Sha256 must be 64 hex characters (got `"$Sha256`")"
    exit 1
}

if (-not $InstallerUrl) {
    $InstallerUrl = "https://github.com/hivecommons/hotshot/releases/download/v$Version/hotshot-$Version-windows.zip"
}

$templatePath = Join-Path $PSScriptRoot 'winget.template.yaml'
$manifest = Get-Content -Raw $templatePath
$manifest = $manifest.Replace('{{VERSION}}', $Version)
$manifest = $manifest.Replace('{{INSTALLER_URL}}', $InstallerUrl)
$manifest = $manifest.Replace('{{SHA256}}', $Sha256.ToLowerInvariant())
if ($manifest -match '\{\{[A-Z_]+\}\}') {
    Write-Error "packaging/winget.ps1: unreplaced placeholder in rendered manifest ($($Matches[0]))"
    exit 1
}

$outDir = Split-Path -Parent $OutPath
if ($outDir) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
Set-Content -NoNewline -Path $OutPath -Value $manifest -Encoding utf8

Write-Host "Manifest: $OutPath"
Write-Host "Version: $Version"
Write-Host "Installer: $InstallerUrl"
Write-Host "SHA256: $($Sha256.ToLowerInvariant())"
Write-Host ''
Write-Host 'Next: winget validate the manifest, then submit it -- see packaging/README.md.'
