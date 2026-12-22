# Static contract tests for hotshot.ahk.
#
# hotshot.ahk is the only user-facing Windows entry point no gate executes:
# AutoHotkey is not installed on the CI runners, PSScriptAnalyzer parses
# PowerShell only, and the Pester coverage path measures HotshotCapture.psm1
# alone, so a broken launch line, hotkey or #Requires guard would pass every
# check and ship as an entry point that silently fails (#417).
#
# Like Tests/HotshotAppTests/MenuActionHandlerTests.swift, which reads
# Sources/hotshot/main.swift because the executable cannot be linked into the
# test bundle, this suite reads the wrapper and pins its launch contract.
# Every other Windows entry point is already covered: the shortcut's target
# and arguments by install.tests.ps1 and the winps suite, hotshot-capture.ps1
# by the unit, e2e and winps suites, install.ps1 by its integration tests.
#
# Plain file reads only, so the suite runs on any host that runs Pester.

BeforeAll {
    $script:AhkSrc = Join-Path $PSScriptRoot '..' 'hotshot.ahk'
    $script:InstallerSrc = Join-Path $PSScriptRoot '..' 'install.ps1'
    $script:Ahk = Get-Content -Raw $script:AhkSrc
    $script:Lines = @($script:Ahk -split "`r?`n")
}

Describe 'hotshot.ahk launch contract' {
    It 'requires AutoHotkey v2 and forces a single instance' {
        # The v2 guard is what makes the v2 syntax below it parse at all;
        # dropping it lets an AutoHotkey v1 install load the file and fail at
        # runtime instead of refusing upfront.
        $script:Ahk | Should -Match '(?m)^#Requires AutoHotkey v2\.0\r?$'
        $script:Ahk | Should -Match '(?m)^#SingleInstance Force\r?$'
    }

    It 'builds the capture path from A_ScriptDir and the file install.ps1 copies' {
        # Derive the filename from the installer source instead of hardcoding
        # a second copy of it, so renaming the capture script fails this one
        # test instead of the installed product (whose wrapper would pop its
        # "hotshot-capture.ps1 not found" error box).
        $copied = [regex]::Match((Get-Content -Raw $script:InstallerSrc),
            '\$scriptSrc = Join-Path \$PSScriptRoot ''([^'']+)''').Groups[1].Value
        $copied | Should -Not -BeNullOrEmpty
        $copied | Should -Match '\.ps1$'
        $script:Ahk | Should -Match ('A_ScriptDir\s+"\\' + [regex]::Escape($copied) + '"')
    }

    It 'launches the capture script with Windows PowerShell, -File and a quoted path' {
        # The wrapper must keep targeting powershell.exe (Windows PowerShell
        # 5.1, the host both the Start Menu shortcut and this wrapper launch,
        # and the one the winps suite exists to protect) and hand the script
        # path to -File in literal double quotes, so an A_ScriptDir containing
        # spaces still arrives as one argument.
        $run = @($script:Lines | Where-Object { $_ -match '^\s*Run\b' })
        $run.Count | Should -Be 1
        $run[0] | Should -Match "'powershell\.exe\b"
        $run[0] | Should -Match '-File'
        # -File "' script '"' — the ahk-level quote concat around the variable.
        $run[0] | Should -Match ('-File\s+"' + "'" + '\s*script\s*' + "'" + '"')
    }

    It 'binds exactly one hotkey, dispatching to a HotshotCapture function the file defines' {
        # A hotkey (or hotstring) definition is a non-comment line whose first
        # token ends with `::`; a second binding or a stray `::` fails here.
        $hotkeys = @($script:Lines | Where-Object { $_ -match '^\s*[^\s;]+::' })
        $hotkeys.Count | Should -Be 1
        $hotkeys[0].Trim() | Should -Be '^+PrintScreen::HotshotCapture()'
        $script:Ahk | Should -Match '(?m)^HotshotCapture\('
    }
}
