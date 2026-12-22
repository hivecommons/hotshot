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

# winget manifest spec version the generated YAMLs are written against. It
# feeds both the ManifestVersion field and the yaml-language-server schema
# header below, so the two cannot drift. Keep it at the spec version
# winget-pkgs submissions currently use (what wingetcreate generates), not
# at what any one local winget client supports — see the comment on
# Get-SchemaHeader below.
$manifestSpecVersion = '1.28.0'

# Each manifest file must start with a `# yaml-language-server: $schema=...`
# header pointing at the schema for its own type and spec version. winget
# validate warns ("Schema header not found") on a file without one and then
# exits APPINSTALLER_CLI_ERROR_MANIFEST_VALIDATION_WARNING (0x8A150028) even
# though validation "succeeded with warnings" — the red "Windows MSI
# packaging" job at run 51147159946 — so the headers are part of the
# generated set, as wingetcreate writes them too.
#
# The spec version must track what winget-pkgs currently uses (what
# wingetcreate writes; the manifests already in winget-pkgs carry the same
# URL), not what the CI runner's winget happens to know: that client never
# self-updates (Windows Server has no Store) and predates manifest spec
# versions newer than its newest embedded schema, so on those it also warns
# "The schema header URL does not match the expected pattern" on a perfectly
# current header — the red job at run 51154248453. The CI validate step
# tolerates exactly that one warning; see the "Generate and validate the
# winget manifest" step in .github/workflows/ci.yml.
function Get-SchemaHeader {
    param([Parameter(Mandatory = $true)][string]$ManifestType)
    "# yaml-language-server: `$schema=https://aka.ms/winget-manifest.$ManifestType.$manifestSpecVersion.schema.json"
}

$versionYaml = @"
$(Get-SchemaHeader -ManifestType 'version')

PackageIdentifier: HiveCommons.Hotshot
PackageVersion: $Version
DefaultLocale: en-US
ManifestType: version
ManifestVersion: $manifestSpecVersion
"@

$installerYaml = @"
$(Get-SchemaHeader -ManifestType 'installer')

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
ManifestVersion: $manifestSpecVersion
"@

$localeYaml = @"
$(Get-SchemaHeader -ManifestType 'defaultLocale')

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
ManifestVersion: $manifestSpecVersion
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
