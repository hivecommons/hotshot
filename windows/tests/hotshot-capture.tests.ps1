BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..' 'HotshotCapture.psm1') -Force
    # The module functions mirror diagnostics into a local log (issue #414).
    # Point the whole suite at a temp file so no test writes to the real
    # LOCALAPPDATA, and restore the original environment afterwards.
    $script:SuiteLogDir = New-Item -ItemType Directory -Force -Path (Join-Path ([IO.Path]::GetTempPath()) ('hotshot-tests-' + [guid]::NewGuid()))
    $script:OrigLogFile = $env:HOTSHOT_LOG_FILE
    $script:SuiteLogFile = Join-Path $script:SuiteLogDir 'capture.log'
    $env:HOTSHOT_LOG_FILE = $script:SuiteLogFile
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
