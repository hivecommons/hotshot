# End-to-end tests for the hotshot-capture.ps1 entry script. The module
# functions it calls are unit-tested in hotshot-capture.tests.ps1; this suite
# checks the script's own wiring - parameter defaults, the order of the
# capture steps, which value flows into which call, and the failure exits -
# by running the real script against a recording stub of HotshotCapture.psm1.
#
# Every run copies the script next to the stub module in a per-run temp
# directory (the script imports the module relative to $PSScriptRoot) and
# shadows Start-Process with a recording function so the Snipping Tool is
# never launched. Each stub appends one JSON line per call to
# $env:HOTSHOT_TEST_LOG; the tests read that log back.
#
# The script calls `exit`, so it must always run in a child pwsh process -
# never dot-sourced or &-invoked - or a failure path would kill the test host.
#
# The child pwsh spawn (~0.5-1.3s) is the per-test floor, not the assertions,
# so contexts whose It blocks only read one recorded run share a single
# BeforeAll invocation (issue #573); only the Its that vary the arguments or
# the fixture run a child shell of their own.

BeforeAll {
    $script:CaptureSrc = Join-Path $PSScriptRoot '..' 'hotshot-capture.ps1'

    # Stub module: same exported surface as HotshotCapture.psm1, no side
    # effects. Behaviour is steered by env vars:
    #   HOTSHOT_TEST_IMAGE  '1' -> the clipboard wait returns a fake image whose
    #                             Save() writes a marker file; unset -> $null
    #   HOTSHOT_TEST_CLI    value Get-TargetCli returns
    #   HOTSHOT_TEST_RESERVE_FAIL '1' -> Get-HotshotShotPath throws the
    #                             non-collision error of a read-only folder
    #   HOTSHOT_TEST_SAVE_FAIL '1' -> the fake image's Save() leaves an empty
    #                             reservation and throws the path-bearing
    #                             DirectoryNotFoundException of a vanished folder
    $script:StubModule = @'
function Write-StubCall {
    param([string]$Function, [hashtable]$Arguments)
    $record = @{ fn = $Function } + $Arguments
    Add-Content -Path $env:HOTSHOT_TEST_LOG -Value ($record | ConvertTo-Json -Compress -Depth 3)
}

function Wait-HotshotClipboardImage {
    param([uint32]$SequenceBefore, [datetime]$Deadline)
    Write-StubCall 'Wait-HotshotClipboardImage' @{
        SequenceBefore = $SequenceBefore
        Deadline       = $Deadline.ToString('o')
    }
    if ($env:HOTSHOT_TEST_IMAGE -ne '1') { return $null }
    $img = [pscustomobject]@{ Kind = 'stub-image' }
    $img | Add-Member -MemberType ScriptMethod -Name Save -Value {
        param($Path, $Format)
        Write-StubCall 'Image.Save' @{ Path = $Path; Format = "$Format" }
        if ($env:HOTSHOT_TEST_SAVE_FAIL -eq '1') {
            # Same shape as System.Drawing.Common's Image.Save on a folder
            # removed after the reservation: the empty reserved file exists,
            # and the .NET message names both the directory and the file.
            New-Item -ItemType File -Force -Path $Path | Out-Null
            $missing = [System.IO.DirectoryNotFoundException]::new("The directory $(Split-Path -Parent $Path) of the filename $Path does not exist.")
            throw [System.Management.Automation.MethodInvocationException]::new(
                "Exception calling `"Save`" with `"2`" argument(s): `"$($missing.Message)`"", $missing)
        }
        Set-Content -Path $Path -Value 'stub-png'
    }
    return $img
}

function Resolve-HotshotDirectory {
    param([string]$Dir)
    return $Dir
}

function Get-HotshotShotPath {
    param([string]$Dir)
    Write-StubCall 'Get-HotshotShotPath' @{ Dir = $Dir }
    if ($env:HOTSHOT_TEST_RESERVE_FAIL -eq '1') {
        # Same shape as the real [System.IO.File]::Open(CreateNew) failure on
        # a read-only folder: PowerShell wraps the .NET exception in a
        # MethodInvocationException, and both messages carry the full path.
        $denied = [System.UnauthorizedAccessException]::new("Access to the path '$(Join-Path $Dir 'hotshot-stub.png')' is denied.")
        throw [System.Management.Automation.MethodInvocationException]::new(
            "Exception calling `"Open`" with `"2`" argument(s): `"$($denied.Message)`"", $denied)
    }
    return (Join-Path $Dir 'hotshot-stub.png')
}

function Get-HotshotVerboseLogging {
    return $env:HOTSHOT_VERBOSE_LOGGING -eq '1'
}

function Get-RedactedPath {
    param([string]$Path)
    if (Get-HotshotVerboseLogging) { return $Path }
    return '<redacted>'
}

function New-HotshotClipboardDataObject {
    param([object]$Image, [string]$ShotPath)
    Write-StubCall 'New-HotshotClipboardDataObject' @{ ImageKind = "$($Image.Kind)"; ShotPath = $ShotPath }
    return [pscustomobject]@{ Marker = "dataobj:$ShotPath" }
}

function Set-HotshotClipboardDataObject {
    param([object]$DataObject)
    Write-StubCall 'Set-HotshotClipboardDataObject' @{ Marker = "$($DataObject.Marker)" }
}

function Get-TargetCli {
    param([uint32]$RootPid)
    Write-StubCall 'Get-TargetCli' @{ RootPid = $RootPid }
    if ($env:HOTSHOT_TEST_DETECT_FAIL -eq '1') {
        throw [System.InvalidOperationException]::new('boom at C:\secret\shots\hotshot-stub.png')
    }
    return $env:HOTSHOT_TEST_CLI
}

function Format-HotshotDiagnostic {
    param([Parameter(Mandatory)] [string]$Severity, [Parameter(Mandatory)] [string]$Event, [string]$Detail)
    if ($Detail) { return "hotshot [$Severity] ${Event}: $Detail" }
    return "hotshot [$Severity] $Event"
}

function Get-HotshotTypedText {
    param([string]$ShotPath, [string]$Cli)
    Write-StubCall 'Get-HotshotTypedText' @{ ShotPath = $ShotPath; Cli = $Cli }
    return "[typed:${Cli}:$ShotPath] "
}

function Invoke-HotshotInjection {
    param([string]$Text, [IntPtr]$TerminalHandle, [switch]$NoType, [string]$ShotPath)
    Write-StubCall 'Invoke-HotshotInjection' @{
        Text           = $Text
        TerminalHandle = "$TerminalHandle"
        NoType         = [bool]$NoType
        ShotPath       = $ShotPath
    }
}

function Show-HotshotFailureNotification {
    param([string]$Message)
    Write-StubCall 'Show-HotshotFailureNotification' @{ Message = $Message }
}

function Add-HotshotDiagnosticLog {
    param([string]$Line)
    Write-StubCall 'Add-HotshotDiagnosticLog' @{ Line = $Line }
}

# Version and self-update stubs (#543): steered by env vars the way the
# capture stubs are, so the entry script's dispatch is checked without any
# registry read or network request.
#   HOTSHOT_TEST_MSI_VERSION  the version Get-HotshotInstalledVersion reports
#                             (unset -> the -ScriptVersion placeholder)
#   HOTSHOT_TEST_LATEST       the version Get-HotshotLatestRelease reports
#   HOTSHOT_TEST_LATEST_FAIL '1' -> Get-HotshotLatestRelease throws
#   HOTSHOT_TEST_UPDATE_EXIT the exit code Invoke-HotshotUpdate returns
function Get-HotshotInstalledVersion {
    param([string]$ScriptVersion = 'dev')
    Write-StubCall 'Get-HotshotInstalledVersion' @{ ScriptVersion = $ScriptVersion }
    if ($env:HOTSHOT_TEST_MSI_VERSION) { return $env:HOTSHOT_TEST_MSI_VERSION }
    return $ScriptVersion
}

function Get-HotshotLatestRelease {
    param([string]$ApiUrl)
    Write-StubCall 'Get-HotshotLatestRelease' @{ ApiUrl = $ApiUrl }
    if ($env:HOTSHOT_TEST_LATEST_FAIL -eq '1') { throw [System.Net.WebException]::new('offline') }
    [pscustomobject]@{ Version = $env:HOTSHOT_TEST_LATEST; MsiUrl = $null; MsiSha256Url = $null }
}

function Get-HotshotUpdateMessage {
    param([string]$Current, [string]$Latest)
    Write-StubCall 'Get-HotshotUpdateMessage' @{ Current = $Current; Latest = $Latest }
    return "update-message:current=$Current latest=$Latest"
}

function Invoke-HotshotUpdate {
    param([string]$ScriptPath, [string]$ModulePath, [string]$ScriptVersion)
    Write-StubCall 'Invoke-HotshotUpdate' @{ ScriptPath = $ScriptPath; ModulePath = $ModulePath; ScriptVersion = $ScriptVersion }
    return [int]$env:HOTSHOT_TEST_UPDATE_EXIT
}

Export-ModuleMember -Function Wait-HotshotClipboardImage, Resolve-HotshotDirectory, Get-HotshotShotPath, `
    Get-HotshotVerboseLogging, Get-RedactedPath, New-HotshotClipboardDataObject, Set-HotshotClipboardDataObject, Get-TargetCli, `
    Get-HotshotTypedText, Invoke-HotshotInjection, Show-HotshotFailureNotification, Add-HotshotDiagnosticLog, Format-HotshotDiagnostic, `
    Get-HotshotInstalledVersion, Get-HotshotLatestRelease, Get-HotshotUpdateMessage, Invoke-HotshotUpdate
'@

    # Defined in the child's top scope, so the script resolves Start-Process
    # to this function instead of the cmdlet (functions shadow cmdlets).
    $script:StartProcessShim = @'
function Start-Process {
    param([Parameter(Position = 0)] [string]$FilePath,
          [Parameter(ValueFromRemainingArguments)] [object[]]$Rest)
    Add-Content -Path $env:HOTSHOT_TEST_LOG -Value (@{ fn = 'Start-Process'; FilePath = $FilePath } | ConvertTo-Json -Compress)
}
'@

    # Runs the installed copy of the script in a child pwsh. $Arguments is
    # spliced verbatim into the command line after the script path.
    function Invoke-CaptureScript {
        param([string]$Arguments = '', [switch]$WithImage, [string]$Cli = 'unknown', [switch]$ReserveFails, [switch]$SaveFails)
        if ($WithImage) { $env:HOTSHOT_TEST_IMAGE = '1' } else { Remove-Item Env:HOTSHOT_TEST_IMAGE -ErrorAction SilentlyContinue }
        if ($ReserveFails) { $env:HOTSHOT_TEST_RESERVE_FAIL = '1' } else { Remove-Item Env:HOTSHOT_TEST_RESERVE_FAIL -ErrorAction SilentlyContinue }
        if ($SaveFails) { $env:HOTSHOT_TEST_SAVE_FAIL = '1' } else { Remove-Item Env:HOTSHOT_TEST_SAVE_FAIL -ErrorAction SilentlyContinue }
        $env:HOTSHOT_TEST_CLI = $Cli
        $command = $script:StartProcessShim + "`n& `$env:HOTSHOT_TEST_SCRIPT $Arguments"
        $stdout = & pwsh -NoProfile -ExecutionPolicy Bypass -Command $command 2>$script:StderrFile
        [pscustomobject]@{
            ExitCode = $LASTEXITCODE
            Stdout   = @($stdout)
            Stderr   = (Get-Content -Raw -ErrorAction SilentlyContinue $script:StderrFile)
        }
    }

    function Read-StubCallLog {
        if (-not (Test-Path $env:HOTSHOT_TEST_LOG)) { return @() }
        @(Get-Content $env:HOTSHOT_TEST_LOG | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
    }

    function Get-StubCall {
        param([string]$Function)
        @(Read-StubCallLog | Where-Object { $_.fn -eq $Function })
    }

    # Creates the fixture one child run needs: a fresh temp root holding the
    # script copy and the stub module, plus the env vars the child shell and
    # the stub call log read. A context that shares one run across its It
    # blocks calls this from BeforeAll; a Describe whose every It runs the
    # script with different arguments calls it from BeforeEach.
    function New-CaptureFixture {
        $script:TempRoot = Join-Path ([IO.Path]::GetTempPath()) ('hotshot-capture-e2e-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Force -Path $script:TempRoot | Out-Null
        Copy-Item $script:CaptureSrc (Join-Path $script:TempRoot 'hotshot-capture.ps1')
        Set-Content -Path (Join-Path $script:TempRoot 'HotshotCapture.psm1') -Value $script:StubModule
        $env:HOTSHOT_TEST_SCRIPT = Join-Path $script:TempRoot 'hotshot-capture.ps1'
        $env:HOTSHOT_TEST_LOG = Join-Path $script:TempRoot 'calls.jsonl'
        $script:StderrFile = Join-Path $script:TempRoot 'stderr.txt'
        $script:ShotDir = Join-Path $script:TempRoot 'nested' 'shots'   # must not pre-exist
        $script:ExpectedShot = Join-Path $script:ShotDir 'hotshot-stub.png'
        $script:OrigHotshotDir = $env:HOTSHOT_DIR
        Remove-Item Env:HOTSHOT_DIR -ErrorAction SilentlyContinue
        $script:OrigVerboseLogging = $env:HOTSHOT_VERBOSE_LOGGING
        Remove-Item Env:HOTSHOT_VERBOSE_LOGGING -ErrorAction SilentlyContinue
    }

    # Restores the environment New-CaptureFixture saved and clears the
    # steering variables the child run may have set, then deletes the temp
    # root. Pairs with New-CaptureFixture in AfterAll / AfterEach.
    function Remove-CaptureFixture {
        if ($null -ne $script:OrigHotshotDir) { $env:HOTSHOT_DIR = $script:OrigHotshotDir } else { Remove-Item Env:HOTSHOT_DIR -ErrorAction SilentlyContinue }
        if ($null -ne $script:OrigVerboseLogging) { $env:HOTSHOT_VERBOSE_LOGGING = $script:OrigVerboseLogging } else { Remove-Item Env:HOTSHOT_VERBOSE_LOGGING -ErrorAction SilentlyContinue }
        Remove-Item Env:HOTSHOT_TEST_SCRIPT, Env:HOTSHOT_TEST_LOG, Env:HOTSHOT_TEST_IMAGE, Env:HOTSHOT_TEST_CLI, `
            Env:HOTSHOT_TEST_RESERVE_FAIL, Env:HOTSHOT_TEST_SAVE_FAIL, `
            Env:HOTSHOT_TEST_MSI_VERSION, Env:HOTSHOT_TEST_LATEST, Env:HOTSHOT_TEST_LATEST_FAIL, Env:HOTSHOT_TEST_UPDATE_EXIT -ErrorAction SilentlyContinue
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:TempRoot
    }
}

Describe 'hotshot-capture.ps1' {
    # Every It in these contexts only asserts against one recorded run -
    # $script:Result, the stub call log, the fixture on disk - so each
    # context runs the script once in BeforeAll and shares the result
    # across its It blocks (issue #573); the Its stay independent between
    # contexts because each context builds its own fixture.
    Context 'successful capture' {
        BeforeAll {
            New-CaptureFixture
            $script:Before = Get-Date
            $script:Result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage -Cli 'claude'
        }

        AfterAll { Remove-CaptureFixture }

        It 'exits 0 and prints the saved screenshot path' {
            $script:Result.ExitCode | Should -Be 0 -Because $script:Result.Stderr
            $script:Result.Stdout[-1] | Should -Be $script:ExpectedShot
        }

        It 'opens the Snipping Tool overlay via the ms-screenclip: URI' {
            $calls = Get-StubCall 'Start-Process'
            $calls.Count | Should -Be 1
            $calls[0].FilePath | Should -Be 'ms-screenclip:'
        }

        It 'waits for the clipboard with a 60 second deadline from launch' {
            $calls = Get-StubCall 'Wait-HotshotClipboardImage'
            $calls.Count | Should -Be 1
            $deadline = [datetime]::Parse($calls[0].Deadline, $null, [Globalization.DateTimeStyles]::RoundtripKind)
            ($deadline - $script:Before).TotalSeconds | Should -BeGreaterOrEqual 55
            ($deadline - $script:Before).TotalSeconds | Should -BeLessOrEqual 90
        }

        It 'creates the -Dir folder (including parents) and saves the PNG there' {
            Test-Path -PathType Container $script:ShotDir | Should -BeTrue
            Test-Path -PathType Leaf $script:ExpectedShot | Should -BeTrue
            (Get-StubCall 'Get-HotshotShotPath')[0].Dir | Should -Be $script:ShotDir
            $save = Get-StubCall 'Image.Save'
            $save.Count | Should -Be 1
            $save[0].Path | Should -Be $script:ExpectedShot
            $save[0].Format | Should -Match 'Png'
        }

        It 'rewrites the clipboard with a data object built from the captured image and saved path' {
            $new = Get-StubCall 'New-HotshotClipboardDataObject'
            $new.Count | Should -Be 1
            $new[0].ImageKind | Should -Be 'stub-image'
            $new[0].ShotPath | Should -Be $script:ExpectedShot
            $set = Get-StubCall 'Set-HotshotClipboardDataObject'
            $set.Count | Should -Be 1
            $set[0].Marker | Should -Be "dataobj:$script:ExpectedShot"
        }

        It 'feeds the detected CLI and saved path into the typed text, then injects it' {
            (Get-StubCall 'Get-TargetCli').Count | Should -Be 1
            $typed = Get-StubCall 'Get-HotshotTypedText'
            $typed.Count | Should -Be 1
            $typed[0].Cli | Should -Be 'claude'
            $typed[0].ShotPath | Should -Be $script:ExpectedShot
            $inject = Get-StubCall 'Invoke-HotshotInjection'
            $inject.Count | Should -Be 1
            $inject[0].Text | Should -Be "[typed:claude:$script:ExpectedShot] "
            $inject[0].ShotPath | Should -Be $script:ExpectedShot
            $inject[0].NoType | Should -BeFalse
        }

        It 'runs the steps in contract order: overlay, wait, save, clipboard, detect, inject' {
            $order = @(Read-StubCallLog | ForEach-Object { $_.fn })
            $order | Should -Be @(
                'Start-Process', 'Wait-HotshotClipboardImage', 'Get-HotshotShotPath', 'Image.Save',
                'New-HotshotClipboardDataObject', 'Set-HotshotClipboardDataObject',
                'Get-TargetCli', 'Add-HotshotDiagnosticLog', 'Get-HotshotTypedText', 'Invoke-HotshotInjection'
            )
        }

        It 'logs the detected CLI as a terminal.cli_detected INFO event on stderr' {
            $script:Result.Stderr | Should -Match 'hotshot \[INFO\] terminal\.cli_detected: cli=claude'
        }

        It 'mirrors the terminal.cli_detected INFO event to the local diagnostic log' {
            $mirror = Get-StubCall 'Add-HotshotDiagnosticLog'
            $mirror.Count | Should -Be 1
            $mirror[0].Line | Should -Be 'hotshot [INFO] terminal.cli_detected: cli=claude'
        }
    }

    Context 'unexpected error outside the handled steps' {
        BeforeAll {
            New-CaptureFixture
            $env:HOTSHOT_TEST_DETECT_FAIL = '1'
            $script:Result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage
        }

        AfterAll {
            Remove-Item Env:HOTSHOT_TEST_DETECT_FAIL -ErrorAction SilentlyContinue
            Remove-CaptureFixture
        }

        It 'exits 1 and stops before typing' {
            $script:Result.ExitCode | Should -Be 1 -Because $script:Result.Stderr
            (Get-StubCall 'Invoke-HotshotInjection').Count | Should -Be 0
        }

        It 'logs and notifies the failure type without the exception message' {
            $expected = 'capture failed unexpectedly (InvalidOperationException)'
            (Get-StubCall 'Add-HotshotDiagnosticLog').Line | Should -Be "hotshot: $expected"
            (Get-StubCall 'Show-HotshotFailureNotification').Message | Should -Be $expected
        }

        It 'includes the exception message when verbose logging is on' {
            $env:HOTSHOT_VERBOSE_LOGGING = '1'
            $result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage
            $result.ExitCode | Should -Be 1 -Because $result.Stderr
            (Get-StubCall 'Show-HotshotFailureNotification')[-1].Message |
                Should -Be 'capture failed unexpectedly (InvalidOperationException: boom at C:\secret\shots\hotshot-stub.png)'
        }
    }

    Context 'cancelled or timed-out capture' {
        BeforeAll {
            New-CaptureFixture
            $script:Result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`""   # no image
        }

        AfterAll { Remove-CaptureFixture }

        It 'exits 1 with a hotshot-prefixed error' {
            $script:Result.ExitCode | Should -Be 1
            $script:Result.Stderr | Should -Match 'hotshot: capture cancelled or timed out'
            $script:Result.Stdout | Should -BeNullOrEmpty
        }

        It 'mirrors the fatal line to the local diagnostic log (issue #414)' {
            $mirrored = Get-StubCall 'Add-HotshotDiagnosticLog'
            $mirrored.Count | Should -Be 1
            $mirrored[0].Line | Should -Be 'hotshot: capture cancelled or timed out (no image appeared on the clipboard)'
        }

        It 'stops before touching the filesystem, clipboard or terminal' {
            Test-Path $script:ShotDir | Should -BeFalse
            (Read-StubCallLog | ForEach-Object { $_.fn }) | Should -Be @('Start-Process', 'Wait-HotshotClipboardImage', 'Show-HotshotFailureNotification', 'Add-HotshotDiagnosticLog')
        }

        It 'raises a user notification with the failure message' {
            $notify = Get-StubCall 'Show-HotshotFailureNotification'
            $notify.Count | Should -Be 1
            $notify[0].Message | Should -Be 'capture cancelled or timed out (no image appeared on the clipboard)'
        }
    }

    Context 'screenshot directory cannot be created (block parent: <BlockParent>)' -ForEach @(
        @{ BlockParent = $true }
        @{ BlockParent = $false }
    ) {
        # One run per -ForEach case: BlockParent differs between them.
        BeforeAll {
            New-CaptureFixture
            # Exercise real filesystem failures both at -Dir and in its parent.
            $script:BlockingPath = if ($BlockParent) { Split-Path -Parent $script:ShotDir } else { $script:ShotDir }
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:BlockingPath) | Out-Null
            Set-Content -LiteralPath $script:BlockingPath -Value 'blocking-file'
            $script:Result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage
        }

        AfterAll { Remove-CaptureFixture }

        It 'exits 1 with a hotshot-prefixed error naming the failure type' {
            $script:Result.ExitCode | Should -Be 1
            $script:Result.Stderr | Should -Match 'hotshot: cannot create screenshot directory <redacted> \(IOException\)'
            $script:Result.Stdout | Should -BeNullOrEmpty
        }

        It 'does not leak the screenshot folder path or the .NET message into the error' {
            $unwrapped = $script:Result.Stderr -replace '\r?\n\s*(\|\s?)?', ''
            $unwrapped | Should -Not -Match ([regex]::Escape($script:ShotDir))
            # PowerShell's error header includes the script in TempRoot;
            # the blocking parent path must still be redacted from the message.
            $unwrapped | Should -Not -Match ([regex]::Escape($script:BlockingPath))
            $unwrapped | Should -Not -Match 'already\s*exists'
        }

        It 'stops before reserving, saving, touching the clipboard or typing' {
            (Read-StubCallLog | ForEach-Object { $_.fn }) |
                Should -Be @('Start-Process', 'Wait-HotshotClipboardImage', 'Show-HotshotFailureNotification', 'Add-HotshotDiagnosticLog')
        }

        It 'raises a user notification with the redacted failure message' {
            $notify = Get-StubCall 'Show-HotshotFailureNotification'
            $notify.Count | Should -Be 1
            $notify[0].Message | Should -Be 'cannot create screenshot directory <redacted> (IOException)'
        }
    }

    # Parity with linux/hotshot-capture.sh `die "cannot reserve ..."` (#335):
    # a non-collision reservation error (read-only folder) must exit through
    # Fail, not as a raw terminating error that prints the full path.
    Context 'screenshot file cannot be reserved' {
        BeforeAll {
            New-CaptureFixture
            $script:Result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage -ReserveFails
        }

        AfterAll { Remove-CaptureFixture }

        It 'exits 1 with a hotshot-prefixed error naming the failure type' {
            $script:Result.ExitCode | Should -Be 1
            $script:Result.Stderr | Should -Match 'hotshot: cannot reserve a screenshot file in <redacted> \(UnauthorizedAccessException\)'
            $script:Result.Stdout | Should -BeNullOrEmpty
        }

        It 'does not leak the screenshot folder path into the error' {
            $script:Result.Stderr | Should -Not -Match ([regex]::Escape($script:ShotDir))
        }

        It 'stops before saving, touching the clipboard or typing' {
            (Read-StubCallLog | ForEach-Object { $_.fn }) |
                Should -Be @('Start-Process', 'Wait-HotshotClipboardImage', 'Get-HotshotShotPath', 'Show-HotshotFailureNotification', 'Add-HotshotDiagnosticLog')
        }

        It 'raises a user notification with the redacted failure message' {
            $notify = Get-StubCall 'Show-HotshotFailureNotification'
            $notify.Count | Should -Be 1
            $notify[0].Message | Should -Be 'cannot reserve a screenshot file in <redacted> (UnauthorizedAccessException)'
        }
    }

    # The save error must go through the same redaction as the reservation
    # error: System.Drawing.Common's Image.Save names the directory and the
    # file when the folder vanished between reservation and save.
    Context 'screenshot file cannot be saved' {
        BeforeAll {
            New-CaptureFixture
            $script:Result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage -SaveFails
        }

        AfterAll { Remove-CaptureFixture }

        It 'exits 1 with a hotshot-prefixed error naming the failure type' {
            $script:Result.ExitCode | Should -Be 1
            $script:Result.Stderr | Should -Match 'hotshot: could not save screenshot in <redacted> \(DirectoryNotFoundException\)'
            $script:Result.Stdout | Should -BeNullOrEmpty
        }

        It 'does not leak the screenshot folder path or the .NET message into the error' {
            $script:Result.Stderr | Should -Not -Match ([regex]::Escape($script:ShotDir))
            $script:Result.Stderr | Should -Not -Match 'does not exist'
        }

        It 'removes the empty reservation and stops before the clipboard or typing' {
            Test-Path -LiteralPath $script:ExpectedShot | Should -BeFalse
            (Read-StubCallLog | ForEach-Object { $_.fn }) |
                Should -Be @('Start-Process', 'Wait-HotshotClipboardImage', 'Get-HotshotShotPath', 'Image.Save', 'Show-HotshotFailureNotification', 'Add-HotshotDiagnosticLog')
        }

        It 'raises a user notification with the redacted failure message' {
            $notify = Get-StubCall 'Show-HotshotFailureNotification'
            $notify.Count | Should -Be 1
            $notify[0].Message | Should -Be 'could not save screenshot in <redacted> (DirectoryNotFoundException)'
        }
    }
}

Describe 'hotshot-capture.ps1 runs that vary arguments or fixtures' {
    # Each It here changes the arguments, the environment or the fixture the
    # run sees, so every one runs the script in its own child shell against
    # its own fixture - these cannot share a BeforeAll run (issue #573).
    BeforeEach { New-CaptureFixture }
    AfterEach { Remove-CaptureFixture }

    It 'passes the plain CLI classification through unchanged' {
        $result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage -Cli 'plain'
        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        (Get-StubCall 'Get-HotshotTypedText')[0].Cli | Should -Be 'plain'
        (Get-StubCall 'Invoke-HotshotInjection')[0].Text | Should -Be "[typed:plain:$script:ExpectedShot] "
        $result.Stderr | Should -Match 'hotshot \[INFO\] terminal\.cli_detected: cli=plain'
        (Get-StubCall 'Add-HotshotDiagnosticLog')[0].Line | Should -Be 'hotshot [INFO] terminal.cli_detected: cli=plain'
    }

    It 'forwards -NoType to the injection step and still saves and prints the path' {
        $result = Invoke-CaptureScript -Arguments "-NoType -Dir `"$script:ShotDir`"" -WithImage
        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        $result.Stdout[-1] | Should -Be $script:ExpectedShot
        Test-Path $script:ExpectedShot | Should -BeTrue
        $inject = Get-StubCall 'Invoke-HotshotInjection'
        $inject.Count | Should -Be 1
        $inject[0].NoType | Should -BeTrue
    }

    It 'defaults -Dir to HOTSHOT_DIR when the environment variable is set' {
        $envDir = Join-Path $script:TempRoot 'from-env'
        $env:HOTSHOT_DIR = $envDir
        $result = Invoke-CaptureScript -WithImage
        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        $result.Stdout[-1] | Should -Be (Join-Path $envDir 'hotshot-stub.png')
        Test-Path (Join-Path $envDir 'hotshot-stub.png') | Should -BeTrue
    }

    It 'prefers an explicit -Dir over HOTSHOT_DIR' {
        $env:HOTSHOT_DIR = Join-Path $script:TempRoot 'from-env'
        $result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage
        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        $result.Stdout[-1] | Should -Be $script:ExpectedShot
        Test-Path (Join-Path $script:TempRoot 'from-env') | Should -BeFalse
    }

    # MyPictures is unknown (empty) on non-Windows hosts, where the default is meaningless.
    It 'defaults -Dir to the MyPictures hotshot folder when HOTSHOT_DIR is unset' -Skip:(-not [Environment]::GetFolderPath('MyPictures')) {
        $picturesDir = Join-Path ([Environment]::GetFolderPath('MyPictures')) 'hotshot'
        $expected = Join-Path $picturesDir 'hotshot-stub.png'
        try {
            $result = Invoke-CaptureScript -WithImage
            $result.ExitCode | Should -Be 0 -Because $result.Stderr
            $result.Stdout[-1] | Should -Be $expected
            (Get-StubCall 'Get-HotshotShotPath')[0].Dir | Should -Be $picturesDir
        } finally {
            # Only the marker file: a developer's real Pictures\hotshot stays intact.
            Remove-Item -Force -ErrorAction SilentlyContinue $expected
        }
    }

    It 'accepts an existing screenshot directory and preserves its contents' {
        New-Item -ItemType Directory -Force -Path $script:ShotDir | Out-Null
        $existingFile = Join-Path $script:ShotDir 'existing.png'
        Set-Content -LiteralPath $existingFile -Value 'existing-screenshot'
        $result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage
        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        $result.Stdout[-1] | Should -Be $script:ExpectedShot
        Test-Path -LiteralPath $script:ExpectedShot | Should -BeTrue
        Get-Content -LiteralPath $existingFile | Should -Be 'existing-screenshot'
    }

    It 'shows the folder in the directory creation error when HOTSHOT_VERBOSE_LOGGING=1' {
        Set-Content -LiteralPath (Split-Path -Parent $script:ShotDir) -Value 'blocking-file'
        $env:HOTSHOT_VERBOSE_LOGGING = '1'
        $result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage
        $result.ExitCode | Should -Be 1
        $unwrapped = $result.Stderr -replace '\r?\n\s*(\|\s?)?', ''
        $unwrapped | Should -Match 'hotshot: cannot create screenshot directory\s*'
        $unwrapped | Should -Match ([regex]::Escape($script:ShotDir))
        $unwrapped | Should -Match '\(IOException\)'
        $unwrapped | Should -Not -Match '<redacted>|already\s*exists'
    }

    It 'shows the folder in the reservation error when HOTSHOT_VERBOSE_LOGGING=1' {
        $env:HOTSHOT_VERBOSE_LOGGING = '1'
        $result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage -ReserveFails
        $result.ExitCode | Should -Be 1
        # The redirected ConciseView error wraps the long temp path onto
        # continuation lines prefixed with a '| ' gutter (the break can land
        # right after "in"), so unwrap once and assert on the joined message.
        $unwrapped = $result.Stderr -replace '\r?\n\s*(\|\s?)?', ''
        $unwrapped | Should -Match 'hotshot: cannot reserve a screenshot file in\s*'
        $unwrapped | Should -Match ([regex]::Escape($script:ShotDir))
        $unwrapped | Should -Not -Match 'cannot reserve a screenshot file in\s*<redacted>'
    }

    It 'shows the folder and the .NET message in the save error when HOTSHOT_VERBOSE_LOGGING=1' {
        $env:HOTSHOT_VERBOSE_LOGGING = '1'
        $result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage -SaveFails
        $result.ExitCode | Should -Be 1
        $unwrapped = $result.Stderr -replace '\r?\n\s*(\|\s?)?', ''
        $unwrapped | Should -Match 'hotshot: could not save screenshot in\s*'
        $unwrapped | Should -Match ([regex]::Escape($script:ShotDir))
        $unwrapped | Should -Match 'DirectoryNotFoundException:.*does not exist'
        $unwrapped | Should -Not -Match '<redacted>'
    }

    It 'fails before launching the overlay when HotshotCapture.psm1 is not next to the script (#119)' {
        Remove-Item (Join-Path $script:TempRoot 'HotshotCapture.psm1')
        $result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage
        $result.ExitCode | Should -Not -Be 0
        $result.Stderr | Should -Match 'HotshotCapture\.psm1'
        (Get-StubCall 'Start-Process').Count | Should -Be 0
        Test-Path $script:ShotDir | Should -BeFalse
    }
}

Describe 'hotshot-capture.ps1 version and update commands (#543)' {
    BeforeEach {
        $script:TempRoot = Join-Path ([IO.Path]::GetTempPath()) ('hotshot-capture-e2e-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Force -Path $script:TempRoot | Out-Null
        Copy-Item $script:CaptureSrc (Join-Path $script:TempRoot 'hotshot-capture.ps1')
        Set-Content -Path (Join-Path $script:TempRoot 'HotshotCapture.psm1') -Value $script:StubModule
        $env:HOTSHOT_TEST_SCRIPT = Join-Path $script:TempRoot 'hotshot-capture.ps1'
        $env:HOTSHOT_TEST_LOG = Join-Path $script:TempRoot 'calls.jsonl'
        $script:StderrFile = Join-Path $script:TempRoot 'stderr.txt'
        $script:ShotDir = Join-Path $script:TempRoot 'nested' 'shots'
        $script:ExpectedShot = Join-Path $script:ShotDir 'hotshot-stub.png'
        # The version commands pass no -Dir, so keep the entry script's
        # default off the runner's Pictures folder.
        $env:HOTSHOT_DIR = Join-Path $script:TempRoot 'shots'
    }

    AfterEach {
        Remove-Item Env:HOTSHOT_TEST_SCRIPT, Env:HOTSHOT_TEST_LOG, Env:HOTSHOT_TEST_MSI_VERSION, `
            Env:HOTSHOT_TEST_LATEST, Env:HOTSHOT_TEST_LATEST_FAIL, Env:HOTSHOT_TEST_UPDATE_EXIT, Env:HOTSHOT_DIR -ErrorAction SilentlyContinue
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:TempRoot
    }

    It '-Version prints the placeholder of a checkout copy and runs no capture step' {
        $result = Invoke-CaptureScript -Arguments '-Version'

        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        $result.Stdout[-1] | Should -Be 'hotshot dev'
        $calls = Read-StubCallLog
        $calls.Count | Should -Be 1
        $calls[0].fn | Should -Be 'Get-HotshotInstalledVersion'
        $calls[0].ScriptVersion | Should -Be 'dev'
    }

    It '-Version reports the version the module resolves for an MSI install' {
        $env:HOTSHOT_TEST_MSI_VERSION = '0.3.1'
        $result = Invoke-CaptureScript -Arguments '-Version'

        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        $result.Stdout[-1] | Should -Be 'hotshot 0.3.1'
    }

    It '-CheckUpdate prints the message for the resolved versions' {
        $env:HOTSHOT_TEST_LATEST = '0.3.2'
        $result = Invoke-CaptureScript -Arguments '-CheckUpdate'

        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        $result.Stdout[-1] | Should -Be 'update-message:current=dev latest=0.3.2'
        $release = Get-StubCall 'Get-HotshotLatestRelease'
        $release.Count | Should -Be 1
        $release[0].ApiUrl | Should -Be 'https://api.github.com/repos/hivecommons/hotshot/releases/latest'
    }

    It '-CheckUpdate exits 1 with a hotshot error when the release cannot be read' {
        $env:HOTSHOT_TEST_LATEST_FAIL = '1'
        $result = Invoke-CaptureScript -Arguments '-CheckUpdate'

        $result.ExitCode | Should -Be 1
        $result.Stderr | Should -Match 'hotshot: could not read the latest release from https://api\.github\.com/repos/hivecommons/hotshot/releases/latest'
    }

    It '-Update hands the running script, its module and the placeholder to the updater' {
        $env:HOTSHOT_TEST_UPDATE_EXIT = '1'
        $result = Invoke-CaptureScript -Arguments '-Update'

        $result.ExitCode | Should -Be 1
        $update = Get-StubCall 'Invoke-HotshotUpdate'
        $update.Count | Should -Be 1
        $update[0].ScriptPath | Should -Be $env:HOTSHOT_TEST_SCRIPT
        $update[0].ModulePath | Should -Be (Join-Path $script:TempRoot 'HotshotCapture.psm1')
        $update[0].ScriptVersion | Should -Be 'dev'
    }

    It '-Update propagates a successful updater exit code' {
        $env:HOTSHOT_TEST_UPDATE_EXIT = '0'
        $result = Invoke-CaptureScript -Arguments '-Update'

        $result.ExitCode | Should -Be 0 -Because $result.Stderr
    }

    It 'a capture run makes no version call at all (the hotkey contacts no network)' {
        $result = Invoke-CaptureScript -Arguments "-Dir `"$script:ShotDir`"" -WithImage -Cli 'claude'
        $result.ExitCode | Should -Be 0 -Because $result.Stderr
        Get-StubCall 'Get-HotshotLatestRelease' | Should -BeNullOrEmpty
        Get-StubCall 'Invoke-HotshotUpdate' | Should -BeNullOrEmpty
        Get-StubCall 'Get-HotshotInstalledVersion' | Should -BeNullOrEmpty
    }
}
