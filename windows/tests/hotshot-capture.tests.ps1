BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..' 'HotshotCapture.psm1') -Force
    # The module's diagnostics append to a per-user capture log (issue #414);
    # point the sink at a per-run temp so no test touches the real
    # %LOCALAPPDATA%\Hotshot\capture.log.
    $script:LogDir = Join-Path ([IO.Path]::GetTempPath()) ('hotshot-pester-log-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Force -Path $script:LogDir | Out-Null
    $env:HOTSHOT_LOG_DIR = $script:LogDir
}

AfterAll {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $script:LogDir
    Remove-Item Env:HOTSHOT_LOG_DIR -ErrorAction SilentlyContinue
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

Describe 'Get-HotshotLogPath' {
    It 'defaults to capture.log in the %LOCALAPPDATA% Hotshot folder the installer uses' {
        $base = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { $HOME }
        Get-HotshotLogPath | Should -Be (Join-Path (Join-Path $base 'Hotshot') 'capture.log')
    }

    It 'honors HOTSHOT_LOG_DIR when it is set' {
        $dir = Join-Path $TestDrive 'redirected'
        try {
            $env:HOTSHOT_LOG_DIR = $dir
            Get-HotshotLogPath | Should -Be (Join-Path $dir 'capture.log')
        } finally {
            $env:HOTSHOT_LOG_DIR = $script:LogDir
        }
    }
}

Describe 'Write-HotshotLog' {
    It 'appends a timestamped line and creates the folder on first use' {
        $log = Join-Path $TestDrive 'nested' 'state' 'capture.log'
        Write-HotshotLog -Line 'hotshot [WARN] injection.focus_lost' -LogPath $log
        Test-Path -LiteralPath $log | Should -BeTrue
        $lines = @(Get-Content -LiteralPath $log)
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2} hotshot \[WARN\] injection\.focus_lost$'
    }

    It 'keeps appending rather than rewriting' {
        $log = Join-Path $TestDrive 'append' 'capture.log'
        Write-HotshotLog -Line 'first' -LogPath $log
        Write-HotshotLog -Line 'second' -LogPath $log
        @(Get-Content -LiteralPath $log).Count | Should -Be 2
        @(Get-Content -LiteralPath $log)[-1] | Should -Match ' second$'
    }

    It 'cuts the log back to its most recent half on a line boundary when over the cap' {
        $log = Join-Path $TestDrive 'cap' 'capture.log'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $log) | Out-Null
        1..40 | ForEach-Object { "2026-12-22T00:00:00 filler line $_" } | Set-Content -LiteralPath $log
        $before = (Get-Item -LiteralPath $log).Length
        Write-HotshotLog -Line 'after the cap' -LogPath $log -MaxBytes 300
        $lines = @(Get-Content -LiteralPath $log)
        $before | Should -BeGreaterThan 300
        (Get-Item -LiteralPath $log).Length | Should -BeLessThan $before
        $lines[0] | Should -Match '^2026-12-22T00:00:00 filler line \d+$'   # not a partial line
        $lines[-1] | Should -Match ' after the cap$'
        $lines | Should -Not -Contain '2026-12-22T00:00:00 filler line 1'   # the oldest half is gone
    }

    It 'never throws when the log cannot be written' {
        $dirAsLog = Join-Path $TestDrive 'blocked'
        New-Item -ItemType Directory -Force -Path $dirAsLog | Out-Null   # a directory where the file should be
        { Write-HotshotLog -Line 'hotshot: unwritable' -LogPath $dirAsLog } | Should -Not -Throw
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

    It 'warns instead of failing when the clipboard cannot be rewritten' {
        { Set-HotshotClipboardDataObject -DataObject 'DATA' -SetDataObject { throw 'clipboard busy' } -WarningVariable w -WarningAction SilentlyContinue
            $script:Warnings = $w } | Should -Not -Throw

        $script:Warnings.Count | Should -Be 1
        "$($script:Warnings[0])" | Should -Be 'hotshot: could not rewrite the clipboard: clipboard busy'
        # The same line reaches the per-user capture log (issue #414).
        (Get-Content -LiteralPath (Join-Path $script:LogDir 'capture.log'))[-1] |
            Should -Match ' hotshot: could not rewrite the clipboard: clipboard busy$'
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

        $script:Calls | Should -Be @('foreground:42', 'sleep', 'send:{[}C:\Shots\a{+}b.png{]} ')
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

        $script:Calls | Should -Be @('foreground:42', 'sleep')
        "$($script:Warnings)" | Should -Be 'hotshot [WARN] injection.sendkeys_failed: access denied'
    }

    It 'skips typing with injection.focus_lost when SetForegroundWindow is refused' {
        $fakes = $script:Fakes.Clone()
        $fakes.SetForeground = { param($h) $script:Calls.Add("foreground:$h"); $false }
        $fakes.GetForeground = { [IntPtr]7 }
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls | Should -Be @('foreground:42', 'sleep')
        "$w" | Should -Be 'hotshot [WARN] injection.focus_lost: SetForegroundWindow=False; screenshot saved and on the clipboard'
    }

    It 'skips typing when focus moved away during the sleep even though SetForegroundWindow succeeded' {
        $fakes = $script:Fakes.Clone()
        $fakes.GetForeground = { [IntPtr]7 }
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls | Should -Be @('foreground:42', 'sleep')
        "$w" | Should -Be 'hotshot [WARN] injection.focus_lost: SetForegroundWindow=True; screenshot saved and on the clipboard'
    }

    It 'types when SetForegroundWindow reports false but the terminal is already in the foreground' {
        $fakes = $script:Fakes.Clone()
        $fakes.SetForeground = { param($h) $script:Calls.Add("foreground:$h"); $false }
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        $script:Calls | Should -Be @('foreground:42', 'sleep', 'send:{[}C:\Shots\a.png{]} ')
        $w | Should -BeNullOrEmpty
    }

    It 'appends the warning to the per-user capture log so a hidden-window run can be triaged (issue #414)' {
        $log = Join-Path $script:LogDir 'capture.log'
        $before = if (Test-Path -LiteralPath $log) { @(Get-Content -LiteralPath $log).Count } else { 0 }
        $fakes = $script:Fakes.Clone()
        $fakes.GetForeground = { [IntPtr]7 }
        Invoke-HotshotInjection -Text '[C:\Shots\a.png] ' -TerminalHandle $script:Hwnd -ShotPath 'C:\Shots\a.png' `
            @fakes -WarningVariable w -WarningAction SilentlyContinue

        "$w" | Should -Match 'injection\.focus_lost'
        $lines = @(Get-Content -LiteralPath $log)
        $lines.Count | Should -Be ($before + 1)
        $lines[-1] | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2} hotshot \[WARN\] injection\.focus_lost: SetForegroundWindow=True; screenshot saved and on the clipboard$'
    }
}
