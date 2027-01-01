# Integration tests for install.ps1. Every install run is sandboxed by
# pointing LOCALAPPDATA at a per-test temp directory (child processes inherit
# $env:), so the runner's real %LOCALAPPDATA%\Hotshot is never touched. The
# Start Menu shortcut lands in the runner's real Start Menu (its path comes
# from [Environment]::GetFolderPath and cannot be redirected), so each test
# removes it when done.
#
# The installer calls `exit`, so it must always run in a child pwsh process —
# never dot-sourced or &-invoked — or a failure path would kill the test host.

BeforeAll {
    $script:InstallerSrc = Join-Path $PSScriptRoot '..' 'install.ps1'
    $script:CaptureSrc = Join-Path $PSScriptRoot '..' 'hotshot-capture.ps1'
    $script:ModuleSrc = Join-Path $PSScriptRoot '..' 'HotshotCapture.psm1'
    $script:AhkSrc = Join-Path $PSScriptRoot '..' 'hotshot.ahk'
    $script:SourceDir = Join-Path $PSScriptRoot '..'
    $script:StartMenu = [Environment]::GetFolderPath('StartMenu')
    $script:ShortcutPath = Join-Path $script:StartMenu 'Programs\hotshot.lnk'
    $script:OrigLocalAppData = $env:LOCALAPPDATA

    function Invoke-Installer {
        param([string[]]$Arguments = @(), [string]$Installer = $script:InstallerSrc, [string]$Pwsh = 'pwsh')
        $output = & $Pwsh -NoProfile -ExecutionPolicy Bypass -File $Installer @Arguments *>&1 |
            Out-String
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
    }

    function Read-Shortcut {
        param([string]$Path)
        $shell = New-Object -ComObject WScript.Shell
        $shell.CreateShortcut($Path)
    }
}

Describe 'install.ps1' {
    BeforeEach {
        $script:TempRoot = Join-Path ([IO.Path]::GetTempPath()) ('hotshot-install-tests-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Force -Path $script:TempRoot | Out-Null
        $env:LOCALAPPDATA = $script:TempRoot
        $script:InstallDir = Join-Path $script:TempRoot 'Hotshot'
        Remove-Item -Force -ErrorAction SilentlyContinue $script:ShortcutPath
    }

    AfterEach {
        Remove-Item -Force -ErrorAction SilentlyContinue $script:ShortcutPath
        $env:LOCALAPPDATA = $script:OrigLocalAppData
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:TempRoot
    }

    It 'copies hotshot-capture.ps1, HotshotCapture.psm1 and hotshot.ahk into LOCALAPPDATA\Hotshot' {
        $result = Invoke-Installer

        $result.ExitCode | Should -Be 0
        Join-Path $script:InstallDir 'hotshot-capture.ps1' | Should -Exist
        Join-Path $script:InstallDir 'HotshotCapture.psm1' | Should -Exist
        Join-Path $script:InstallDir 'hotshot.ahk' | Should -Exist
        (Get-Content (Join-Path $script:InstallDir 'hotshot-capture.ps1') -Raw) |
            Should -Be (Get-Content $script:CaptureSrc -Raw)
    }

    It 'installs every module that the installed hotshot-capture.ps1 imports' {
        $result = Invoke-Installer
        $result.ExitCode | Should -Be 0

        $installed = Join-Path $script:InstallDir 'hotshot-capture.ps1'
        $imports = Select-String -Path $installed -Pattern "Import-Module \(Join-Path \`$PSScriptRoot '([^']+)'\)" -AllMatches |
            ForEach-Object { $_.Matches } | ForEach-Object { $_.Groups[1].Value }
        $imports | Should -Not -BeNullOrEmpty
        foreach ($m in $imports) {
            Join-Path $script:InstallDir $m | Should -Exist
        }
    }

    It 'creates a Start Menu shortcut targeting powershell with the installed script' {
        $result = Invoke-Installer

        $result.ExitCode | Should -Be 0
        $script:ShortcutPath | Should -Exist
        $sc = Read-Shortcut $script:ShortcutPath
        $sc.TargetPath | Should -Match 'powershell\.exe$'
        $sc.Arguments | Should -Match '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File'
        # The shortcut must launch the installed copy, quoted (LOCALAPPDATA can
        # contain spaces), not the checkout copy.
        $sc.Arguments | Should -BeLike ('*"' + (Join-Path $script:InstallDir 'hotshot-capture.ps1') + '"*')
        $sc.WorkingDirectory | Should -Be $script:InstallDir
        $sc.WindowStyle | Should -Be 7
    }

    It 'binds the default Ctrl+Alt+H hotkey on the shortcut' {
        Invoke-Installer | Out-Null

        $sc = Read-Shortcut $script:ShortcutPath
        $sc.Hotkey | Should -Match 'Ctrl\+'
        $sc.Hotkey | Should -Match 'Alt\+'
        $sc.Hotkey | Should -Match '\+H$'
    }

    It 'honors a custom -Hotkey' {
        $result = Invoke-Installer -Arguments @('-Hotkey', 'Ctrl+Alt+P')

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match ([regex]::Escape('Ctrl+Alt+P'))
        (Read-Shortcut $script:ShortcutPath).Hotkey | Should -Match '\+P$'
    }

    It 'reports where it installed' {
        $result = Invoke-Installer

        $result.Output | Should -Match ([regex]::Escape($script:InstallDir))
        $result.Output | Should -Match ([regex]::Escape($script:ShortcutPath))
    }

    It '-Uninstall removes the shortcut and the install directory' {
        Invoke-Installer | Out-Null
        $script:ShortcutPath | Should -Exist

        $result = Invoke-Installer -Arguments @('-Uninstall')

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'hotshot uninstalled\.'
        $script:ShortcutPath | Should -Not -Exist
        $script:InstallDir | Should -Not -Exist
    }

    It '-Uninstall succeeds when nothing is installed' {
        $result = Invoke-Installer -Arguments @('-Uninstall')

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'hotshot uninstalled\.'
    }

    It 'fails without touching the Start Menu when hotshot-capture.ps1 is missing' {
        $orphanDir = Join-Path $script:TempRoot 'orphan'
        New-Item -ItemType Directory -Force -Path $orphanDir | Out-Null
        Copy-Item $script:InstallerSrc (Join-Path $orphanDir 'install.ps1')

        $result = Invoke-Installer -Installer (Join-Path $orphanDir 'install.ps1')

        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'hotshot-capture\.ps1 not found'
        $script:ShortcutPath | Should -Not -Exist
        $script:InstallDir | Should -Not -Exist
    }

    It 'fails without touching the Start Menu when HotshotCapture.psm1 is missing' {
        $stage = Join-Path $script:TempRoot 'stage'
        New-Item -ItemType Directory -Force -Path $stage | Out-Null
        Copy-Item $script:InstallerSrc (Join-Path $stage 'install.ps1')
        Copy-Item $script:CaptureSrc (Join-Path $stage 'hotshot-capture.ps1')

        $result = Invoke-Installer -Installer (Join-Path $stage 'install.ps1')

        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match 'HotshotCapture\.psm1 not found'
        $script:ShortcutPath | Should -Not -Exist
        $script:InstallDir | Should -Not -Exist
    }

    It 'installs without hotshot.ahk when it is absent next to the installer' {
        $bareDir = Join-Path $script:TempRoot 'bare'
        New-Item -ItemType Directory -Force -Path $bareDir | Out-Null
        Copy-Item $script:InstallerSrc (Join-Path $bareDir 'install.ps1')
        Copy-Item $script:CaptureSrc (Join-Path $bareDir 'hotshot-capture.ps1')
        Copy-Item $script:ModuleSrc (Join-Path $bareDir 'HotshotCapture.psm1')

        $result = Invoke-Installer -Installer (Join-Path $bareDir 'install.ps1')

        $result.ExitCode | Should -Be 0
        Join-Path $script:InstallDir 'hotshot-capture.ps1' | Should -Exist
        Join-Path $script:InstallDir 'hotshot.ahk' | Should -Not -Exist
        $script:ShortcutPath | Should -Exist
    }
}

Describe 'install.ps1 version stamping (#543)' {
    BeforeEach {
        $script:TempRoot = Join-Path ([IO.Path]::GetTempPath()) ('hotshot-install-stamp-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Force -Path $script:TempRoot | Out-Null
        $env:LOCALAPPDATA = $script:TempRoot
        $script:InstallDir = Join-Path $script:TempRoot 'Hotshot'
        Remove-Item -Force -ErrorAction SilentlyContinue $script:ShortcutPath

        # A fake source folder (what install.ps1 runs from) plus a fake git
        # that answers `describe --tags --exact-match` with a chosen tag, so
        # the stamping is checked without a tagged checkout.
        $script:FakeSource = Join-Path $script:TempRoot 'source'
        New-Item -ItemType Directory -Force -Path $script:FakeSource | Out-Null
        foreach ($name in @('install.ps1', 'hotshot-capture.ps1', 'HotshotCapture.psm1', 'hotshot.ahk')) {
            Copy-Item (Join-Path $script:SourceDir $name) (Join-Path $script:FakeSource $name)
        }
        $script:OrigPath = $env:PATH
        $script:PwshPath = (Get-Command pwsh).Source
    }

    AfterEach {
        Remove-Item -Force -ErrorAction SilentlyContinue $script:ShortcutPath
        $env:LOCALAPPDATA = $script:OrigLocalAppData
        $env:PATH = $script:OrigPath
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:TempRoot
    }

    BeforeAll {
        # In BeforeAll, not loose in the Describe body: Pester runs
        # Describe-body code at discovery time, so a function defined there
        # is not defined when the It blocks run.
        function New-FakeGit {
            param([string]$Tag, [int]$ExitCode = 0)
            $git = Join-Path $script:FakeSource 'git.cmd'
            Set-Content -Path $git -Value "@echo $Tag`r`n@exit /b $ExitCode"
            $env:PATH = "$script:FakeSource;$script:OrigPath"
        }
    }

    It "records the checkout's exact release tag, without the leading v" {
        New-FakeGit -Tag 'v9.8.7'
        $result = Invoke-Installer -Installer (Join-Path $script:FakeSource 'install.ps1')

        $result.ExitCode | Should -Be 0 -Because $result.Output
        (Get-Content -Raw (Join-Path $script:InstallDir 'hotshot-capture.ps1')) |
            Should -Match ([regex]::Escape("`$script:HotshotVersion = '9.8.7'"))
        $result.Output | Should -Match '9\.8\.7'
    }

    It 'accepts a tag that carries no leading v' {
        New-FakeGit -Tag '9.8.7'
        $result = Invoke-Installer -Installer (Join-Path $script:FakeSource 'install.ps1')

        $result.ExitCode | Should -Be 0 -Because $result.Output
        (Get-Content -Raw (Join-Path $script:InstallDir 'hotshot-capture.ps1')) |
            Should -Match ([regex]::Escape("`$script:HotshotVersion = '9.8.7'"))
    }

    It 'installs dev from a tag that is not a plain release version' {
        New-FakeGit -Tag 'v0.4.0-beta.1'
        $result = Invoke-Installer -Installer (Join-Path $script:FakeSource 'install.ps1')

        $result.ExitCode | Should -Be 0 -Because $result.Output
        (Get-Content -Raw (Join-Path $script:InstallDir 'hotshot-capture.ps1')) |
            Should -Match ([regex]::Escape("`$script:HotshotVersion = 'dev'"))
        $result.Output | Should -Match 'dev'
    }

    It 'installs dev from a tag that is not exactly three fields' {
        # contract/version-fixtures.json pins the release shape every port's
        # updater accepts; a two-field tag is not a version -Update can
        # compare, so it records dev like a prerelease tag does.
        New-FakeGit -Tag 'v0.4'
        $result = Invoke-Installer -Installer (Join-Path $script:FakeSource 'install.ps1')

        $result.ExitCode | Should -Be 0 -Because $result.Output
        (Get-Content -Raw (Join-Path $script:InstallDir 'hotshot-capture.ps1')) |
            Should -Match ([regex]::Escape("`$script:HotshotVersion = 'dev'"))
        $result.Output | Should -Match 'dev'
    }

    It 'installs dev when git names no exact tag (a checkout between releases)' {
        New-FakeGit -Tag '' -ExitCode 128
        $result = Invoke-Installer -Installer (Join-Path $script:FakeSource 'install.ps1')

        $result.ExitCode | Should -Be 0 -Because $result.Output
        (Get-Content -Raw (Join-Path $script:InstallDir 'hotshot-capture.ps1')) |
            Should -Match ([regex]::Escape("`$script:HotshotVersion = 'dev'"))
    }

    It 'installs dev when git is not installed' {
        $noGit = Join-Path $script:TempRoot 'no-git-on-path'
        New-Item -ItemType Directory -Force -Path $noGit | Out-Null
        $env:PATH = $noGit
        $result = Invoke-Installer -Installer (Join-Path $script:FakeSource 'install.ps1') -Pwsh $script:PwshPath

        $result.ExitCode | Should -Be 0 -Because $result.Output
        (Get-Content -Raw (Join-Path $script:InstallDir 'hotshot-capture.ps1')) |
            Should -Match ([regex]::Escape("`$script:HotshotVersion = 'dev'"))
    }

    It 'refuses to install a source whose script has no placeholder to stamp' {
        New-FakeGit -Tag 'v9.8.7'
        $source = Join-Path $script:FakeSource 'hotshot-capture.ps1'
        $withoutPlaceholder = (Get-Content -Raw $source).Replace("`$script:HotshotVersion = 'dev'", '$script:HotshotVersion = ''none''')
        Set-Content -Path $source -Value $withoutPlaceholder

        $result = Invoke-Installer -Installer (Join-Path $script:FakeSource 'install.ps1')

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'placeholder'
        $script:InstallDir | Should -Not -Exist
    }
}
