# hotshot MSI build — builds the per-user Windows installer from
# packaging/winget/hotshot.wxs. Used by the CI job "Windows MSI packaging"
# and the release workflow; see packaging/winget/README.md.
#
# Usage: powershell -ExecutionPolicy Bypass -File build.ps1 -Version 0.3.0
#        [-OutputPath hotshot-0.3.0-x64.msi]
#
# Requires the WiX toolset on PATH:
#   dotnet tool install --global wix --version 6.0.2
[CmdletBinding()]
param(
    # MSI ProductVersion: major.minor.build only (no v prefix, no
    # prerelease suffix — Windows Installer does not accept them).
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^\d+\.\d+\.\d+$')]
    [string]$Version,

    # Where to write the MSI. Default: hotshot-<version>-x64.msi next to
    # this script.
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'

$wingetRoot = $PSScriptRoot

foreach ($name in @('hotshot-capture.ps1', 'HotshotCapture.psm1', 'hotshot.ahk')) {
    $src = Join-Path (Join-Path $wingetRoot '..\..\windows') $name
    if (-not (Test-Path $src)) {
        Write-Error "build.ps1: $name not found at $src (run from a checkout of the repository)"
    }
}

if (-not (Get-Command wix -ErrorAction SilentlyContinue)) {
    Write-Error "build.ps1: wix not found on PATH. Install it with: dotnet tool install --global wix --version 6.0.2"
}

if (-not $OutputPath) {
    $OutputPath = Join-Path $wingetRoot "hotshot-$Version-x64.msi"
}

# wix resolves its -o argument against its own working directory — which is
# packaging/winget after the Push-Location below, not the caller's — so a
# relative -OutputPath would land the MSI next to the script while the
# Test-Path below looks for it in the caller's directory (the red "Windows
# MSI packaging" job at 9830589). Resolve it against the caller's location
# now, while we are still in it.
$OutputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)

# wix resolves relative File@Source paths from the working directory, so run
# it from packaging/winget (where hotshot.wxs and its ..\..\windows sources
# meet) whatever directory the caller invoked us from.
Push-Location $wingetRoot
try {
    & wix build -arch x64 hotshot.wxs -d "ProductVersion=$Version" -o $OutputPath
    if ($LASTEXITCODE -ne 0) {
        Write-Error "build.ps1: wix build failed with exit code $LASTEXITCODE"
    }
} finally {
    Pop-Location
}

if (-not (Test-Path $OutputPath)) {
    Write-Error "build.ps1: wix build reported success but $OutputPath was not created"
}
Write-Host "Built $OutputPath"
