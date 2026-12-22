# Tests for the packaging tooling (packaging/windows.ps1, packaging/winget.ps1)
# and the windows/hotshot.cmd terminal launcher.
#
# Every run is sandboxed in a per-test temp directory; nothing under the
# repository is written. The packaging scripts call `exit`, so they always run
# in a child pwsh process -- never dot-sourced or &-invoked -- or a failure
# path would kill the test host (same rule as install.tests.ps1).
#
# winget itself is not invoked: the manifest assertions are textual because
# no YAML parser ships with PowerShell, and schema validation stays with
# `winget validate` on a Windows machine (packaging/README.md step 4).

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:WindowsDir = Join-Path $script:RepoRoot 'windows'
    $script:PackageScript = Join-Path $script:RepoRoot 'packaging' 'windows.ps1'
    $script:WingetScript = Join-Path $script:RepoRoot 'packaging' 'winget.ps1'
    $script:Launcher = Join-Path $script:WindowsDir 'hotshot.cmd'

    function Invoke-PackagingScript {
        param([string]$ScriptPath, [string[]]$Arguments = @())
        $output = & pwsh -NoProfile -ExecutionPolicy Bypass -File $ScriptPath @Arguments *>&1 |
            Out-String
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
    }
}

Describe 'packaging/windows.ps1' {
    BeforeEach {
        $script:TempRoot = Join-Path ([IO.Path]::GetTempPath()) ('hotshot-packaging-tests-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Force -Path $script:TempRoot | Out-Null
    }

    AfterEach {
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:TempRoot
    }

    It 'builds a zip with the Windows files at the archive root and a matching sha256 sidecar' {
        $outDir = Join-Path $script:TempRoot 'dist'
        $result = Invoke-PackagingScript $script:PackageScript @('-Version', '9.9.9', '-OutDir', $outDir)

        $result.ExitCode | Should -Be 0
        $zipPath = Join-Path $outDir 'hotshot-9.9.9-windows.zip'
        $zipPath | Should -Exist
        (Join-Path $outDir 'hotshot-9.9.9-windows.zip.sha256') | Should -Exist

        $extractDir = Join-Path $script:TempRoot 'extracted'
        Expand-Archive -Path $zipPath -DestinationPath $extractDir
        $names = Get-ChildItem -File -Recurse $extractDir | ForEach-Object { $_.Name } | Sort-Object
        $names | Should -Be (@(
                'hotshot-capture.ps1', 'HotshotCapture.psm1', 'install.ps1',
                'hotshot.ahk', 'hotshot.cmd', 'README.md') | Sort-Object)

        # The zipped scripts are byte-identical to the repository copies.
        (Get-Content -Raw (Join-Path $extractDir 'hotshot-capture.ps1')) |
            Should -Be (Get-Content -Raw (Join-Path $script:WindowsDir 'hotshot-capture.ps1'))

        $expected = (Get-FileHash -Algorithm SHA256 $zipPath).Hash.ToLowerInvariant()
        $sidecar = Get-Content -Raw (Join-Path $outDir 'hotshot-9.9.9-windows.zip.sha256')
        $sidecar.Trim() | Should -Be "$expected  hotshot-9.9.9-windows.zip"
        $result.Output | Should -Match $expected
    }

    It 'fails with an actionable message when a packaged file is missing' {
        $emptySource = Join-Path $script:TempRoot 'empty-windows'
        New-Item -ItemType Directory -Force -Path $emptySource | Out-Null
        $outDir = Join-Path $script:TempRoot 'dist'

        $result = Invoke-PackagingScript $script:PackageScript @(
            '-Version', '9.9.9', '-OutDir', $outDir, '-SourceDir', $emptySource)

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'hotshot-capture\.ps1 not found'
    }

    It 'rejects a version that is not clean semver' {
        $outDir = Join-Path $script:TempRoot 'dist'

        # v-prefixed (git tag form) rather than bare semver.
        $result = Invoke-PackagingScript $script:PackageScript @('-Version', 'v9.9.9', '-OutDir', $outDir)

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'could not determine a clean release version'
    }
}

Describe 'packaging/winget.ps1' {
    BeforeEach {
        $script:TempRoot = Join-Path ([IO.Path]::GetTempPath()) ('hotshot-winget-tests-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Force -Path $script:TempRoot | Out-Null
    }

    AfterEach {
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:TempRoot
    }

    It 'renders the template from a zip, with the computed hash and the default release URL' {
        $zipPath = Join-Path $script:TempRoot 'hotshot-1.2.3-windows.zip'
        'placeholder zip' | Set-Content -Path $zipPath
        $outPath = Join-Path $script:TempRoot 'HiveCommons.Hotshot.yaml'

        $result = Invoke-PackagingScript $script:WingetScript @(
            '-Version', '1.2.3', '-ZipPath', $zipPath, '-OutPath', $outPath)

        $result.ExitCode | Should -Be 0
        $manifest = Get-Content -Raw $outPath
        $hash = (Get-FileHash -Algorithm SHA256 $zipPath).Hash.ToLowerInvariant()
        $manifest | Should -Match '(?m)^PackageVersion: 1\.2\.3\r?$'
        $manifest | Should -Match '(?m)^  InstallerUrl: https://github\.com/hivecommons/hotshot/releases/download/v1\.2\.3/hotshot-1\.2\.3-windows\.zip\r?$'
        $manifest | Should -Match "(?m)^  InstallerSha256: $hash\r?$"
        $manifest | Should -Not -Match '\{\{[A-Z_]+\}\}'
    }

    It 'keeps the nested portable command and required singleton fields intact' {
        $outPath = Join-Path $script:TempRoot 'HiveCommons.Hotshot.yaml'

        $result = Invoke-PackagingScript $script:WingetScript @(
            '-Version', '1.2.3', '-Sha256', ('a' * 64), '-OutPath', $outPath)

        $result.ExitCode | Should -Be 0
        $manifest = Get-Content -Raw $outPath
        # Required singleton fields (manifest.singleton schema).
        foreach ($field in @(
                'PackageIdentifier: HiveCommons\.Hotshot', 'PackageLocale: en-US',
                'Publisher: ', 'PackageName: ', 'License: ', 'ShortDescription: ',
                'ManifestType: singleton', 'ManifestVersion: 1\.28\.0')) {
            $manifest | Should -Match "(?m)^$field"
        }
        # The zip installer is the hotshot.cmd launcher, exposed as `hotshot`.
        $manifest | Should -Match '(?m)^  InstallerType: zip\r?$'
        $manifest | Should -Match '(?m)^  NestedInstallerType: portable\r?$'
        $manifest | Should -Match '(?m)^  - RelativeFilePath: hotshot\.cmd\r?$'
        $manifest | Should -Match '(?m)^    PortableCommandAlias: hotshot\r?$'
        $manifest | Should -Match "(?m)^  InstallerSha256: $(('a' * 64))\r?$"
    }

    It 'honors an explicit installer URL and lowercases an uppercase hash' {
        $outPath = Join-Path $script:TempRoot 'HiveCommons.Hotshot.yaml'

        $result = Invoke-PackagingScript $script:WingetScript @(
            '-Version', '1.2.3', '-Sha256', ('A' * 64),
            '-InstallerUrl', 'https://example.com/hotshot.zip', '-OutPath', $outPath)

        $result.ExitCode | Should -Be 0
        $manifest = Get-Content -Raw $outPath
        $manifest | Should -Match '(?m)^  InstallerUrl: https://example\.com/hotshot\.zip\r?$'
        $manifest | Should -Match "(?m)^  InstallerSha256: $(('a' * 64))\r?$"
    }

    It 'fails when neither a zip nor a hash is given' {
        $outPath = Join-Path $script:TempRoot 'HiveCommons.Hotshot.yaml'

        $result = Invoke-PackagingScript $script:WingetScript @('-Version', '1.2.3', '-OutPath', $outPath)

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'pass either -ZipPath'
    }

    It 'fails on a malformed hash' {
        $outPath = Join-Path $script:TempRoot 'HiveCommons.Hotshot.yaml'

        $result = Invoke-PackagingScript $script:WingetScript @(
            '-Version', '1.2.3', '-Sha256', 'not-a-hash', '-OutPath', $outPath)

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'must be 64 hex characters'
    }

    It 'fails on a missing zip' {
        $outPath = Join-Path $script:TempRoot 'HiveCommons.Hotshot.yaml'
        $zipPath = Join-Path $script:TempRoot 'does-not-exist.zip'

        $result = Invoke-PackagingScript $script:WingetScript @(
            '-Version', '1.2.3', '-ZipPath', $zipPath, '-OutPath', $outPath)

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'zip not found'
    }
}

Describe 'windows/hotshot.cmd' {
    BeforeEach {
        $script:TempRoot = Join-Path ([IO.Path]::GetTempPath()) ('hotshot-launcher-tests-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Force -Path $script:TempRoot | Out-Null
    }

    AfterEach {
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:TempRoot
    }

    It 'uses CRLF line endings' {
        # cmd.exe parses batch files with bare LF line endings unreliably,
        # and editors on other platforms default to LF.
        $raw = [IO.File]::ReadAllBytes($script:Launcher)
        $bareLf = 0
        $crlf = 0
        for ($i = 0; $i -lt $raw.Count; $i++) {
            if ($raw[$i] -eq 10) {
                if ($i -eq 0 -or $raw[$i - 1] -ne 13) { $bareLf++ } else { $crlf++ }
            }
        }
        $bareLf | Should -Be 0
        $crlf | Should -BeGreaterThan 0
    }

    It 'launches the adjacent hotshot-capture.ps1 under Windows PowerShell and forwards arguments' {
        # The real capture script needs a desktop (Snipping Tool), so the
        # launcher is exercised against a stub script that records how it was
        # called and exits with a distinctive code the launcher must propagate.
        Copy-Item $script:Launcher $script:TempRoot
        $marker = Join-Path $script:TempRoot 'called.txt'
        $stubBody = @'
param([switch]$NoType, [string]$Dir)
"{0}|{1}" -f $NoType.IsPresent, $Dir | Set-Content -Path 'MARKER_PATH'
exit 7
'@
        Set-Content -Path (Join-Path $script:TempRoot 'hotshot-capture.ps1') `
            -Value ($stubBody.Replace('MARKER_PATH', $marker))

        # cd into the sandbox so the launcher is invoked without a quoted
        # path (cmd's quote handling around nested quotes is unreliable).
        Push-Location $script:TempRoot
        try {
            & cmd /c '.\hotshot.cmd -NoType -Dir C:\shots' | Out-Null
        } finally {
            Pop-Location
        }

        $LASTEXITCODE | Should -Be 7
        $marker | Should -Exist
        (Get-Content -Raw $marker).Trim() | Should -Be 'True|C:\shots'
    }

    It 'launches the capture script the way install.ps1 targets it' {
        $text = Get-Content -Raw $script:Launcher
        $text | Should -Match 'powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0hotshot-capture\.ps1"'
    }
}
