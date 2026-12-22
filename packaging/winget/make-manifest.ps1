# Generates the winget manifest for a hotshot MSI release — the three YAML
# files a HiveCommons.Hotshot submission to microsoft/winget-pkgs needs
# (version, installer, defaultLocale). The generated set is the submission's
# source of truth; see packaging/winget/README.md for the release flow.
#
# Usage: powershell -ExecutionPolicy Bypass -File make-manifest.ps1
#          -Version 0.3.0 -MsiPath hotshot-0.3.0-x64.msi
#          [-OutputDir winget-manifest]
#
# The installer hash, ProductCode and UpgradeCode are read from the built MSI,
# so the manifest cannot drift from the artifact it describes. Validate the
# result with: winget validate --manifest <OutputDir>
[CmdletBinding()]
param(
    # Package version (no v prefix), matching the tag the MSI was built from.
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^\d+\.\d+\.\d+$')]
    [string]$Version,

    # Path to the built MSI (hotshot-<version>-x64.msi).
    [Parameter(Mandatory = $true)]
    [string]$MsiPath,

    # Directory to write the three manifest YAML files into.
    [string]$OutputDir
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path $MsiPath)) {
    Write-Error "make-manifest.ps1: MSI not found at $MsiPath"
}
$MsiPath = (Resolve-Path $MsiPath).Path

if (-not $OutputDir) {
    $OutputDir = Join-Path $PSScriptRoot "manifests\$Version"
}
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

# Read one row from the MSI's Property table through the Windows Installer
# COM API (no compiled helper needed; runs on Windows PowerShell 5+).
function Get-MsiProperty {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MsiPath,
        [Parameter(Mandatory = $true)][string]$Property
    )
    $installer = $null
    $database = $null
    $view = $null
    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        # OpenDatabase mode 0 = read-only.
        $database = $installer.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $installer, @($MsiPath, 0))
        $query = 'SELECT `Value` FROM `Property` WHERE `Property` = ''' + $Property + ''''
        $view = $database.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $database, @($query))
        $view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null) | Out-Null
        $record = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
        if ($null -eq $record) {
            Write-Error "make-manifest.ps1: $MsiPath has no '$Property' property"
        }
        return $record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, @(1))
    } finally {
        if ($view) {
            $view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null) | Out-Null
            [System.Runtime.InteropServices.Marshal]::ReleaseComObject($view) | Out-Null
        }
        if ($database) {
            [System.Runtime.InteropServices.Marshal]::ReleaseComObject($database) | Out-Null
        }
        if ($installer) {
            [System.Runtime.InteropServices.Marshal]::ReleaseComObject($installer) | Out-Null
        }
    }
}

$sha256 = (Get-FileHash -Path $MsiPath -Algorithm SHA256).Hash
$productCode = Get-MsiProperty -MsiPath $MsiPath -Property 'ProductCode'
$upgradeCode = Get-MsiProperty -MsiPath $MsiPath -Property 'UpgradeCode'
$installerUrl = "https://github.com/hivecommons/hotshot/releases/download/v$Version/hotshot-$Version-x64.msi"

$versionYaml = @"
PackageIdentifier: HiveCommons.Hotshot
PackageVersion: $Version
DefaultLocale: en-US
ManifestType: version
ManifestVersion: 1.28.0
"@

$installerYaml = @"
PackageIdentifier: HiveCommons.Hotshot
PackageVersion: $Version
InstallerType: msi
Installers:
- Architecture: x64
  InstallerType: msi
  Scope: user
  InstallerUrl: $installerUrl
  InstallerSha256: $sha256
  ProductCode: '$productCode'
  AppsAndFeaturesEntries:
  - DisplayName: hotshot
    Publisher: Hive Commons
    UpgradeCode: '$upgradeCode'
ManifestType: installer
ManifestVersion: 1.28.0
"@

$localeYaml = @"
PackageIdentifier: HiveCommons.Hotshot
PackageVersion: $Version
PackageLocale: en-US
Publisher: Hive Commons
PublisherUrl: https://github.com/hivecommons
PackageName: hotshot
PackageUrl: https://github.com/hivecommons/hotshot
License: Apache-2.0
LicenseUrl: https://github.com/hivecommons/hotshot/blob/main/LICENSE
ShortDescription: Screenshot straight into your AI CLI's terminal.
Tags:
- screenshot
- clipboard
- terminal
- ai
ManifestType: defaultLocale
ManifestVersion: 1.28.0
"@

$files = @{
    'HiveCommons.Hotshot.yaml'                   = $versionYaml
    'HiveCommons.Hotshot.installer.yaml'         = $installerYaml
    'HiveCommons.Hotshot.locale.en-US.yaml'      = $localeYaml
}
foreach ($pair in $files.GetEnumerator()) {
    $path = Join-Path $OutputDir $pair.Key
    Set-Content -Path $path -Value $pair.Value -Encoding ascii
    Write-Host "Wrote $path"
}
