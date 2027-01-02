BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..' 'HotshotCapture.psm1') -Force
    # The module functions mirror diagnostics into a local log (issue #414).
    # Point the whole suite at a temp file so no test writes to the real
    # LOCALAPPDATA, and restore the original environment afterwards.
    $script:SuiteLogDir = New-Item -ItemType Directory -Force -Path (Join-Path ([IO.Path]::GetTempPath()) ('hotshot-tests-' + [guid]::NewGuid()))
    $script:OrigLogFile = $env:HOTSHOT_LOG_FILE
    $script:SuiteLogFile = Join-Path $script:SuiteLogDir 'capture.log'
    $env:HOTSHOT_LOG_FILE = $script:SuiteLogFile

    # Shared fixtures for the update commands (#543): a temp install folder
    # holding the real entry script stamped with a release, the real module, and
    # injectable collaborators that stand in for the network, the archive, the
    # child -Version probe and msiexec. Nothing here touches the real registry,
    # %LOCALAPPDATA% or the network.
    $script:FixtureWindowsDir = Split-Path -Parent $PSScriptRoot
    function New-HotshotUpdateFixture {
        param(
            [string]$InstalledVersion = '0.3.1',
            [switch]$Ahk
        )
        $fixture = @{ TempRoot = (New-Item -ItemType Directory -Force -Path (Join-Path ([IO.Path]::GetTempPath()) ('hotshot-update-tests-' + [guid]::NewGuid()))).FullName }
        $windowsDir = $script:FixtureWindowsDir
        $fixture.InstallDir = Join-Path $fixture.TempRoot 'installed'
        New-Item -ItemType Directory -Force -Path $fixture.InstallDir | Out-Null
        $text = Set-HotshotVersionStamp -Text ([System.IO.File]::ReadAllText((Join-Path $windowsDir 'hotshot-capture.ps1'))) -Version $InstalledVersion
        $fixture.ScriptPath = Join-Path $fixture.InstallDir 'hotshot-capture.ps1'
        [System.IO.File]::WriteAllText($fixture.ScriptPath, $text)
        $fixture.ModulePath = Join-Path $fixture.InstallDir 'HotshotCapture.psm1'
        Copy-Item (Join-Path $windowsDir 'HotshotCapture.psm1') $fixture.ModulePath
        if ($Ahk) { Copy-Item (Join-Path $windowsDir 'hotshot.ahk') (Join-Path $fixture.InstallDir 'hotshot.ahk') }

        $fixture.Out = [System.Collections.ArrayList]::new()
        $fixture.Err = [System.Collections.ArrayList]::new()
        $fixture.Downloads = [System.Collections.ArrayList]::new()
        $fixture.Probes = [System.Collections.ArrayList]::new()
        $fixture.ProbeOutput = 'hotshot 0.3.2'
        $fixture.ScriptVersion = '0.3.1'
        $fixture.MsiRuns = [System.Collections.ArrayList]::new()
        $fixture.MsiExitCode = 0
        $fixture.LatestVersion = '0.3.2'
        $fixture.MsiUrl = 'https://example/hotshot-0.3.2-x64.msi'
        $fixture.MsiSha256Url = 'https://example/hotshot-0.3.2-x64.msi.sha256'
        $fixture.MsiInstalled = $false
        $fixture.MsiVersion = '0.3.1'
        $fixture.MsiMachine = $false
        $fixture.Sha256 = ''
        $fixture.FakeMsi = $null
        $fixture.FakeMsiHash = ''

        # The fake "release archive": the real windows scripts, laid out the way
        # Expand-Archive leaves GitHub's source zip (a release-named root).
        $fixture.ExpandArchive = {
            param([string]$Zip, [string]$Destination)
            $win = Join-Path (Join-Path $Destination 'hotshot-0.3.2') 'windows'
            New-Item -ItemType Directory -Force -Path $win | Out-Null
            Copy-Item (Join-Path $script:FixtureWindowsDir 'hotshot-capture.ps1') $win
            Copy-Item (Join-Path $script:FixtureWindowsDir 'HotshotCapture.psm1') $win
            Copy-Item (Join-Path $script:FixtureWindowsDir 'hotshot.ahk') $win
        }
        return $fixture
    }

    # One driver for every Invoke-HotshotUpdate test, so the collaborator
    # table exists once instead of once per Describe: it reads the current
    # fixture ($script:Fixture, rebuilt by each Describe's BeforeEach), a
    # Describe shapes the update by setting fixture fields (MsiInstalled,
    # MsiExitCode, FakeMsi, ...) before the call, and a test replaces any
    # single collaborator by passing it in $Overrides.
    function Invoke-FixtureUpdate {
        param([hashtable]$Overrides = @{})
        $f = $script:Fixture
        $update = @{
            ScriptPath      = $f.ScriptPath
            ModulePath      = $f.ModulePath
            ScriptVersion   = $f.ScriptVersion
            TimeoutSec      = 6
            GetMsiInstall   = { [pscustomobject]@{ Installed = $script:Fixture.MsiInstalled; Version = $script:Fixture.MsiVersion; Machine = $script:Fixture.MsiMachine } }
            GetLatestRelease = {
                param([string]$Url, [int]$Timeout)
                [pscustomobject]@{ Version = $script:Fixture.LatestVersion; MsiUrl = $script:Fixture.MsiUrl; MsiSha256Url = $script:Fixture.MsiSha256Url }
            }
            DownloadFile    = {
                param([string]$Url, [string]$OutFile, [int]$Timeout)
                [void]$script:Fixture.Downloads.Add($Url)
                if ($script:Fixture.FakeMsi) {
                    if ($Url -like '*.sha256') {
                        $hash = $script:Fixture.FakeMsiHash
                        if ($script:Fixture.Sha256) { $hash = $script:Fixture.Sha256 }
                        Set-Content -Path $OutFile -Value "$hash  hotshot-0.3.2-x64.msi"
                    } else {
                        Copy-Item -LiteralPath $script:Fixture.FakeMsi -Destination $OutFile
                    }
                } else {
                    Set-Content -Path $OutFile -Value 'fake-download'
                }
            }
            ExpandArchive   = $f.ExpandArchive
            RunScript       = {
                param([string]$Path)
                [void]$script:Fixture.Probes.Add($Path)
                [pscustomobject]@{ ExitCode = 0; Output = $script:Fixture.ProbeOutput }
            }
            RunMsi          = {
                param([string]$MsiPath, [switch]$Uninstall)
                if ($script:Fixture.FakeMsi) {
                    $verb = 'i'
                    if ($Uninstall) { $verb = 'x' }
                    [void]$script:Fixture.MsiRuns.Add("${verb}:$MsiPath")
                    # A successful install is what flips the recorded version.
                    if (-not $Uninstall -and $script:Fixture.MsiExitCode -eq 0) { $script:Fixture.MsiVersion = $script:Fixture.LatestVersion }
                }
                return $script:Fixture.MsiExitCode
            }
            WriteOut        = { param([string]$Line) [void]$script:Fixture.Out.Add($Line) }
            WriteErr        = { param([string]$Line) [void]$script:Fixture.Err.Add($Line) }
            TempRoot        = (Join-Path $f.TempRoot 'work')
        }
        foreach ($key in $Overrides.Keys) { $update[$key] = $Overrides[$key] }
        Invoke-HotshotUpdate @update
    }
}

AfterAll {
    if ($null -ne $script:OrigLogFile) { $env:HOTSHOT_LOG_FILE = $script:OrigLogFile } else { Remove-Item Env:HOTSHOT_LOG_FILE -ErrorAction SilentlyContinue }
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:SuiteLogDir
}

Describe 'Get-TargetCli' {
    BeforeEach {
        Mock Get-CimInstance -ModuleName HotshotCapture {
            @(
                [pscustomobject]@{ ProcessId = 100; ParentProcessId = 0; Name = 'WindowsTerminal.exe'; CommandLine = 'wt.exe' }
                [pscustomobject]@{ ProcessId = 200; ParentProcessId = 100; Name = $script:ChildName; CommandLine = $script:ChildCommandLine }
                [pscustomobject]@{ ProcessId = 300; ParentProcessId = 200; Name = $script:GrandchildName; CommandLine = $script:GrandchildCommandLine }
            )
        }
    }

    It 'matches the shared contract fixtures' {
        $fixtures = Get-Content -Raw (Join-Path $PSScriptRoot '..' '..' 'contract' 'ai-cli-fixtures.json') | ConvertFrom-Json
        $fixtures.cases.Count | Should -BeGreaterThan 0
        foreach ($case in $fixtures.cases) {
            # Each leaf becomes a sibling process under the terminal (pid 100).
            $script:FixtureLeaves = @($case.leaves)
            Mock Get-CimInstance -ModuleName HotshotCapture {
                $procs = @([pscustomobject]@{ ProcessId = 100; ParentProcessId = 0; Name = 'WindowsTerminal.exe'; CommandLine = 'wt.exe' })
                $n = 200
                foreach ($leaf in $script:FixtureLeaves) {
                    $procs += [pscustomobject]@{ ProcessId = $n; ParentProcessId = 100; Name = 'node.exe'; CommandLine = $leaf }
                    $n++
                }
                $procs
            }
            (Get-TargetCli 100) | Should -Be $case.expect -Because $case.name
        }
    }

    It 'recognises exactly the contract kinds names (no implementation-only names)' {
        # The reverse direction of the fixture replay above: a contract name
        # missing from Get-TargetCli fails the replay, but a name added to
        # Get-TargetCli without a contract edit classifies on Windows and
        # nowhere else — no fixture catches it, because the fixtures only
        # carry contract names. The names compared against $nameLeaf/$leaf
        # must be exactly contract/ai-cli-targets.json's kinds[].names[].
        $module = Get-Content -Raw (Join-Path $PSScriptRoot '..' 'HotshotCapture.psm1')
        $implNames = @(
            $module -split "`n" |
                Where-Object { $_ -match '\$(nameLeaf|leaf) -(eq|in)' } |
                ForEach-Object { [regex]::Matches($_, "'([a-z0-9-]+)'") } |
                ForEach-Object { $_.Groups[1].Value } |
                Sort-Object -Unique
        )
        $contract = Get-Content -Raw (Join-Path $PSScriptRoot '..' '..' 'contract' 'ai-cli-targets.json') | ConvertFrom-Json
        $contractNames = @(
            $contract.kinds.PSObject.Properties.Value |
                ForEach-Object { $_.names } |
                Sort-Object -Unique
        )
        $implNames | Should -Be $contractNames -Because 'a name added to Get-TargetCli must be added to contract/ai-cli-targets.json (and the fixtures) first'
    }

    It 'returns unknown without a root process id' {
        Get-TargetCli 0 | Should -Be 'unknown'
    }

    It 'detects claude by process name' {
        $script:ChildName = 'claude.exe'
        $script:ChildCommandLine = 'claude'
        $script:GrandchildName = 'pwsh.exe'
        $script:GrandchildCommandLine = 'pwsh'

        Get-TargetCli 100 | Should -Be 'claude'
    }

    It 'detects claude-code by process name alone' {
        # The contract matches process names with the same leaf rule as argv
        # tokens, so the claude-code.exe spelling must classify without any
        # help from the command line (here: none is even reported).
        $script:ChildName = 'claude-code.exe'
        $script:ChildCommandLine = $null
        $script:GrandchildName = 'pwsh.exe'
        $script:GrandchildCommandLine = 'pwsh'

        Get-TargetCli 100 | Should -Be 'claude'
    }

    It 'detects claude-code from a descendant command line' {
        $script:ChildName = 'node.exe'
        $script:ChildCommandLine = 'node C:\Tools\claude-code.cmd'
        $script:GrandchildName = 'pwsh.exe'
        $script:GrandchildCommandLine = 'pwsh'

        Get-TargetCli 100 | Should -Be 'claude'
    }

    It 'detects plain-path CLIs from descendants' {
        $script:ChildName = 'pwsh.exe'
        $script:ChildCommandLine = 'pwsh'
        $script:GrandchildName = 'node.exe'
        $script:GrandchildCommandLine = 'node C:\Tools\copilot.cmd'

        Get-TargetCli 100 | Should -Be 'plain'
    }

    It 'detects Gemini CLI by process name and by argv leaf' {
        $script:ChildName = 'gemini.exe'
        $script:ChildCommandLine = 'gemini'
        $script:GrandchildName = 'pwsh.exe'
        $script:GrandchildCommandLine = 'pwsh'
        Get-TargetCli 100 | Should -Be 'gemini'

        $script:ChildName = 'pwsh.exe'
        $script:ChildCommandLine = 'pwsh'
        $script:GrandchildName = 'node.exe'
        foreach ($cmd in @('node C:\Tools\gemini.js', 'C:\Tools\gemini.cmd', 'node C:\Tools\gemini.mjs')) {
            $script:GrandchildCommandLine = $cmd
            Get-TargetCli 100 | Should -Be 'gemini'
        }
    }

    It 'returns plain when Gemini CLI shares a tree with copilot or claude' {
        $script:ChildName = 'gemini.exe'
        $script:ChildCommandLine = 'gemini'
        $script:GrandchildName = 'copilot.exe'
        $script:GrandchildCommandLine = 'copilot'
        Get-TargetCli 100 | Should -Be 'plain'

        $script:GrandchildName = 'claude.exe'
        $script:GrandchildCommandLine = 'claude'
        Get-TargetCli 100 | Should -Be 'plain'
    }

    It 'prefers the escaped path when both claude and plain CLIs are present' {
        $script:ChildName = 'aider.exe'
        $script:ChildCommandLine = 'aider'
        $script:GrandchildName = 'claude.exe'
        $script:GrandchildCommandLine = 'claude'

        Get-TargetCli 100 | Should -Be 'plain'
    }

    It 'returns plain for sibling claude and copilot tabs under one terminal' {
        Mock Get-CimInstance -ModuleName HotshotCapture {
            @(
                [pscustomobject]@{ ProcessId = 100; ParentProcessId = 0; Name = 'WindowsTerminal.exe'; CommandLine = 'wt.exe' }
                [pscustomobject]@{ ProcessId = 200; ParentProcessId = 100; Name = 'claude.exe'; CommandLine = 'claude' }
                [pscustomobject]@{ ProcessId = 300; ParentProcessId = 100; Name = 'copilot.exe'; CommandLine = 'copilot' }
            )
        }

        Get-TargetCli 100 | Should -Be 'plain'
    }

    It 'does not treat a CLAUDE.md document argument as the claude CLI' {
        $script:ChildName = 'copilot.exe'
        $script:ChildCommandLine = 'copilot'
        $script:GrandchildName = 'cmd.exe'
        $script:GrandchildCommandLine = 'type CLAUDE.md'

        Get-TargetCli 100 | Should -Be 'plain'
    }

    It 'does not treat a claude path segment as the claude CLI' {
        $script:ChildName = 'node.exe'
        $script:ChildCommandLine = 'node C:\Users\bob\claude\tool.js'
        $script:GrandchildName = 'conhost.exe'
        $script:GrandchildCommandLine = 'conhost'

        Get-TargetCli 100 | Should -Be 'unknown'
    }

    It 'does not treat a copilot.md argument as a plain CLI' {
        $script:ChildName = 'vim.exe'
        $script:ChildCommandLine = 'vim copilot.md'
        $script:GrandchildName = 'conhost.exe'
        $script:GrandchildCommandLine = 'conhost'

        Get-TargetCli 100 | Should -Be 'unknown'
    }

    It 'does not treat a copilot path segment as a plain CLI' {
        $script:ChildName = 'run.exe'
        $script:ChildCommandLine = 'C:\projects\copilot\run.exe'
        $script:GrandchildName = 'conhost.exe'
        $script:GrandchildCommandLine = 'conhost'

        Get-TargetCli 100 | Should -Be 'unknown'
    }

    It 'returns unknown when no known CLI is found' {
        $script:ChildName = 'pwsh.exe'
        $script:ChildCommandLine = 'pwsh'
        $script:GrandchildName = 'vim.exe'
        $script:GrandchildCommandLine = 'vim README.md'

        Get-TargetCli 100 | Should -Be 'unknown'
    }

    It 'rejects substring lookalikes (macOS whole-token parity)' {
        # Parity with HotshotCore.classifyCommands: only an exact CLI name may
        # pick an injection format — "claudette"/"claude2" must not classify.
        $script:ChildName = 'claudette.exe'
        $script:ChildCommandLine = 'C:\Tools\claudette.exe'
        $script:GrandchildName = 'node.exe'
        $script:GrandchildCommandLine = 'node C:\Tools\claude2.cmd'

        Get-TargetCli 100 | Should -Be 'unknown'
    }

    It 'does not classify a plain CLI from a filename argument lookalike' {
        $script:ChildName = 'vim.exe'
        $script:ChildCommandLine = 'vim copilot-notes.md'
        $script:GrandchildName = 'pwsh.exe'
        $script:GrandchildCommandLine = 'pwsh'

        Get-TargetCli 100 | Should -Be 'unknown'
    }

    It 'detects claude from a quoted command line path' {
        $script:ChildName = 'node.exe'
        $script:ChildCommandLine = '"C:\Program Files\claude tools\claude.cmd" --resume'
        $script:GrandchildName = 'pwsh.exe'
        $script:GrandchildCommandLine = 'pwsh'

        Get-TargetCli 100 | Should -Be 'claude'
    }

    It 'does not treat a quoted claude <x> directory argument as claude' {
        $script:ChildName = 'copilot.exe'
        $script:ChildCommandLine = 'copilot.exe --add-dir "C:\Users\me\claude projects"'
        $script:GrandchildName = 'pwsh.exe'
        $script:GrandchildCommandLine = 'pwsh'

        Get-TargetCli 100 | Should -Be 'plain'
    }

    It 'returns unknown for a script under a quoted claude <x> directory' {
        $script:ChildName = 'node.exe'
        $script:ChildCommandLine = 'node "C:\Users\me\claude projects\tool.js"'
        $script:GrandchildName = 'pwsh.exe'
        $script:GrandchildCommandLine = 'pwsh'

        Get-TargetCli 100 | Should -Be 'unknown'
    }

    It 'warns cli.detection_unavailable when the process query fails' {
        Mock Get-CimInstance -ModuleName HotshotCapture {
            Write-Error -Message 'Access denied' -ErrorId 'HRESULT 0x80041003' -ErrorAction SilentlyContinue
        }
        Mock Write-HotshotDiagnostic -ModuleName HotshotCapture {}
        Get-TargetCli 100 | Should -Be 'unknown'
        Should -Invoke Write-HotshotDiagnostic -ModuleName HotshotCapture -Times 1 -Exactly -ParameterFilter {
            $Severity -eq 'WARN' -and $Event -eq 'cli.detection_unavailable' -and
            $Detail -like 'Win32_Process query failed: HRESULT 0x80041003*'
        }
    }

    It 'warns cli.detection_unavailable when the process query returns nothing' {
        Mock Get-CimInstance -ModuleName HotshotCapture { @() }
        Mock Write-HotshotDiagnostic -ModuleName HotshotCapture {}
        Get-TargetCli 100 | Should -Be 'unknown'
        Should -Invoke Write-HotshotDiagnostic -ModuleName HotshotCapture -Times 1 -Exactly -ParameterFilter {
            $Detail -eq 'Win32_Process query failed: no processes returned'
        }
    }

    It 'returns unknown when Get-CimInstance yields no processes' {
        Mock Get-CimInstance -ModuleName HotshotCapture { @() }

        Get-TargetCli 100 | Should -Be 'unknown'
    }

    It 'tolerates processes with a null Name and CommandLine' {
        # Win32_Process reports CommandLine (and sometimes Name) as $null for
        # protected or elevated processes the caller cannot inspect. The walk
        # must not throw on those rows and must still classify descendants.
        Mock Get-CimInstance -ModuleName HotshotCapture {
            @(
                [pscustomobject]@{ ProcessId = 100; ParentProcessId = 0; Name = 'WindowsTerminal.exe'; CommandLine = $null }
                [pscustomobject]@{ ProcessId = 200; ParentProcessId = 100; Name = $null; CommandLine = $null }
                [pscustomobject]@{ ProcessId = 300; ParentProcessId = 200; Name = 'node.exe'; CommandLine = 'node C:\Tools\aider.cmd' }
            )
        }

        Get-TargetCli 100 | Should -Be 'plain'
    }

    It 'classifies claude by Name when CommandLine is null' {
        Mock Get-CimInstance -ModuleName HotshotCapture {
            @(
                [pscustomobject]@{ ProcessId = 100; ParentProcessId = 0; Name = 'WindowsTerminal.exe'; CommandLine = 'wt.exe' }
                [pscustomobject]@{ ProcessId = 200; ParentProcessId = 100; Name = 'claude.exe'; CommandLine = $null }
            )
        }

        Get-TargetCli 100 | Should -Be 'claude'
    }

    It 'returns unknown when every walked process has null Name and CommandLine' {
        Mock Get-CimInstance -ModuleName HotshotCapture {
            @(
                [pscustomobject]@{ ProcessId = 100; ParentProcessId = 0; Name = $null; CommandLine = $null }
                [pscustomobject]@{ ProcessId = 200; ParentProcessId = 100; Name = $null; CommandLine = $null }
            )
        }

        Get-TargetCli 100 | Should -Be 'unknown'
    }

    It 'terminates on parent-pid cycles instead of looping forever' {
        # A stale ParentProcessId can point back into the walked tree (PIDs
        # are recycled on Windows); the seen-set must break the loop.
        Mock Get-CimInstance -ModuleName HotshotCapture {
            @(
                [pscustomobject]@{ ProcessId = 100; ParentProcessId = 200; Name = 'WindowsTerminal.exe'; CommandLine = 'wt.exe' }
                [pscustomobject]@{ ProcessId = 200; ParentProcessId = 100; Name = 'pwsh.exe'; CommandLine = 'pwsh' }
            )
        }

        Get-TargetCli 100 | Should -Be 'unknown'
    }
}

Describe 'Get-HotshotTypedText' {
    It 'matches the shared typing/refusal fixtures' {
        # contract/typed-text-fixtures.json pins the typing and refusal rules
        # the macOS app (typedScreenshotText), the Linux script (typed_text)
        # and this module each implement: the same path and CLI kind must
        # type the same text, or refuse (return ''), on all three. A null
        # expectation is a refusal.
        $fixtures = Get-Content -Raw (Join-Path $PSScriptRoot '..' '..' 'contract' 'typed-text-fixtures.json') | ConvertFrom-Json
        $fixtures.cases.Count | Should -BeGreaterThan 0
        foreach ($case in $fixtures.cases) {
            $actual = Get-HotshotTypedText -ShotPath $case.path -Cli $case.cli
            if ($null -eq $case.expect.windows) {
                $actual | Should -Be '' -Because $case.name
            } else {
                $actual | Should -Be $case.expect.windows -Because $case.name
            }
        }
    }

    It 'brackets paths for claude and unknown CLI targets' {
        Get-HotshotTypedText -ShotPath 'C:\Shots\one.png' -Cli claude | Should -Be '[C:\Shots\one.png] '
        Get-HotshotTypedText -ShotPath 'C:\Shots\one.png' -Cli unknown | Should -Be '[C:\Shots\one.png] '
    }

    It 'quotes plain CLI paths only when whitespace is present' {
        Get-HotshotTypedText -ShotPath 'C:\Shots\one.png' -Cli plain | Should -Be 'C:\Shots\one.png '
        Get-HotshotTypedText -ShotPath 'C:\My Shots\one.png' -Cli plain | Should -Be '"C:\My Shots\one.png" '
    }

    It 'always double-quotes the Gemini @path form, keeping spaces inside one pair of quotes' {
        Get-HotshotTypedText -ShotPath 'C:\Shots\one.png' -Cli gemini | Should -Be '@"C:\Shots\one.png" '
        Get-HotshotTypedText -ShotPath 'C:\My Shots\shot 1.png' -Cli gemini | Should -Be '@"C:\My Shots\shot 1.png" '
        Get-HotshotTypedText -ShotPath 'C:\Shots\a&b$c.png' -Cli gemini | Should -Be '@"C:\Shots\a&b$c.png" '
    }

    It 'refuses the Gemini form for a literal double quote' {
        Get-HotshotTypedText -ShotPath 'C:\Shots\a"b.png' -Cli gemini | Should -Be ''
    }

    It 'refuses paths containing control characters (macOS parity)' {
        foreach ($cli in @('claude', 'plain', 'gemini', 'unknown')) {
            Get-HotshotTypedText -ShotPath "C:\Shots\evil`r`n\one.png" -Cli $cli | Should -Be ''
            Get-HotshotTypedText -ShotPath "C:\Shots\evil`t\one.png" -Cli $cli | Should -Be ''
            Get-HotshotTypedText -ShotPath ("C:\Shots\evil" + [char]0x7F + "\one.png") -Cli $cli | Should -Be ''
            Get-HotshotTypedText -ShotPath ("C:\Shots\evil" + [char]0x2028 + "\one.png") -Cli $cli | Should -Be ''
            Get-HotshotTypedText -ShotPath ("C:\Shots\evil" + [char]0x2029 + "\one.png") -Cli $cli | Should -Be ''
        }
    }

    It 'refuses the bracketed form for shell metacharacters (macOS/Linux parity)' {
        foreach ($path in @('C:\Shots\a&calc.png', 'C:\Shots\$(id).png', 'C:\Shots\a;id.png', 'C:\Shots\`x`.png',
                'C:\Shots\a|b.png', 'C:\Shots\a!b.png', 'C:\Shots\a<b.png', 'C:\Shots\a>b.png')) {
            Get-HotshotTypedText -ShotPath $path -Cli claude | Should -Be ''
            Get-HotshotTypedText -ShotPath $path -Cli unknown | Should -Be ''
        }
    }

    It 'double-quotes the plain form for paths with shell metacharacters' {
        Get-HotshotTypedText -ShotPath 'C:\Shots\a&calc.png' -Cli plain | Should -Be '"C:\Shots\a&calc.png" '
        Get-HotshotTypedText -ShotPath 'C:\My Shots\a&b.png' -Cli plain | Should -Be '"C:\My Shots\a&b.png" '
        foreach ($path in @('C:\Shots\a;b.png', 'C:\Shots\a|b.png', 'C:\Shots\a<b.png', 'C:\Shots\a>b.png',
                'C:\Shots\a!b.png', 'C:\Shots\a(b).png', 'C:\Shots\a^b.png', 'C:\Shots\a%b.png')) {
            Get-HotshotTypedText -ShotPath $path -Cli plain | Should -Be ('"' + $path + '" ')
        }
    }

    It 'refuses the plain form for paths containing a literal double quote' {
        Get-HotshotTypedText -ShotPath 'C:\Shots\a"&calc.png' -Cli plain | Should -Be ''
    }

    It 'refuses the plain form for characters PowerShell interpolates inside double quotes' {
        Get-HotshotTypedText -ShotPath 'C:\Shots\$(id).png' -Cli plain | Should -Be ''
        Get-HotshotTypedText -ShotPath 'C:\Shots\$env.png' -Cli plain | Should -Be ''
        Get-HotshotTypedText -ShotPath 'C:\Shots\`x`.png' -Cli plain | Should -Be ''
        Get-HotshotTypedText -ShotPath 'C:\My Shots\a`nb.png' -Cli plain | Should -Be ''
    }
}

Describe 'ConvertTo-SendKeysEscaped' {
    It 'escapes SendKeys metacharacters' {
        ConvertTo-SendKeysEscaped -Text '+^%~(){}[]abc' | Should -Be '{+}{^}{%}{~}{(}{)}{{}{}}{[}{]}abc'
    }

    It 'leaves regular path characters untouched' {
        ConvertTo-SendKeysEscaped -Text 'C:\Shots\one.png ' | Should -Be 'C:\Shots\one.png '
    }
}

Describe 'Get-HotshotVerboseLogging' {
    AfterEach { Remove-Item Env:\HOTSHOT_VERBOSE_LOGGING -ErrorAction SilentlyContinue }

    It 'is disabled when the env var is unset' {
        Remove-Item Env:\HOTSHOT_VERBOSE_LOGGING -ErrorAction SilentlyContinue
        Get-HotshotVerboseLogging | Should -Be $false
    }

    It 'is enabled only by an exact "1"' {
        $env:HOTSHOT_VERBOSE_LOGGING = '1'
        Get-HotshotVerboseLogging | Should -Be $true
    }

    It 'rejects other truthy-looking values' {
        $env:HOTSHOT_VERBOSE_LOGGING = 'true'
        Get-HotshotVerboseLogging | Should -Be $false
    }
}

Describe 'Get-RedactedPath' {
    It 'redacts the path by default (issue #77: no paths in normal diagnostics)' {
        Get-RedactedPath -Path 'C:\Shots\one.png' -VerboseLogging $false | Should -Be '<redacted>'
    }

    It 'reveals the path when verbose diagnostics are requested' {
        Get-RedactedPath -Path 'C:\Shots\one.png' -VerboseLogging $true | Should -Be 'C:\Shots\one.png'
    }
}

Describe 'Format-HotshotDiagnostic' {
    It 'formats a stable event name and severity without detail' {
        Format-HotshotDiagnostic -Severity INFO -Event 'watcher.started' | Should -Be 'hotshot [INFO] watcher.started'
    }

    It 'appends detail when present' {
        Format-HotshotDiagnostic -Severity WARN -Event 'injection.control_chars_refused' -Detail 'path=<redacted>' |
            Should -Be 'hotshot [WARN] injection.control_chars_refused: path=<redacted>'
    }

    It 'omits the colon separator when detail is empty' {
        Format-HotshotDiagnostic -Severity ERROR -Event 'clipboard.rewrite_failed' | Should -Be 'hotshot [ERROR] clipboard.rewrite_failed'
    }
}

Describe 'ConvertTo-HotshotToastXml' {
    It 'builds a ToastGeneric template titled hotshot with the message as the body' {
        ConvertTo-HotshotToastXml -Message 'cannot create screenshot directory <redacted> (IOException)' | Should -Be `
            '<toast><visual><binding template="ToastGeneric"><text>hotshot</text><text>cannot create screenshot directory &lt;redacted&gt; (IOException)</text></binding></visual></toast>'
    }

    It 'escapes XML metacharacters so LoadXml cannot fail or re-parse the message' {
        # The message carries Get-RedactedPath's literal "<redacted>" and,
        # with verbose logging on, raw .NET error text; unescaped, LoadXml
        # would reject the document or swallow "<redacted>" as markup.
        ConvertTo-HotshotToastXml -Message 'a < b & c > "d" ''e''' | Should -Be `
            '<toast><visual><binding template="ToastGeneric"><text>hotshot</text><text>a &lt; b &amp; c &gt; &quot;d&quot; &apos;e&apos;</text></binding></visual></toast>'
    }

    It 'accepts an empty message' {
        ConvertTo-HotshotToastXml -Message '' | Should -Be `
            '<toast><visual><binding template="ToastGeneric"><text>hotshot</text><text></text></binding></visual></toast>'
    }
}

Describe 'Show-HotshotFailureNotification' {
    It 'passes the message to the toast collaborator and does not warn' {
        $script:Toasted = $null
        Show-HotshotFailureNotification -Message 'capture failed' `
            -ShowToast { param($m) $script:Toasted = $m } `
            -ShowFallback { param($m) throw 'fallback must not run' } -WarningVariable w -WarningAction SilentlyContinue

        $script:Toasted | Should -Be 'capture failed'
        $w | Should -BeNullOrEmpty
    }

    It 'falls back to the message box when the toast is unavailable' {
        $script:Toasted = $null
        $script:Boxed = $null
        Show-HotshotFailureNotification -Message 'capture failed' `
            -ShowToast { param($m) $script:Toasted = $m; throw 'no WinRT projection' } `
            -ShowFallback { param($m) $script:Boxed = $m } -WarningVariable w -WarningAction SilentlyContinue

        $script:Toasted | Should -Be 'capture failed'
        $script:Boxed | Should -Be 'capture failed'
        $w | Should -BeNullOrEmpty
    }

    It 'warns notify.user_failed when both channels fail, instead of throwing' {
        { Show-HotshotFailureNotification -Message 'capture failed' `
                -ShowToast { param($m) throw 'no WinRT projection' } `
                -ShowFallback { param($m) throw 'no desktop' } -WarningVariable w -WarningAction SilentlyContinue
            $script:Warnings = $w } | Should -Not -Throw

        $script:Warnings.Count | Should -Be 1
        "$($script:Warnings[0])" | Should -Be 'hotshot [WARN] notify.user_failed: RuntimeException'
    }

    It 'mirrors the notify.user_failed warning to the local log (issue #414)' {
        $script:NotifyLogFile = Join-Path $TestDrive ('notify-' + [guid]::NewGuid() + '.log')
        $env:HOTSHOT_LOG_FILE = $script:NotifyLogFile
        try {
            Show-HotshotFailureNotification -Message 'capture failed' `
                -ShowToast { param($m) throw 'no WinRT projection' } `
                -ShowFallback { param($m) throw 'no desktop' } -WarningAction SilentlyContinue
        } finally {
            $env:HOTSHOT_LOG_FILE = $script:SuiteLogFile
        }

        (Get-Content -LiteralPath $script:NotifyLogFile) | Should -Match '^\S+ run=\d{8}-\d{6}-\d+ hotshot \[WARN\] notify\.user_failed: RuntimeException$'
    }

    It 'adds the fallback exception message only with HOTSHOT_VERBOSE_LOGGING=1 (issue #494)' {
        $env:HOTSHOT_VERBOSE_LOGGING = '1'
        try {
            Show-HotshotFailureNotification -Message 'capture failed' `
                -ShowToast { param($m) throw 'no WinRT projection' } `
                -ShowFallback { param($m) throw 'no desktop' } -WarningVariable w -WarningAction SilentlyContinue
        } finally {
            $env:HOTSHOT_VERBOSE_LOGGING = $null
        }

        "$($w[0])" | Should -Be 'hotshot [WARN] notify.user_failed: RuntimeException: no desktop'
    }
}

# Issue #414: the shortcut and hotshot.ahk launch the capture script with a
# hidden window, so diagnostics must also land in a bounded local log.
Describe 'Get-HotshotLogPath' {
    BeforeEach {
        $script:OrigLocalAppData = $env:LOCALAPPDATA
    }

    AfterEach {
        $env:HOTSHOT_LOG_FILE = $script:SuiteLogFile
        if ($null -ne $script:OrigLocalAppData) { $env:LOCALAPPDATA = $script:OrigLocalAppData } else { Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue }
    }

    It 'prefers an explicit HOTSHOT_LOG_FILE' {
        $env:HOTSHOT_LOG_FILE = 'X:\Elsewhere\hotshot.log'
        Get-HotshotLogPath | Should -Be 'X:\Elsewhere\hotshot.log'
    }

    It 'defaults to LOCALAPPDATA\Hotshot\capture.log' {
        Remove-Item Env:HOTSHOT_LOG_FILE -ErrorAction SilentlyContinue
        $env:LOCALAPPDATA = 'C:\Users\u\AppData\Local'
        Get-HotshotLogPath | Should -Be 'C:\Users\u\AppData\Local\Hotshot\capture.log'
    }

    It 'returns nothing when neither HOTSHOT_LOG_FILE nor LOCALAPPDATA is set' {
        Remove-Item Env:HOTSHOT_LOG_FILE -ErrorAction SilentlyContinue
        Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue
        Get-HotshotLogPath | Should -BeNullOrEmpty
    }
}

Describe 'Add-HotshotDiagnosticLog' {
    BeforeEach {
        $script:OrigLocalAppData = $env:LOCALAPPDATA
        $script:LogDir = Join-Path $TestDrive ('log-' + [guid]::NewGuid())
        $script:LogFile = Join-Path $script:LogDir 'nested\capture.log'
        $env:HOTSHOT_LOG_FILE = $script:LogFile
    }

    AfterEach {
        $env:HOTSHOT_LOG_FILE = $script:SuiteLogFile
        if ($null -ne $script:OrigLocalAppData) { $env:LOCALAPPDATA = $script:OrigLocalAppData } else { Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue }
        Remove-Item Env:HOTSHOT_LOG_MAX_BYTES -ErrorAction SilentlyContinue
    }

    It 'appends the line verbatim and creates the folder' {
        Add-HotshotDiagnosticLog -Line 'hotshot [WARN] injection.focus_lost'

        Test-Path -LiteralPath $script:LogFile | Should -BeTrue
        (Get-Content -LiteralPath $script:LogFile) | Should -Match '^\S+ run=\d{8}-\d{6}-\d+ hotshot \[WARN\] injection\.focus_lost$'
    }

    It 'keeps only the newest half of the log once it outgrows the cap' {
        New-Item -ItemType Directory -Path (Split-Path -Parent $script:LogFile) -Force | Out-Null
        [System.IO.File]::WriteAllText($script:LogFile, '0123456789ABCDEFGH' + "`r`n")
        Add-HotshotDiagnosticLog -Line 'IJK' -MaxBytes 10

        # 20 existing bytes + 5 appended > 10 -> only the last 5 bytes remain.
        # The newest bytes (the end of the stamped line) survive the trim.
        (Get-Item -LiteralPath $script:LogFile).Length | Should -Be 5
        (Get-Content -LiteralPath $script:LogFile) | Should -Match 'K$'
    }

    It 'honours a numeric HOTSHOT_LOG_MAX_BYTES override' {
        New-Item -ItemType Directory -Path (Split-Path -Parent $script:LogFile) -Force | Out-Null
        [System.IO.File]::WriteAllText($script:LogFile, '0123456789ABCDEFGH' + "`r`n")
        $env:HOTSHOT_LOG_MAX_BYTES = '10'
        Add-HotshotDiagnosticLog -Line 'IJK'

        (Get-Item -LiteralPath $script:LogFile).Length | Should -Be 5
    }

    It 'ignores a non-numeric HOTSHOT_LOG_MAX_BYTES instead of failing the capture' {
        $env:HOTSHOT_LOG_MAX_BYTES = 'not-a-number'
        { Add-HotshotDiagnosticLog -Line 'hotshot [INFO] watcher.started' } | Should -Not -Throw
        Test-Path -LiteralPath $script:LogFile | Should -BeTrue
    }

    It 'treats a zero HOTSHOT_LOG_MAX_BYTES like an invalid value instead of wiping the log' {
        New-Item -ItemType Directory -Path (Split-Path -Parent $script:LogFile) -Force | Out-Null
        [System.IO.File]::WriteAllText($script:LogFile, '0123456789ABCDEFGH' + "`r`n")
        $env:HOTSHOT_LOG_MAX_BYTES = '0'
        Add-HotshotDiagnosticLog -Line 'IJK'

        # A 0-byte cap must not reach the trim branch: with $MaxBytes = 0 the
        # trim keeps Substring(Length), the empty string, so the log would be
        # wiped after every appended line. Zero falls back to the 65536
        # default, so both the pre-existing bytes and the new line survive.
        $text = [System.IO.File]::ReadAllText($script:LogFile)
        $text | Should -Match '0123456789ABCDEFGH'
        $text | Should -Match 'IJK'
    }

    It 'never throws when the sink cannot be created' {
        $blocker = Join-Path $TestDrive 'blocker.log'
        Set-Content -LiteralPath $blocker -Value 'a file, not a folder'
        $env:HOTSHOT_LOG_FILE = Join-Path $blocker 'sub\capture.log'

        { Add-HotshotDiagnosticLog -Line 'hotshot [WARN] clipboard.save_failed' } | Should -Not -Throw
    }

    It 'writes nothing when no log path is available' {
        Remove-Item Env:HOTSHOT_LOG_FILE -ErrorAction SilentlyContinue
        Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue

        { Add-HotshotDiagnosticLog -Line 'hotshot [WARN] clipboard.save_failed' } | Should -Not -Throw
        Test-Path -LiteralPath $script:LogFile | Should -BeFalse
    }
}

Describe 'Write-HotshotDiagnostic' {
    BeforeEach {
        $script:LogFile = Join-Path $TestDrive ('mirror-' + [guid]::NewGuid() + '.log')
        $env:HOTSHOT_LOG_FILE = $script:LogFile
    }

    AfterEach {
        $env:HOTSHOT_LOG_FILE = $script:SuiteLogFile
    }

    It 'warns with the formatted line and mirrors it to the local log' {
        Write-HotshotDiagnostic -Severity WARN -Event 'injection.focus_lost' -Detail 'SetForegroundWindow=False' `
            -WarningVariable w -WarningAction SilentlyContinue

        "$($w[0])" | Should -Be 'hotshot [WARN] injection.focus_lost: SetForegroundWindow=False'
        (Get-Content -LiteralPath $script:LogFile) | Should -Match '^\S+ run=\d{8}-\d{6}-\d+ hotshot \[WARN\] injection\.focus_lost: SetForegroundWindow=False$'
    }
}

Describe 'Wait-HotshotClipboardImage' {
    BeforeEach {
        $script:Seq = [System.Collections.Generic.Queue[uint32]]::new()
        $script:Clock = [datetime]'2026-01-01T00:00:00'
        $script:Deadline = $script:Clock.AddSeconds(60)
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:Now = { $script:Clock }
        $script:Sleep = { $script:Clock = $script:Clock.AddMilliseconds(250); $script:Calls.Add('sleep') }
        $script:GetSequence = { if ($script:Seq.Count -gt 0) { $script:Seq.Dequeue() } else { [uint32]7 } }
    }

    It 'returns the image on the first sequence change that carries one' {
        foreach ($n in 7, 7, 8) { $script:Seq.Enqueue($n) }
        $result = Wait-HotshotClipboardImage -SequenceBefore 7 -Deadline $script:Deadline `
            -GetSequence $script:GetSequence -Now $script:Now -Sleep $script:Sleep `
            -ContainsImage { $true } -GetImage { 'IMG' }

        $result | Should -Be 'IMG'
        $script:Calls.Count | Should -Be 3
    }

    It 'ignores a sequence change without an image and keeps waiting' {
        foreach ($n in 8, 9) { $script:Seq.Enqueue($n) }
        $script:HasImage = [System.Collections.Generic.Queue[bool]]::new()
        foreach ($b in $false, $true) { $script:HasImage.Enqueue($b) }
        $result = Wait-HotshotClipboardImage -SequenceBefore 7 -Deadline $script:Deadline `
            -GetSequence $script:GetSequence -Now $script:Now -Sleep $script:Sleep `
            -ContainsImage { $script:HasImage.Dequeue() } -GetImage { 'IMG' }

        $result | Should -Be 'IMG'
        $script:Calls.Count | Should -Be 2
    }

    It 'keeps waiting when the clipboard reports an image but GetImage returns nothing' {
        foreach ($n in 8, 9) { $script:Seq.Enqueue($n) }
        $script:Images = [System.Collections.Generic.Queue[object]]::new()
        $script:Images.Enqueue($null); $script:Images.Enqueue('IMG')
        $result = Wait-HotshotClipboardImage -SequenceBefore 7 -Deadline $script:Deadline `
            -GetSequence $script:GetSequence -Now $script:Now -Sleep $script:Sleep `
            -ContainsImage { $true } -GetImage { $script:Images.Dequeue() }

        $result | Should -Be 'IMG'
    }

    It 'returns $null at the deadline when the capture is cancelled (sequence never changes)' {
        $result = Wait-HotshotClipboardImage -SequenceBefore 7 -Deadline $script:Deadline `
            -GetSequence $script:GetSequence -Now $script:Now -Sleep $script:Sleep `
            -ContainsImage { throw 'must not be called' } -GetImage { throw 'must not be called' }

        $result | Should -BeNullOrEmpty
        $script:Calls.Count | Should -Be 240
    }

    It 'returns $null at the deadline when no image ever appears' {
        $result = Wait-HotshotClipboardImage -SequenceBefore 7 -Deadline $script:Deadline `
            -GetSequence { [uint32]8 } -Now $script:Now -Sleep $script:Sleep `
            -ContainsImage { $false } -GetImage { throw 'must not be called' }

        $result | Should -BeNullOrEmpty
    }

    It 'returns $null immediately when the deadline has already passed' {
        $result = Wait-HotshotClipboardImage -SequenceBefore 7 -Deadline $script:Clock.AddSeconds(-1) `
            -GetSequence $script:GetSequence -Now $script:Now -Sleep $script:Sleep `
            -ContainsImage { $true } -GetImage { 'IMG' }

        $result | Should -BeNullOrEmpty
        $script:Calls.Count | Should -Be 0
    }
}

Describe 'Resolve-HotshotDirectory' {
    It 'anchors a relative directory to the current location' {
        Resolve-HotshotDirectory -Dir 'shots' | Should -Be ([System.IO.Path]::Combine((Get-Location).ProviderPath, 'shots'))
    }

    It 'expands a leading ~ to the home directory' {
        Resolve-HotshotDirectory -Dir '~' | Should -Be ([System.IO.Path]::GetFullPath($HOME))
        Resolve-HotshotDirectory -Dir '~/shots' | Should -Be ([System.IO.Path]::GetFullPath((Join-Path $HOME 'shots')))
    }

    It 'leaves an absolute directory unchanged' {
        $abs = Join-Path $TestDrive 'abs'
        Resolve-HotshotDirectory -Dir $abs | Should -Be ([System.IO.Path]::GetFullPath($abs))
    }
}

Describe 'Get-HotshotShotPath' {
    It 'names the PNG hotshot-yyyyMMdd-HHmmss-fff.png inside the target directory' {
        $path = Get-HotshotShotPath -Dir (Join-Path 'C:' 'Shots') -Timestamp ([datetime]'2026-03-04T05:06:07.123') `
            -Exists { param($p) $false }
        Split-Path $path -Leaf | Should -Be 'hotshot-20260304-050607-123.png'
        Split-Path $path -Parent | Should -Be (Join-Path 'C:' 'Shots')
    }

    It 'appends a -N suffix instead of reusing a name that is already taken' {
        $taken = @('hotshot-20260304-050607-123.png', 'hotshot-20260304-050607-123-1.png')
        $path = Get-HotshotShotPath -Dir (Join-Path 'C:' 'Shots') -Timestamp ([datetime]'2026-03-04T05:06:07.123') `
            -Exists { param($p) (Split-Path $p -Leaf) -in $taken }.GetNewClosure()
        Split-Path $path -Leaf | Should -Be 'hotshot-20260304-050607-123-2.png'
    }

    It 'gives two same-instant captures distinct files on disk' {
        $dir = Join-Path $TestDrive 'shots'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $stamp = [datetime]'2026-03-04T05:06:07.123'

        $first = Get-HotshotShotPath -Dir $dir -Timestamp $stamp
        Set-Content -LiteralPath $first -Value 'first'
        $second = Get-HotshotShotPath -Dir $dir -Timestamp $stamp
        Set-Content -LiteralPath $second -Value 'second'

        $second | Should -Not -Be $first
        Get-Content -LiteralPath $first | Should -Be 'first'
        Get-Content -LiteralPath $second | Should -Be 'second'
    }
}

Describe 'Get-HotshotShotPath atomic reservation' {
    It 'moves to the -1 name when another process takes the candidate between probe and write' {
        $tried = New-Object System.Collections.ArrayList
        $path = Get-HotshotShotPath -Dir (Join-Path 'C:' 'Shots') -Timestamp ([datetime]'2026-03-04T05:06:07.123') `
            -Reserve { param($p) [void]$tried.Add((Split-Path $p -Leaf)); $tried.Count -gt 1 }.GetNewClosure()
        Split-Path $path -Leaf | Should -Be 'hotshot-20260304-050607-123-1.png'
        $tried.Count | Should -Be 2
    }

    It 'reserves the file on disk so a second call for the same instant gets a different path' {
        $dir = Join-Path $TestDrive 'reserved'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $stamp = [datetime]'2026-03-04T05:06:07.123'
        $first = Get-HotshotShotPath -Dir $dir -Timestamp $stamp
        $second = Get-HotshotShotPath -Dir $dir -Timestamp $stamp
        $second | Should -Not -Be $first
        Test-Path -LiteralPath $first | Should -BeTrue
        Test-Path -LiteralPath $second | Should -BeTrue
    }

    It 'surfaces a non-collision IO error instead of retrying with -N suffixes' {
        # Only a taken name is retried. A folder that vanished between the
        # script's New-Item and the reservation must reach the caller's Fail
        # path rather than loop forever over -1, -2, ... candidates.
        $missing = Join-Path $TestDrive 'vanished\shots'
        Test-Path -LiteralPath $missing | Should -BeFalse

        $err = $null
        try {
            Get-HotshotShotPath -Dir $missing -Timestamp ([datetime]'2026-03-04T05:06:07.123')
        } catch {
            $err = $_
        }

        $err | Should -Not -BeNullOrEmpty
        $err.Exception.GetBaseException() | Should -BeOfType System.IO.DirectoryNotFoundException
        Test-Path -LiteralPath (Join-Path $TestDrive 'vanished') | Should -BeFalse
    }
}

Describe 'New-HotshotClipboardDataObject' {
    BeforeAll {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
    }

    It 'carries the image, the plain-text path and a file drop list' {
        $bmp = [System.Drawing.Bitmap]::new(2, 2)
        try {
            $obj = New-HotshotClipboardDataObject -Image $bmp -ShotPath 'C:\Shots\hotshot-1.png'

            $obj | Should -BeOfType System.Windows.Forms.DataObject
            $obj.ContainsImage() | Should -BeTrue
            $obj.GetText() | Should -Be 'C:\Shots\hotshot-1.png'
            $drop = $obj.GetFileDropList()
            $drop.Count | Should -Be 1
            $drop[0] | Should -Be 'C:\Shots\hotshot-1.png'
        } finally {
            $bmp.Dispose()
        }
    }
}

Describe 'Set-HotshotClipboardDataObject' {
    It 'hands the data object to the clipboard setter' {
        $script:Received = $null
        Set-HotshotClipboardDataObject -DataObject 'DATA' -SetDataObject { param($o) $script:Received = $o } -WarningVariable w -WarningAction SilentlyContinue

        $script:Received | Should -Be 'DATA'
        $w | Should -BeNullOrEmpty
    }

    Context 'when the clipboard cannot be rewritten' {
        BeforeEach {
            $env:HOTSHOT_VERBOSE_LOGGING = $null
            $env:HOTSHOT_LOG_FILE = Join-Path $TestDrive 'capture.log'
            Remove-Item -LiteralPath $env:HOTSHOT_LOG_FILE -ErrorAction SilentlyContinue
        }

        AfterEach {
            $env:HOTSHOT_VERBOSE_LOGGING = $null
            $env:HOTSHOT_LOG_FILE = $script:SuiteLogFile
        }

        It 'warns with the clipboard.rewrite_failed event and only the exception type' {
            { Set-HotshotClipboardDataObject -DataObject 'DATA' -SetDataObject { throw [System.Runtime.InteropServices.ExternalException]::new('clipboard busy C:\Shots\secret.png') } -WarningVariable w -WarningAction SilentlyContinue
                $script:Warnings = $w } | Should -Not -Throw

            $script:Warnings.Count | Should -Be 1
            "$($script:Warnings[0])" | Should -Be 'hotshot [WARN] clipboard.rewrite_failed: ExternalException'
        }

        It 'mirrors the warning to the local capture log' {
            Set-HotshotClipboardDataObject -DataObject 'DATA' -SetDataObject { throw 'clipboard busy' } -WarningAction SilentlyContinue

            Get-Content -LiteralPath $env:HOTSHOT_LOG_FILE -Raw |
                Should -Match ([regex]::Escape('hotshot [WARN] clipboard.rewrite_failed: RuntimeException'))
        }

        It 'adds the exception message only with HOTSHOT_VERBOSE_LOGGING=1' {
            $env:HOTSHOT_VERBOSE_LOGGING = '1'
            Set-HotshotClipboardDataObject -DataObject 'DATA' -SetDataObject { throw 'clipboard busy' } -WarningVariable w -WarningAction SilentlyContinue

            "$($w[0])" | Should -Be 'hotshot [WARN] clipboard.rewrite_failed: RuntimeException: clipboard busy'
        }
    }
}

Describe 'Invoke-HotshotInjection' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:Fakes = @{
            SetForeground = { param($h) $script:Calls.Add("foreground:$h"); $true }
            GetForeground = { [IntPtr]42 }
            SendKeys      = { param($k) $script:Calls.Add("send:$k") }
            Sleep         = { $script:Calls.Add('sleep') }
            WriteInfo     = { param($l) $script:Calls.Add("info:$l") }
        }
        $script:Hwnd = [IntPtr]42
        $env:HOTSHOT_VERBOSE_LOGGING = $null
    }

    AfterEach {
        $env:HOTSHOT_VERBOSE_LOGGING = $null
    }

    It 'refocuses the terminal, then types the SendKeys-escaped text' {
        $fakes = $script:Fakes
        Invoke-HotshotInjection -Text '[C:\Shots\a+b.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a+b.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls | Should -Be @('info:hotshot [INFO] injection.typed', 'foreground:42', 'sleep', 'send:{[}C:\Shots\a{+}b.png{]} ')
        $w | Should -BeNullOrEmpty
    }

    It 'logs the injection.typed INFO event before the attempt, with no detail' {
        $fakes = $script:Fakes
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls[0] | Should -Be 'info:hotshot [INFO] injection.typed'
        ($script:Calls | Where-Object { $_ -like 'info:*' }).Count | Should -Be 1
        $w | Should -BeNullOrEmpty
    }

    It 'logs no injection.typed INFO event when the text is refused' {
        $fakes = $script:Fakes
        Invoke-HotshotInjection -Text '' -TerminalHandle $script:Hwnd -ShotPath "C:\Shots\a`n.png" `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        ($script:Calls | Where-Object { $_ -like 'info:*' }) | Should -BeNullOrEmpty
        "$w" | Should -Be 'hotshot [WARN] injection.control_chars_refused: path=<redacted>'
    }

    It 'mirrors the injection.typed INFO event to the local log through the default writer' {
        # No WriteInfo fake: the real default writes stderr and mirrors the
        # line to the local log like every other diagnostic (#414).
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
            -SetForeground { $true } -GetForeground { [IntPtr]42 } -SendKeys { } -Sleep { } `
            -WarningVariable w -WarningAction SilentlyContinue

        (Get-Content -LiteralPath $script:SuiteLogFile -Tail 1) | Should -Match '^\S+ run=\d{8}-\d{6}-\d+ hotshot \[INFO\] injection\.typed$'
        $w | Should -BeNullOrEmpty
    }

    It 'sends nothing with -NoType' {
        $fakes = $script:Fakes
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -NoType -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls.Count | Should -Be 0
        $w | Should -BeNullOrEmpty
    }

    It 'warns injection.control_chars_refused with a redacted path when the text is empty' {
        $fakes = $script:Fakes
        Invoke-HotshotInjection -Text '' -TerminalHandle $script:Hwnd -ShotPath "C:\Shots\a`n.png" `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls.Count | Should -Be 0
        "$w" | Should -Be 'hotshot [WARN] injection.control_chars_refused: path=<redacted>'
    }

    It 'warns injection.shell_metachars_refused and does not send keys for a metacharacter path' {
        $fakes = $script:Fakes
        Invoke-HotshotInjection -Text '' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a&calc.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls.Count | Should -Be 0
        "$w" | Should -Be 'hotshot [WARN] injection.shell_metachars_refused: path=<redacted>'
    }

    It 'warns injection.shell_metachars_refused (not control_chars) for a plain-form path refused for a literal quote' {
        $fakes = $script:Fakes
        Invoke-HotshotInjection -Text '' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a"b.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls.Count | Should -Be 0
        "$w" | Should -Be 'hotshot [WARN] injection.shell_metachars_refused: path=<redacted>'
    }

    It 'labels the $ and backtick plain-form refusals as shell_metachars_refused' {
        $fakes = $script:Fakes
        foreach ($path in @('C:\Shots\$(id).png', 'C:\Shots\`x`.png')) {
            Invoke-HotshotInjection -Text '' -TerminalHandle $script:Hwnd -ShotPath $path `
                @fakes -WarningVariable w -WarningAction SilentlyContinue
            "$w" | Should -Be 'hotshot [WARN] injection.shell_metachars_refused: path=<redacted>'
        }
    }

    It 'reveals the path in the control_chars_refused warning when verbose logging is on' {
        $fakes = $script:Fakes
        $env:HOTSHOT_VERBOSE_LOGGING = '1'
        Invoke-HotshotInjection -Text '' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        "$w" | Should -Be 'hotshot [WARN] injection.control_chars_refused: path=C:\Shots\a.png'
    }

    It 'warns injection.no_foreground_terminal when no terminal window was focused' {
        $fakes = $script:Fakes
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle ([IntPtr]::Zero) -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls.Count | Should -Be 0
        "$w" | Should -Be 'hotshot [WARN] injection.no_foreground_terminal'
    }

    It 'warns injection.sendkeys_failed instead of failing when SendWait throws' {
        $fakes = $script:Fakes.Clone()
        $fakes.SendKeys = { param($k) throw 'access denied' }
        { Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
                @fakes -WarningVariable w -WarningAction SilentlyContinue
            $script:Warnings = $w } | Should -Not -Throw

        $script:Calls | Should -Be @('info:hotshot [INFO] injection.typed', 'foreground:42', 'sleep')
        "$($script:Warnings)" | Should -Be 'hotshot [WARN] injection.sendkeys_failed: RuntimeException; keystroke_parse=False'
    }

    It 'labels a SendKeys keystroke-parse rejection with keystroke_parse=True (issue #494)' {
        $fakes = $script:Fakes.Clone()
        $fakes.SendKeys = { param($k) throw [System.ArgumentException]::new('SendKeys string is invalid: {[}') }
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        "$w" | Should -Be 'hotshot [WARN] injection.sendkeys_failed: ArgumentException; keystroke_parse=True'
    }

    It 'adds the SendKeys exception message only with HOTSHOT_VERBOSE_LOGGING=1 (issue #494)' {
        $fakes = $script:Fakes.Clone()
        $fakes.SendKeys = { param($k) throw 'access denied' }
        $env:HOTSHOT_VERBOSE_LOGGING = '1'
        try {
            Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
                @fakes -WarningVariable w -WarningAction SilentlyContinue
        } finally {
            $env:HOTSHOT_VERBOSE_LOGGING = $null
        }

        "$w" | Should -Be 'hotshot [WARN] injection.sendkeys_failed: RuntimeException; keystroke_parse=False: access denied'
    }

    It 'skips typing with injection.focus_lost when SetForegroundWindow is refused' {
        $fakes = $script:Fakes.Clone()
        $fakes.SetForeground = { param($h) $script:Calls.Add("foreground:$h"); $false }
        $fakes.GetForeground = { [IntPtr]7 }
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls | Should -Be @('info:hotshot [INFO] injection.typed', 'foreground:42', 'sleep')
        "$w" | Should -Be 'hotshot [WARN] injection.focus_lost: SetForegroundWindow=False; screenshot saved and on the clipboard'
    }

    It 'skips typing when focus moved away during the sleep even though SetForegroundWindow succeeded' {
        $fakes = $script:Fakes.Clone()
        $fakes.GetForeground = { [IntPtr]7 }
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls | Should -Be @('info:hotshot [INFO] injection.typed', 'foreground:42', 'sleep')
        "$w" | Should -Be 'hotshot [WARN] injection.focus_lost: SetForegroundWindow=True; screenshot saved and on the clipboard'
    }

    It 'types when SetForegroundWindow reports false but the terminal is already in the foreground' {
        $fakes = $script:Fakes.Clone()
        $fakes.SetForeground = { param($h) $script:Calls.Add("foreground:$h"); $false }
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls | Should -Be @('info:hotshot [INFO] injection.typed', 'foreground:42', 'sleep', 'send:{[}C:\Shots\a.png{]} ')
        $w | Should -BeNullOrEmpty
    }
}

Describe 'Get-HotshotUpdateTimeout' {
    It 'defaults to ten seconds' {
        try {
            Remove-Item Env:HOTSHOT_UPDATE_TIMEOUT -ErrorAction SilentlyContinue
            Get-HotshotUpdateTimeout | Should -Be 10
        } finally {
            Remove-Item Env:HOTSHOT_UPDATE_TIMEOUT -ErrorAction SilentlyContinue
        }
    }

    It 'honors a numeric HOTSHOT_UPDATE_TIMEOUT override and ignores anything else' {
        try {
            $env:HOTSHOT_UPDATE_TIMEOUT = '3'
            Get-HotshotUpdateTimeout | Should -Be 3
            $env:HOTSHOT_UPDATE_TIMEOUT = 'soon'
            Get-HotshotUpdateTimeout | Should -Be 10
        } finally {
            Remove-Item Env:HOTSHOT_UPDATE_TIMEOUT -ErrorAction SilentlyContinue
        }
    }

    It 'treats a zero HOTSHOT_UPDATE_TIMEOUT like an invalid value instead of an infinite ceiling' {
        try {
            # 0 must not reach Invoke-RestMethod / Invoke-WebRequest: their
            # callers use 0 as the "unset" sentinel, and -TimeoutSec 0 means
            # an infinite timeout there — the hang the ceiling prevents.
            $env:HOTSHOT_UPDATE_TIMEOUT = '0'
            Get-HotshotUpdateTimeout | Should -Be 10
        } finally {
            Remove-Item Env:HOTSHOT_UPDATE_TIMEOUT -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Compare-HotshotVersion' {
    It 'reports older, newer and equal' {
        Compare-HotshotVersion -Left '0.3.1' -Right '0.3.2' | Should -Be '<'
        Compare-HotshotVersion -Left '0.3.2' -Right '0.3.1' | Should -Be '>'
        Compare-HotshotVersion -Left '0.3.1' -Right '0.3.1' | Should -Be '='
    }

    It 'compares numerically, not lexicographically' {
        Compare-HotshotVersion -Left '0.10.0' -Right '0.9.0' | Should -Be '>'
        Compare-HotshotVersion -Left '0.3.9' -Right '0.3.10' | Should -Be '<'
    }

    It 'compares all three fields, major first' {
        Compare-HotshotVersion -Left '0.99.99' -Right '1.0.0' | Should -Be '<'
        Compare-HotshotVersion -Left '1.0.0' -Right '0.99.99' | Should -Be '>'
    }
}

Describe 'Test-HotshotReleaseVersion' {
    It 'accepts exactly three dotted numeric fields' {
        Test-HotshotReleaseVersion -Version '0.3.1' | Should -BeTrue
        Test-HotshotReleaseVersion -Version '10.20.30' | Should -BeTrue
    }

    It 'rejects dev, a leading v, prerelease suffixes and empties' {
        Test-HotshotReleaseVersion -Version 'dev' | Should -BeFalse
        Test-HotshotReleaseVersion -Version 'v1.2.3' | Should -BeFalse
        Test-HotshotReleaseVersion -Version '0.4.0-beta.1' | Should -BeFalse
        Test-HotshotReleaseVersion -Version '' | Should -BeFalse
    }

    It 'rejects two and four fields: the contract is exactly X.Y.Z' {
        Test-HotshotReleaseVersion -Version '1.2' | Should -BeFalse
        Test-HotshotReleaseVersion -Version '0.3' | Should -BeFalse
        Test-HotshotReleaseVersion -Version '0.3.1.2' | Should -BeFalse
    }
}

Describe 'Release-version contract (contract/version-fixtures.json)' {
    # The same golden fixtures the Swift and Linux suites replay: which
    # tag_name strings name a release, which bare version strings the
    # guards accept, and how two versions compare. A tag this port accepts
    # but another rejects splits the fleet, so a contract edit must fail
    # every platform's CI, not only the one that drifted (#565).
    BeforeAll {
        $script:VersionFixtures = Get-Content -Raw (Join-Path $PSScriptRoot '..' '..' 'contract' 'version-fixtures.json') | ConvertFrom-Json
    }

    It 'asks exactly the endpoint the contract names' {
        $script:SeenUri = ''
        Get-HotshotLatestRelease -FetchJson {
            param([string]$Uri, [int]$Timeout)
            $script:SeenUri = $Uri
            [pscustomobject]@{ tag_name = 'v0.3.2' }
        } | Out-Null
        $script:SeenUri | Should -Be $script:VersionFixtures.endpoint
    }

    It 'names the same release version as the other ports for every contract tag' {
        foreach ($case in $script:VersionFixtures.tags) {
            $script:CaseTag = $case.tag
            $version = $null
            $failed = $false
            try {
                $version = (Get-HotshotLatestRelease -FetchJson {
                    param([string]$Uri, [int]$Timeout)
                    [pscustomobject]@{ tag_name = $script:CaseTag }
                }).Version
            } catch {
                $failed = $true
            }
            if ($null -eq $case.version) {
                $failed | Should -BeTrue -Because "$($case.name): tag '$($case.tag)' must be rejected"
            } else {
                $failed | Should -BeFalse -Because "$($case.name): tag '$($case.tag)' must be accepted"
                $version | Should -Be $case.version -Because $case.name
            }
        }
    }

    It 'accepts and rejects the same bare version strings as the other ports' {
        foreach ($case in $script:VersionFixtures.numbers) {
            Test-HotshotReleaseVersion -Version $case.number | Should -Be $case.accept -Because $case.name
        }
    }

    It 'orders versions the same as the other ports' {
        foreach ($case in $script:VersionFixtures.compare) {
            Compare-HotshotVersion -Left $case.left -Right $case.right | Should -Be $case.expect -Because $case.name
        }
    }
}

Describe 'Get-HotshotMsiInstall' {
    It 'reports no MSI install when no Add/Remove Programs entry names hotshot' {
        $result = Get-HotshotMsiInstall -GetEntries {
            @(
                [pscustomobject]@{ DisplayName = 'Some Other App'; DisplayVersion = '1.0'; PSPath = 'HKCU:\...\Other' }
            )
        }
        $result.Installed | Should -BeFalse
        $result.Version | Should -Be ''
        $result.Machine | Should -BeFalse
    }

    It 'recognizes the per-user package by its DisplayName and reads its DisplayVersion' {
        $result = Get-HotshotMsiInstall -GetEntries {
            @(
                [pscustomobject]@{ DisplayName = 'Some Other App'; DisplayVersion = '1.0'; PSPath = 'Microsoft.PowerShell.Core\Registry::HKEY_CURRENT_USER\Software\...\Other' },
                [pscustomobject]@{ DisplayName = 'hotshot'; DisplayVersion = '0.3.1'; PSPath = 'Microsoft.PowerShell.Core\Registry::HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Uninstall\{123}' }
            )
        }
        $result.Installed | Should -BeTrue
        $result.Version | Should -Be '0.3.1'
        $result.Machine | Should -BeFalse
    }

    It 'flags a per-machine install by its HKLM entry' {
        $result = Get-HotshotMsiInstall -GetEntries {
            @(
                [pscustomobject]@{ DisplayName = 'hotshot'; DisplayVersion = '0.3.1'; PSPath = 'Microsoft.PowerShell.Core\Registry::HKEY_LOCAL_MACHINE\Software\Microsoft\Windows\CurrentVersion\Uninstall\{123}' }
            )
        }
        $result.Installed | Should -BeTrue
        $result.Version | Should -Be '0.3.1'
        $result.Machine | Should -BeTrue
    }

    It 'matches the DisplayName exactly, not as a substring' {
        $result = Get-HotshotMsiInstall -GetEntries {
            @(
                [pscustomobject]@{ DisplayName = 'hotshot helper tool'; DisplayVersion = '9.9.9'; PSPath = 'HKCU:\...\X' }
            )
        }
        $result.Installed | Should -BeFalse
    }
}

Describe 'Get-HotshotInstalledVersion' {
    It 'reports the script placeholder when no package is installed' {
        $result = Get-HotshotInstalledVersion -ScriptVersion '0.3.1' -GetMsiInstall {
            [pscustomobject]@{ Installed = $false; Version = ''; Machine = $false }
        }
        $result | Should -Be '0.3.1'
    }

    It 'reports the package record for an MSI install, which carries the dev placeholder' {
        $result = Get-HotshotInstalledVersion -ScriptVersion 'dev' -GetMsiInstall {
            [pscustomobject]@{ Installed = $true; Version = '0.3.1'; Machine = $false }
        }
        $result | Should -Be '0.3.1'
    }
}

Describe 'Get-HotshotLatestRelease' {
    It 'reads the release version and the package download URLs from the answer' {
        $script:Fetches = [System.Collections.ArrayList]::new()
        $release = Get-HotshotLatestRelease -TimeoutSec 7 -FetchJson {
            param([string]$Uri, [int]$Timeout)
            [void]$script:Fetches.Add("$Uri|$Timeout")
            [pscustomobject]@{
                tag_name = 'v0.3.2'
                assets   = @(
                    [pscustomobject]@{ name = 'hotshot-0.3.2-x64.msi'; browser_download_url = 'https://example/hotshot-0.3.2-x64.msi' },
                    [pscustomobject]@{ name = 'hotshot-0.3.2-x64.msi.sha256'; browser_download_url = 'https://example/hotshot-0.3.2-x64.msi.sha256' },
                    [pscustomobject]@{ name = 'Source code (zip)'; browser_download_url = 'https://example/source.zip' }
                )
            }
        }
        $release.Version | Should -Be '0.3.2'
        $release.MsiUrl | Should -Be 'https://example/hotshot-0.3.2-x64.msi'
        $release.MsiSha256Url | Should -Be 'https://example/hotshot-0.3.2-x64.msi.sha256'
        $script:Fetches | Should -Be @('https://api.github.com/repos/hivecommons/hotshot/releases/latest|7')
    }

    It 'reports no package URLs when the release carries none' {
        $release = Get-HotshotLatestRelease -FetchJson {
            [pscustomobject]@{ tag_name = 'v0.3.2'; assets = @() }
        }
        $release.Version | Should -Be '0.3.2'
        $release.MsiUrl | Should -BeNullOrEmpty
        $release.MsiSha256Url | Should -BeNullOrEmpty
    }

    It 'throws when the answer names no tag' {
        { Get-HotshotLatestRelease -FetchJson { [pscustomobject]@{} } } | Should -Throw
    }

    It 'throws when the tag is not a plain release version' {
        { Get-HotshotLatestRelease -FetchJson { [pscustomobject]@{ tag_name = 'v0.4.0-beta.1' } } } | Should -Throw
    }

    It 'throws when the tag carries no leading v, as the macOS parser refuses it' {
        { Get-HotshotLatestRelease -FetchJson { [pscustomobject]@{ tag_name = '0.4.0' } } } | Should -Throw
    }
}

Describe 'Get-HotshotUpdateMessage' {
    It 'names the latest release for a development copy' {
        Get-HotshotUpdateMessage -Current 'dev' -Latest '0.3.2' |
            Should -Be 'hotshot dev (development copy); latest release: 0.3.2'
    }

    It 'offers the update, confirms up to date, and refuses to move backwards' {
        Get-HotshotUpdateMessage -Current '0.3.1' -Latest '0.3.2' |
            Should -Be "hotshot 0.3.1 -> 0.3.2 is available; run 'hotshot-capture.ps1 -Update' to install it"
        Get-HotshotUpdateMessage -Current '0.3.1' -Latest '0.3.1' |
            Should -Be 'hotshot 0.3.1 (up to date)'
        Get-HotshotUpdateMessage -Current '0.3.2' -Latest '0.3.1' |
            Should -Be 'hotshot 0.3.2 is newer than the latest release (0.3.1) — not updating'
    }
}

Describe 'Set-HotshotVersionStamp' {
    It 'replaces the placeholder line with the release' {
        $text = "before`r`n`$script:HotshotVersion = 'dev'`r`nafter"
        Set-HotshotVersionStamp -Text $text -Version '0.3.2' |
            Should -Be "before`r`n`$script:HotshotVersion = '0.3.2'`r`nafter"
    }

    It 'refuses a text without the placeholder' {
        { Set-HotshotVersionStamp -Text 'no placeholder here' -Version '0.3.2' } | Should -Throw
    }

    It 'refuses a text with the placeholder more than once' {
        $text = "`$script:HotshotVersion = 'dev' and again `$script:HotshotVersion = 'dev'"
        { Set-HotshotVersionStamp -Text $text -Version '0.3.2' } | Should -Throw
    }
}

Describe 'Get-HotshotStagedRelease' {
    BeforeEach {
        $script:Fixture = New-HotshotUpdateFixture
    }

    AfterEach {
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:Fixture.TempRoot
    }

    It 'downloads the tag archive, stamps and verifies the staged scripts' {
        $download = {
            param([string]$Url, [string]$OutFile, [int]$Timeout)
            [void]$script:Fixture.Downloads.Add($Url)
            Set-Content -Path $OutFile -Value 'fake-zip'
        }
        $probe = {
            param([string]$Path)
            [void]$script:Fixture.Probes.Add($Path)
            [pscustomobject]@{ ExitCode = 0; Output = 'hotshot 0.3.2' }
        }
        $staged = Get-HotshotStagedRelease -Version '0.3.2' -TempRoot $script:Fixture.TempRoot -TimeoutSec 6 `
            -DownloadFile $download -ExpandArchive $script:Fixture.ExpandArchive -RunScript $probe

        $staged.Ok | Should -BeTrue -Because $staged.Reason
        $staged.Script | Should -Exist
        $staged.Module | Should -Exist
        ([System.IO.File]::ReadAllText($staged.Script)) | Should -Match ([regex]::Escape("`$script:HotshotVersion = '0.3.2'"))
        $script:Fixture.Downloads | Should -Be @('https://github.com/hivecommons/hotshot/archive/refs/tags/v0.3.2.zip')
        $script:Fixture.Probes | Should -Be @($staged.Script)
    }

    It 'fails with a reason when the archive cannot be downloaded' {
        $staged = Get-HotshotStagedRelease -Version '0.3.2' -TempRoot $script:Fixture.TempRoot `
            -DownloadFile { param([string]$Url, [string]$OutFile, [int]$Timeout) throw [System.Net.WebException]::new('offline') } `
            -ExpandArchive $script:Fixture.ExpandArchive -RunScript { param([string]$Path) [pscustomobject]@{ ExitCode = 0; Output = 'hotshot 0.3.2' } }

        $staged.Ok | Should -BeFalse
        $staged.Reason | Should -Match 'could not download the v0\.3\.2 release archive'
    }

    It 'fails with a reason when the archive has no single windows folder' {
        $staged = Get-HotshotStagedRelease -Version '0.3.2' -TempRoot $script:Fixture.TempRoot `
            -DownloadFile { param([string]$Url, [string]$OutFile, [int]$Timeout) Set-Content -Path $OutFile -Value 'fake-zip' } `
            -ExpandArchive {
                param([string]$Zip, [string]$Destination)
                New-Item -ItemType Directory -Force -Path $Destination | Out-Null
            } `
            -RunScript { param([string]$Path) [pscustomobject]@{ ExitCode = 0; Output = 'hotshot 0.3.2' } }

        $staged.Ok | Should -BeFalse
        $staged.Reason | Should -Match 'no single windows folder'
    }

    It 'fails with a reason when the downloaded script has no placeholder to stamp' {
        $expand = {
            param([string]$Zip, [string]$Destination)
            $win = Join-Path (Join-Path $Destination 'hotshot-0.3.2') 'windows'
            New-Item -ItemType Directory -Force -Path $win | Out-Null
            Copy-Item (Join-Path $script:FixtureWindowsDir 'HotshotCapture.psm1') $win
            Set-Content -Path (Join-Path $win 'hotshot-capture.ps1') -Value 'Write-Output ''no placeholder'''
        }
        $staged = Get-HotshotStagedRelease -Version '0.3.2' -TempRoot $script:Fixture.TempRoot `
            -DownloadFile { param([string]$Url, [string]$OutFile, [int]$Timeout) Set-Content -Path $OutFile -Value 'fake-zip' } `
            -ExpandArchive $expand `
            -RunScript { param([string]$Path) [pscustomobject]@{ ExitCode = 0; Output = 'hotshot 0.3.2' } }

        $staged.Ok | Should -BeFalse
        $staged.Reason | Should -Match 'placeholder'
    }

    It 'fails with a reason when the downloaded script does not parse' {
        $expand = {
            param([string]$Zip, [string]$Destination)
            $win = Join-Path (Join-Path $Destination 'hotshot-0.3.2') 'windows'
            New-Item -ItemType Directory -Force -Path $win | Out-Null
            Copy-Item (Join-Path $script:FixtureWindowsDir 'HotshotCapture.psm1') $win
            $text = [System.IO.File]::ReadAllText((Join-Path $script:FixtureWindowsDir 'hotshot-capture.ps1'))
            Set-Content -Path (Join-Path $win 'hotshot-capture.ps1') -Value ($text + "`r`nthis is { not powershell")
        }
        $staged = Get-HotshotStagedRelease -Version '0.3.2' -TempRoot $script:Fixture.TempRoot `
            -DownloadFile { param([string]$Url, [string]$OutFile, [int]$Timeout) Set-Content -Path $OutFile -Value 'fake-zip' } `
            -ExpandArchive $expand `
            -RunScript { param([string]$Path) [pscustomobject]@{ ExitCode = 0; Output = 'hotshot 0.3.2' } }

        $staged.Ok | Should -BeFalse
        $staged.Reason | Should -Match 'does not parse'
    }

    It 'fails with a reason when the staged script reports the wrong version' {
        $staged = Get-HotshotStagedRelease -Version '0.3.2' -TempRoot $script:Fixture.TempRoot `
            -DownloadFile { param([string]$Url, [string]$OutFile, [int]$Timeout) Set-Content -Path $OutFile -Value 'fake-zip' } `
            -ExpandArchive $script:Fixture.ExpandArchive `
            -RunScript { param([string]$Path) [pscustomobject]@{ ExitCode = 0; Output = 'hotshot 0.1.0' } }

        $staged.Ok | Should -BeFalse
        $staged.Reason | Should -Match 'did not verify'
    }

    It 'fails with a reason when the staged script exits nonzero' {
        $staged = Get-HotshotStagedRelease -Version '0.3.2' -TempRoot $script:Fixture.TempRoot `
            -DownloadFile { param([string]$Url, [string]$OutFile, [int]$Timeout) Set-Content -Path $OutFile -Value 'fake-zip' } `
            -ExpandArchive $script:Fixture.ExpandArchive `
            -RunScript { param([string]$Path) [pscustomobject]@{ ExitCode = 1; Output = '' } }

        $staged.Ok | Should -BeFalse
        $staged.Reason | Should -Match 'did not verify'
    }

    It 'fails with a reason when the archive has no HotshotCapture.psm1' {
        $staged = Get-HotshotStagedRelease -Version '0.3.2' -TempRoot $script:Fixture.TempRoot `
            -DownloadFile { param([string]$Url, [string]$OutFile, [int]$Timeout) Set-Content -Path $OutFile -Value 'fake-zip' } `
            -ExpandArchive {
                param([string]$Zip, [string]$Destination)
                $win = Join-Path (Join-Path $Destination 'hotshot-0.3.2') 'windows'
                New-Item -ItemType Directory -Force -Path $win | Out-Null
                Copy-Item (Join-Path $script:FixtureWindowsDir 'hotshot-capture.ps1') $win
            } `
            -RunScript { param([string]$Path) [pscustomobject]@{ ExitCode = 0; Output = 'hotshot 0.3.2' } }

        $staged.Ok | Should -BeFalse
        $staged.Reason | Should -Match 'no windows\\hotshot-capture\.ps1 or no HotshotCapture\.psm1'
    }

    It 'fails with a reason when unpacking leaves no extraction directory' {
        $staged = Get-HotshotStagedRelease -Version '0.3.2' -TempRoot $script:Fixture.TempRoot `
            -DownloadFile { param([string]$Url, [string]$OutFile, [int]$Timeout) Set-Content -Path $OutFile -Value 'fake-zip' } `
            -ExpandArchive {
                param([string]$Zip, [string]$Destination)
                # an "unpack" that silently does nothing
            } `
            -RunScript { param([string]$Path) [pscustomobject]@{ ExitCode = 0; Output = 'hotshot 0.3.2' } }

        $staged.Ok | Should -BeFalse
        $staged.Reason | Should -Match 'could not unpack'
    }

    It 'fails with a reason when unpacking throws' {
        $staged = Get-HotshotStagedRelease -Version '0.3.2' -TempRoot $script:Fixture.TempRoot `
            -DownloadFile { param([string]$Url, [string]$OutFile, [int]$Timeout) Set-Content -Path $OutFile -Value 'fake-zip' } `
            -ExpandArchive {
                param([string]$Zip, [string]$Destination)
                throw [System.IO.IOException]::new('bad zip')
            } `
            -RunScript { param([string]$Path) [pscustomobject]@{ ExitCode = 0; Output = 'hotshot 0.3.2' } }

        $staged.Ok | Should -BeFalse
        $staged.Reason | Should -Match 'could not unpack the v0\.3\.2 release archive \(IOException\)'
    }
}

Describe 'Invoke-HotshotUpdate (script install)' {
    BeforeEach {
        $script:Fixture = New-HotshotUpdateFixture
    }

    AfterEach {
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:Fixture.TempRoot
    }

    It 'does nothing for a development copy' {
        $f = $script:Fixture
        (Invoke-FixtureUpdate @{ ScriptVersion = 'dev' }) | Should -Be 0
        "$($f.Out)" | Should -Match 'development copy'
        $f.Downloads.Count | Should -Be 0
    }

    It 'does nothing when the installed copy is already up to date' {
        $f = $script:Fixture
        $f.LatestVersion = '0.3.1'
        (Invoke-FixtureUpdate) | Should -Be 0
        "$($f.Out)" | Should -Match 'already up to date'
        $f.Downloads.Count | Should -Be 0
    }

    It 'does nothing when the installed copy is ahead of the latest release' {
        $f = $script:Fixture
        $f.LatestVersion = '0.3.0'
        (Invoke-FixtureUpdate) | Should -Be 0
        "$($f.Out)" | Should -Match 'newer than the latest release'
        $f.Downloads.Count | Should -Be 0
    }

    It 'replaces the installed scripts with the verified release and keeps the folder' {
        $f = $script:Fixture
        (Invoke-FixtureUpdate) | Should -Be 0

        ([System.IO.File]::ReadAllText($f.ScriptPath)) | Should -Match ([regex]::Escape("`$script:HotshotVersion = '0.3.2'"))
        ([System.IO.File]::ReadAllText($f.ModulePath)) | Should -Be ([System.IO.File]::ReadAllText((Join-Path $script:FixtureWindowsDir 'HotshotCapture.psm1')))
        "$($f.Out)" | Should -Match ([regex]::Escape("Updated: $($f.ScriptPath) (hotshot 0.3.1 -> 0.3.2)"))
        $f.Err.Count | Should -Be 0
        $f.MsiRuns.Count | Should -Be 0
        @(Get-ChildItem -LiteralPath $f.InstallDir -Filter '*.new' -Force) | Should -BeNullOrEmpty
    }

    It 'replaces hotshot.ahk too when the install has one' {
        $script:Fixture = New-HotshotUpdateFixture -Ahk
        $f = $script:Fixture
        (Invoke-FixtureUpdate) | Should -Be 0
        (Join-Path $f.InstallDir 'hotshot.ahk') | Should -Exist
        ([System.IO.File]::ReadAllText((Join-Path $f.InstallDir 'hotshot.ahk'))) |
            Should -Be ([System.IO.File]::ReadAllText((Join-Path $script:FixtureWindowsDir 'hotshot.ahk')))
    }

    It 'leaves the installed copy untouched when the download fails' {
        $f = $script:Fixture
        $before = [System.IO.File]::ReadAllText($f.ScriptPath)
        $code = Invoke-FixtureUpdate @{ DownloadFile = {
                param([string]$Url, [string]$OutFile, [int]$Timeout)
                [void]$script:Fixture.Downloads.Add($Url)
                throw [System.Net.WebException]::new('offline')
            } }
        $code | Should -Be 1
        "$($f.Err)" | Should -Match 'could not read the latest release|could not download'
        [System.IO.File]::ReadAllText($f.ScriptPath) | Should -Be $before
    }

    It 'puts the previous copy back when the installed script does not verify' {
        $f = $script:Fixture
        $before = [System.IO.File]::ReadAllText($f.ScriptPath)
        $beforeModule = [System.IO.File]::ReadAllText($f.ModulePath)
        # The staged copy verifies, the installed one does not: steer the
        # probe by call order (staged first, installed second).
        $script:Fixture.ProbeSequence = @('hotshot 0.3.2', 'hotshot 0.1.0')
        $code = Invoke-FixtureUpdate @{ RunScript = {
                param([string]$Path)
                [void]$script:Fixture.Probes.Add($Path)
                $report = $script:Fixture.ProbeSequence[$script:Fixture.Probes.Count - 1]
                [pscustomobject]@{ ExitCode = 0; Output = $report }
            } }
        $code | Should -Be 1
        "$($f.Err)" | Should -Match 'previous copy was put back'
        [System.IO.File]::ReadAllText($f.ScriptPath) | Should -Be $before
        [System.IO.File]::ReadAllText($f.ModulePath) | Should -Be $beforeModule
    }

    It 'puts the previous copy back when staging a script beside the installed one fails' {
        $f = $script:Fixture
        $before = [System.IO.File]::ReadAllText($f.ScriptPath)
        $beforeModule = [System.IO.File]::ReadAllText($f.ModulePath)
        # The staging copy of the rename-based replace (#554): the
        # "<name>.new" destination beside the installed module is held
        # open with no sharing, so the module's real Copy-Item onto it
        # fails the way a full disk or a locked install folder would — no
        # Copy-Item mock, which Pester 6 cannot pass through for the
        # module's own staging copies (Get-HotshotStagedRelease's copy
        # binds the mock's splatted parameters badly and dies as a
        # ParameterBindingException on the wrong branch).
        $locked = "$($f.ModulePath).new"
        $lock = [System.IO.File]::Open($locked, [System.IO.FileMode]::Create,
            [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            $code = Invoke-FixtureUpdate
        } finally {
            $lock.Close()
            Remove-Item -LiteralPath $locked -Force -ErrorAction SilentlyContinue
        }
        $code | Should -Be 1
        "$($f.Err)" | Should -Match 'previous copy was put back'
        [System.IO.File]::ReadAllText($f.ScriptPath) | Should -Be $before
        [System.IO.File]::ReadAllText($f.ModulePath) | Should -Be $beforeModule
        @(Get-ChildItem -LiteralPath $f.InstallDir -Filter '*.new' -Force) | Should -BeNullOrEmpty
    }

    It 'puts the previous copy back when the swap over an installed script fails' {
        $f = $script:Fixture
        $before = [System.IO.File]::ReadAllText($f.ScriptPath)
        $beforeModule = [System.IO.File]::ReadAllText($f.ModulePath)
        # The swap of the atomic replace (#554): the installed module is
        # held open sharing reads and writes but not deletes, so the
        # module's real backup Copy-Item (a read) and the catch's restore
        # Copy-Item (a write) still succeed, but the
        # [System.IO.File]::Replace swap cannot remove the held
        # destination and fails the way a locked install folder would —
        # no mock, which the .NET call could not take anyway now that
        # Move-Item is gone.
        $lock = [System.IO.File]::Open($f.ModulePath, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read -bor [System.IO.FileShare]::Write)
        try {
            $code = Invoke-FixtureUpdate
        } finally {
            $lock.Close()
        }
        $code | Should -Be 1
        "$($f.Err)" | Should -Match 'previous copy was put back'
        [System.IO.File]::ReadAllText($f.ScriptPath) | Should -Be $before
        [System.IO.File]::ReadAllText($f.ModulePath) | Should -Be $beforeModule
        @(Get-ChildItem -LiteralPath $f.InstallDir -Filter '*.new' -Force) | Should -BeNullOrEmpty
    }

    It 'refuses before touching anything when the staged release does not verify' {
        $f = $script:Fixture
        $before = [System.IO.File]::ReadAllText($f.ScriptPath)
        $code = Invoke-FixtureUpdate @{ RunScript = {
                param([string]$Path)
                [void]$script:Fixture.Probes.Add($Path)
                [pscustomobject]@{ ExitCode = 0; Output = 'hotshot 0.1.0' }
            } }
        $code | Should -Be 1
        "$($f.Err)" | Should -Match 'did not verify'
        [System.IO.File]::ReadAllText($f.ScriptPath) | Should -Be $before
    }
}

Describe 'Invoke-HotshotUpdate (MSI install)' {
    BeforeEach {
        $script:Fixture = New-HotshotUpdateFixture
        $script:Fixture.ScriptVersion = 'dev'
        $script:Fixture.MsiInstalled = $true
        # The staged copy's -Version consults the still-installed package's
        # record (0.3.1), so that is what the default probe reports; the
        # tests that reach the installed probe steer it by call order.
        $script:Fixture.ProbeOutput = 'hotshot 0.3.1'
        # The fake package the download collaborator serves, and the SHA-256
        # published next to it (wrong on purpose in the mismatch test).
        $script:Fixture.FakeMsi = Join-Path $script:Fixture.TempRoot 'fake.msi'
        Set-Content -Path $script:Fixture.FakeMsi -Value 'fake-msi-bytes'
        $script:Fixture.FakeMsiHash = (Get-FileHash -Path $script:Fixture.FakeMsi -Algorithm SHA256).Hash
    }

    AfterEach {
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:Fixture.TempRoot
    }

    It 'installs the verified release package and confirms the new version' {
        $f = $script:Fixture
        # The staged copy's -Version consults the still-installed package's
        # record (0.3.1); the installed copy after the package ran reports
        # the new one (0.3.2) — steer the probe by call order.
        $script:Fixture.ProbeSequence = @('hotshot 0.3.1', 'hotshot 0.3.2')
        $code = Invoke-FixtureUpdate @{ RunScript = {
                param([string]$Path)
                [void]$script:Fixture.Probes.Add($Path)
                [pscustomobject]@{ ExitCode = 0; Output = $script:Fixture.ProbeSequence[$script:Fixture.Probes.Count - 1] }
            } }
        $code | Should -Be 0

        "$($f.Out)" | Should -Match ([regex]::Escape('Updating hotshot 0.3.1 -> 0.3.2 from the release package'))
        "$($f.Out)" | Should -Match ([regex]::Escape('Updated: hotshot 0.3.1 -> 0.3.2'))
        $f.Err.Count | Should -Be 0
        $f.MsiRuns.Count | Should -Be 1
        $f.MsiRuns[0] | Should -BeLike 'i:*hotshot-0.3.2-x64.msi'
        # The release scripts are verified from the archive before the
        # package runs (staged probe), and the installed script after.
        $f.Probes.Count | Should -Be 2
        $f.Downloads[0] | Should -Be 'https://github.com/hivecommons/hotshot/archive/refs/tags/v0.3.2.zip'
    }

    It 'refuses when the release publishes no package or no SHA-256' {
        $f = $script:Fixture
        $f.MsiSha256Url = $null
        (Invoke-FixtureUpdate) | Should -Be 1
        "$($f.Err)" | Should -Match 'publishes no hotshot-0\.3\.2-x64\.msi with a SHA-256'
        $f.MsiRuns.Count | Should -Be 0
    }

    It 'refuses to run a package that does not match the published SHA-256' {
        $f = $script:Fixture
        $f.Sha256 = ('0' * 64)
        (Invoke-FixtureUpdate) | Should -Be 1
        "$($f.Err)" | Should -Match 'does not match the SHA-256 published with the v0\.3\.2 release'
        $f.MsiRuns.Count | Should -Be 0
    }

    It 'reports that the previous version is still installed when msiexec fails' {
        $f = $script:Fixture
        $f.MsiExitCode = 1603
        (Invoke-FixtureUpdate) | Should -Be 1
        "$($f.Err)" | Should -Match 'did not install \(msiexec exit code 1603\); hotshot 0\.3\.1 is still installed'
    }

    It 'points at the rollback runbook when a failed msiexec left no old version recorded' {
        $f = $script:Fixture
        # The package is installed until msiexec fails; the record then reads
        # as if the failed upgrade took the old version with it.
        $code = Invoke-FixtureUpdate @{
            GetMsiInstall = { [pscustomobject]@{ Installed = ($script:Fixture.MsiRuns.Count -eq 0); Version = $script:Fixture.MsiVersion; Machine = $false } }
            RunMsi         = {
                param([string]$MsiPath, [switch]$Uninstall)
                [void]$script:Fixture.MsiRuns.Add($MsiPath)
                return 1603
            }
        }
        $code | Should -Be 1
        "$($f.Err)" | Should -Match 'did not install \(msiexec exit code 1603\); see runbooks/release-rollback\.md'
    }

    It 'fails when the installed package records no readable version' {
        $f = $script:Fixture
        $f.MsiVersion = ''
        (Invoke-FixtureUpdate) | Should -Be 1
        "$($f.Err)" | Should -Match 'records no readable version'
        $f.Downloads.Count | Should -Be 0
    }

    It 'refuses an all-users MSI install instead of asking for administrator rights' {
        $f = $script:Fixture
        $f.MsiMachine = $true
        (Invoke-FixtureUpdate) | Should -Be 1
        "$($f.Err)" | Should -Match 'never asks for administrator rights'
        $f.Downloads.Count | Should -Be 0
        $f.MsiRuns.Count | Should -Be 0
    }

    It 'fails when the new install does not verify' {
        $f = $script:Fixture
        # The package installs but the installed script reports the wrong
        # version: the second probe (installed copy) is the one that fails.
        $script:Fixture.ProbeSequence = @('hotshot 0.3.1', 'hotshot 0.3.1')
        $code = Invoke-FixtureUpdate @{ RunScript = {
                param([string]$Path)
                [void]$script:Fixture.Probes.Add($Path)
                [pscustomobject]@{ ExitCode = 0; Output = $script:Fixture.ProbeSequence[$script:Fixture.Probes.Count - 1] }
            } }
        $code | Should -Be 1
        "$($f.Err)" | Should -Match 'did not verify'
        "$($f.Err)" | Should -Match 'runbooks/release-rollback\.md'
    }
}

Describe 'Invoke-HotshotUpdate (default collaborators)' {
    BeforeEach {
        $script:Fixture = New-HotshotUpdateFixture
    }

    AfterEach {
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:Fixture.TempRoot
    }

    # The registry default (the real Add/Remove Programs scan) and the
    # staging-directory default are exercised here, not the network ones:
    # the injected release is the version already installed, so the command
    # stops at "already up to date" before any download. A machine that has
    # hotshot installed from the MSI would take a different path, so the
    # test skips there.
    It 'reads the install state through its default registry collaborator' {
        $msi = Get-HotshotMsiInstall
        if ($msi.Installed) {
            Set-ItResult -Skipped -Because 'a hotshot package is installed on this machine'
            return
        }
        $f = $script:Fixture
        $code = Invoke-HotshotUpdate -ScriptPath $f.ScriptPath -ModulePath $f.ModulePath -ScriptVersion '0.3.1' `
            -GetLatestRelease { param([string]$Url, [int]$Timeout) [pscustomobject]@{ Version = '0.3.1'; MsiUrl = $null; MsiSha256Url = $null } } `
            -WriteOut { param([string]$Line) [void]$script:Fixture.Out.Add($Line) } `
            -WriteErr { param([string]$Line) [void]$script:Fixture.Err.Add($Line) }

        $code | Should -Be 0
        "$($f.Out)" | Should -Match 'already up to date'
        $f.Err.Count | Should -Be 0
    }
}

Describe 'Invoke-HotshotUpdate (update failure steps)' {
    BeforeEach {
        $script:Fixture = New-HotshotUpdateFixture
    }

    AfterEach {
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:Fixture.TempRoot
    }

    It 'refuses before replacing anything when the installed copy cannot be backed up' {
        $f = $script:Fixture
        $before = [System.IO.File]::ReadAllText($f.ScriptPath)
        # A file where the backup folder would go makes the backup step fail.
        New-Item -ItemType Directory -Force -Path (Join-Path $f.TempRoot 'work') | Out-Null
        Set-Content -Path (Join-Path (Join-Path $f.TempRoot 'work') 'backup') -Value 'in the way'

        $code = Invoke-FixtureUpdate @{}

        $code | Should -Be 1
        "$($f.Err)" | Should -Match 'could not back up the installed scripts'
        [System.IO.File]::ReadAllText($f.ScriptPath) | Should -Be $before
    }

    It 'fails when the package download fails' {
        $f = $script:Fixture
        $f.MsiInstalled = $true
        $f.ProbeOutput = 'hotshot 0.3.1'
        $fakeMsi = Join-Path $f.TempRoot 'fake.msi'
        Set-Content -Path $fakeMsi -Value 'fake-msi'
        $hash = (Get-FileHash -Path $fakeMsi -Algorithm SHA256).Hash
        $code = Invoke-FixtureUpdate @{ ScriptVersion = 'dev'; DownloadFile = {
                param([string]$Url, [string]$OutFile, [int]$Timeout)
                if ($Url -like '*.sha256') { throw [System.Net.WebException]::new('offline') }
                Copy-Item -LiteralPath $fakeMsi -Destination $OutFile
            } }
        $code | Should -Be 1
        "$($f.Err)" | Should -Match 'could not download the v0\.3\.2 package'
    }

    It 'fails when the published SHA-256 cannot be read' {
        $f = $script:Fixture
        $f.MsiInstalled = $true
        $f.ProbeOutput = 'hotshot 0.3.1'
        $fakeMsi = Join-Path $f.TempRoot 'fake.msi'
        Set-Content -Path $fakeMsi -Value 'fake-msi'
        # The package downloads; the .sha256 sidecar never appears.
        $code = Invoke-FixtureUpdate @{ ScriptVersion = 'dev'; DownloadFile = {
                param([string]$Url, [string]$OutFile, [int]$Timeout)
                if ($Url -like '*hotshot-0.3.2-x64.msi') { Copy-Item -LiteralPath $fakeMsi -Destination $OutFile }
            } }
        $code | Should -Be 1
        "$($f.Err)" | Should -Match 'could not check the v0\.3\.2 package'
    }
}

Describe 'Invoke-HotshotUpdate (release read)' {
    BeforeEach {
        $script:Fixture = New-HotshotUpdateFixture
    }

    AfterEach {
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:Fixture.TempRoot
    }

    It 'fails when the latest release cannot be read' {
        $f = $script:Fixture
        $code = Invoke-HotshotUpdate -ScriptPath $f.ScriptPath -ModulePath $f.ModulePath -ScriptVersion '0.3.1' `
            -GetLatestRelease { param([string]$Url, [int]$Timeout) throw [System.Net.WebException]::new('offline') } `
            -WriteOut { param([string]$Line) [void]$script:Fixture.Out.Add($Line) } `
            -WriteErr { param([string]$Line) [void]$script:Fixture.Err.Add($Line) } `
            -TempRoot (Join-Path $f.TempRoot 'work')

        $code | Should -Be 1
        "$($f.Err)" | Should -Match 'could not read the latest release from https://api\.github\.com'
        "$($f.Err)" | Should -Match 'WebException'
    }
}

Describe 'Invoke-HotshotVersionProbe' {
    BeforeAll {
        $script:WinPS = Get-Command powershell.exe -CommandType Application -ErrorAction SilentlyContinue
    }

    It 'runs a copy of the entry script in a child Windows PowerShell and reports its answer' -Skip:(-not $script:WinPS) {
        $root = (New-Item -ItemType Directory -Force -Path (Join-Path ([IO.Path]::GetTempPath()) ('hotshot-probe-' + [guid]::NewGuid()))).FullName
        # Keep the entry script's -Dir default off the runner's Pictures
        # folder (HOTSHOT_DIR short-circuits it).
        $origDir = $env:HOTSHOT_DIR
        $env:HOTSHOT_DIR = Join-Path $root 'shots'
        try {
            $windowsDir = Split-Path -Parent $PSScriptRoot
            # The real entry script, stamped like an installed copy; the
            # probe must report what the copy says, in a child process.
            $text = Set-HotshotVersionStamp -Text ([System.IO.File]::ReadAllText((Join-Path $windowsDir 'hotshot-capture.ps1'))) -Version '9.9.9'
            [System.IO.File]::WriteAllText((Join-Path $root 'hotshot-capture.ps1'), $text)
            Copy-Item (Join-Path $windowsDir 'HotshotCapture.psm1') (Join-Path $root 'HotshotCapture.psm1')

            $run = Invoke-HotshotVersionProbe -Path (Join-Path $root 'hotshot-capture.ps1')

            $run.ExitCode | Should -Be 0
            $run.Output | Should -Match '^hotshot \d'
        } finally {
            if ($null -ne $origDir) { $env:HOTSHOT_DIR = $origDir } else { Remove-Item Env:HOTSHOT_DIR -ErrorAction SilentlyContinue }
            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $root
        }
    }
}

