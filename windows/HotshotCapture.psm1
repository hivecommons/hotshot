# Helper functions for hotshot-capture.ps1. Side-effecting collaborators
# (clipboard, Win32, SendKeys, sleeps) are scriptblock parameters that default
# to the real calls so tests can substitute them.

if (-not (Get-Command Get-CimInstance -ErrorAction SilentlyContinue)) {
    function Get-CimInstance {
        param([Parameter(ValueFromRemainingArguments)] [object[]]$ArgumentList)
        throw 'Get-CimInstance is not available in this PowerShell session.'
    }
}

function Get-TargetCli {
    [CmdletBinding()]
    param([uint32]$RootPid)

    if (-not $RootPid) { return 'unknown' }
    $all = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Select-Object ProcessId, ParentProcessId, Name, CommandLine
    if (-not $all) { return 'unknown' }
    $byParent = $all | Group-Object ParentProcessId -AsHashTable -AsString

    $sawPlain = $false
    $sawClaude = $false
    $sawGemini = $false
    $queue = [System.Collections.Generic.Queue[uint32]]::new()
    $queue.Enqueue($RootPid)
    $seen = @{}
    while ($queue.Count -gt 0) {
        $p = $queue.Dequeue()
        if ($seen.ContainsKey($p)) { continue }
        $seen[$p] = $true
        $proc = $all | Where-Object { $_.ProcessId -eq $p }
        foreach ($pr in $proc) {
            $name = if ($pr.Name) { $pr.Name.ToLower() } else { '' }
            $cmd = if ($pr.CommandLine) { $pr.CommandLine.ToLower() } else { '' }
            if ($name -eq 'claude.exe') { $sawClaude = $true }
            if ($name -eq 'gemini.exe') { $sawGemini = $true }
            if ($name -in @('copilot.exe', 'aider.exe', 'opencode.exe')) { $sawPlain = $true }
            # Tokenize quote-aware so a space inside a quoted path ("claude projects")
            # cannot produce a bare 'claude' token.
            foreach ($m in [regex]::Matches($cmd, '"([^"]*)"|(\S+)')) {
                $token = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
                $leaf = ($token -split '[\\/]')[-1] -replace '\.(exe|cmd|bat|ps1|mjs|js|cjs)$', ''
                if ($leaf -eq 'claude' -or $leaf -eq 'claude-code') { $sawClaude = $true }
                if ($leaf -in @('copilot', 'aider', 'opencode')) { $sawPlain = $true }
                if ($leaf -eq 'gemini') { $sawGemini = $true }
            }
        }
        $kids = $byParent["$p"]
        if ($kids) { foreach ($k in $kids) { $queue.Enqueue([uint32]$k.ProcessId) } }
    }
    # Two or more different known CLIs in one tree means a multi-tab terminal
    # server with an unknown focused tab; the plain path is accepted by every
    # CLI, so prefer it.
    $kinds = @($sawClaude, $sawPlain, $sawGemini | Where-Object { $_ }).Count
    if ($kinds -ge 2) { return 'plain' }
    if ($sawClaude) { return 'claude' }
    if ($sawPlain) { return 'plain' }
    if ($sawGemini) { return 'gemini' }
    return 'unknown'
}

# Parity with macOS SHELL_COMMAND_METACHARACTERS and linux has_shell_metachars.
function Test-HotshotShellMetacharacters {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path)

    return ($Path -match '[$`;|&<>!]')
}

function Get-HotshotTypedText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$ShotPath,
        [Parameter(Mandatory)] [ValidateSet('claude', 'plain', 'gemini', 'unknown')] [string]$Cli
    )

    # Parity with the macOS app (HotshotCore.containsControlCharacters): a
    # CR/LF in the path would press Enter mid-string via SendKeys, so paths
    # containing control characters are never typed.
    if ($ShotPath -match '[\x00-\x1F\x7F\u2028\u2029]') { return '' }

    switch ($Cli) {
        'plain' {
            # Double-quoting cannot protect a literal quote, and PowerShell
            # still interpolates `$(...)`/`$var` and backtick escapes inside a
            # double-quoted string, so refuse those (as the bracketed form
            # refuses metacharacters).
            if ($ShotPath -match '["$`]') { return '' }
            # Windows shells take a double-quoted path; quote whenever it has
            # whitespace or a shell metacharacter.
            if ($ShotPath -match '[\s&;|<>!()^%]') { return '"' + $ShotPath + '" ' }
            return $ShotPath + ' '
        }
        'gemini' {
            # Gemini CLI on win32 takes a double-quoted @path and does no
            # backslash unescaping; always quote, since the unquoted parser
            # stops at punctuation. A literal quote would end the string early.
            if ($ShotPath -match '"') { return '' }
            return '@"' + $ShotPath + '" '
        }
        default {
            # The bracketed form is typed verbatim into an unknown shell, so it
            # is refused for shell command metacharacters (the plain form
            # double-quotes them instead, and refuses only a literal quote and
            # the characters PowerShell interpolates inside double quotes).
            if (Test-HotshotShellMetacharacters -Path $ShotPath) { return '' }
            return "[$ShotPath] "
        }
    }
}

function ConvertTo-SendKeysEscaped {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Text)

    return ($Text.ToCharArray() | ForEach-Object {
            if ($_ -in '+', '^', '%', '~', '(', ')', '{', '}', '[', ']') { "{$_}" } else { "$_" }
        }) -join ''
}

# --- Diagnostic logging (issue #77) -------------------------------------------
# Normal diagnostics must never contain screenshot directory paths,
# filenames, generated scripts, or clipboard contents. Set
# HOTSHOT_VERBOSE_LOGGING=1 to opt into raw values for local debugging; this
# stays local-only (no exporter or network flow).

function Get-HotshotVerboseLogging {
    [CmdletBinding()]
    param()
    return $env:HOTSHOT_VERBOSE_LOGGING -eq '1'
}

function Get-RedactedPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Path,
        [bool]$VerboseLogging = (Get-HotshotVerboseLogging)
    )
    if ($VerboseLogging) { return $Path }
    return '<redacted>'
}

function Format-HotshotDiagnostic {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [ValidateSet('INFO', 'WARN', 'ERROR')] [string]$Severity,
        [Parameter(Mandatory)] [string]$Event,
        [string]$Detail
    )
    if ($Detail) { return "hotshot [$Severity] ${Event}: $Detail" }
    return "hotshot [$Severity] $Event"
}

# --- Persistent diagnostic sink (issue #414) ----------------------------------
# Both documented launch modes (Start Menu shortcut, hotshot.ahk) start the
# capture script with a hidden window, so its stderr is discarded and the only
# record of why a capture failed is lost. Append the same already-redacted
# lines to a per-user log so a failed capture can be triaged after the fact.
# Size-capped: once the log outgrows $MaxBytes it is cut back to its most
# recent half, starting at a line boundary. Best-effort by design: a logging
# problem never fails a capture, and nothing leaves the machine.

function Get-HotshotLogPath {
    [CmdletBinding()]
    param()
    # HOTSHOT_LOG_DIR redirects the sink (used by the test suites); the
    # default is capture.log in the %LOCALAPPDATA%\Hotshot folder the
    # installer copies the scripts to. install.ps1 resolves that folder the
    # same way ($env:LOCALAPPDATA, with $HOME as a non-Windows dev fallback).
    if ($env:HOTSHOT_LOG_DIR) { return (Join-Path $env:HOTSHOT_LOG_DIR 'capture.log') }
    $base = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { $HOME }
    return (Join-Path (Join-Path $base 'Hotshot') 'capture.log')
}

function Write-HotshotLog {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Appends one diagnostic line to a per-user log; failures are swallowed and never affect the capture.')]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Line,
        [string]$LogPath = (Get-HotshotLogPath),
        [int64]$MaxBytes = 65536
    )
    try {
        $dir = Split-Path -Parent $LogPath
        if (-not (Test-Path -LiteralPath $dir)) { [void][System.IO.Directory]::CreateDirectory($dir) }
        if (Test-Path -LiteralPath $LogPath) {
            $item = Get-Item -LiteralPath $LogPath
            if ($item.Length -gt $MaxBytes) {
                # Keep the most recent half; start at the next newline so the
                # trimmed log begins at a line boundary, never mid-line.
                $text = [System.IO.File]::ReadAllText($LogPath)
                $keep = $text.Substring([Math]::Max(0, $text.Length - [int]($MaxBytes / 2)))
                $nl = $keep.IndexOf("`n")
                if ($nl -ge 0) { $keep = $keep.Substring($nl + 1) }
                [System.IO.File]::WriteAllText($LogPath, $keep)
            }
        }
        Add-Content -LiteralPath $LogPath -Value ("{0} {1}" -f (Get-Date -Format 'yyyy-MM-ddTHH:mm:ss'), $Line)
    } catch {
        # Swallowed on purpose: diagnostics must never fail a capture.
    }
}

# --- Capture orchestration (issue #129) -------------------------------------
# The [Hotshot.Native] defaults rely on the Add-Type in hotshot-capture.ps1.

function Wait-HotshotClipboardImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [uint32]$SequenceBefore,
        [Parameter(Mandatory)] [datetime]$Deadline,
        [scriptblock]$GetSequence = { [Hotshot.Native]::GetClipboardSequenceNumber() },
        [scriptblock]$ContainsImage = { [System.Windows.Forms.Clipboard]::ContainsImage() },
        [scriptblock]$GetImage = { [System.Windows.Forms.Clipboard]::GetImage() },
        [scriptblock]$Sleep = { Start-Sleep -Milliseconds 250 },
        [scriptblock]$Now = { Get-Date }
    )

    while ((& $Now) -lt $Deadline) {
        & $Sleep
        if ((& $GetSequence) -ne $SequenceBefore) {
            if (& $ContainsImage) {
                $img = & $GetImage
                if ($img) { return $img }
            }
        }
    }
    return $null
}

function Resolve-HotshotDirectory {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Dir)
    # The typed path is read by a terminal whose cwd differs from the shortcut's
    # WorkingDirectory, so expand a leading ~ and anchor relative paths.
    if ($Dir -eq '~' -or $Dir -match '^~[\\/]') {
        $Dir = $HOME + $Dir.Substring(1)
    }
    if (-not [System.IO.Path]::IsPathRooted($Dir)) {
        $Dir = Join-Path (Get-Location).ProviderPath $Dir
    }
    [System.IO.Path]::GetFullPath($Dir)
}

function Get-HotshotShotPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Dir,
        [datetime]$Timestamp = (Get-Date),
        [scriptblock]$Exists = { param($p) Test-Path -LiteralPath $p },
        [scriptblock]$Reserve
    )
    # Millisecond timestamp plus a -N suffix when the name is already taken,
    # so two captures in the same instant never overwrite each other (parity
    # with the macOS app and the Linux port). The name is reserved atomically
    # (CreateNew leaves an empty file), so a concurrent capture cannot pick
    # the same name between the probe and the save.
    if (-not $Reserve) {
        if ($PSBoundParameters.ContainsKey('Exists')) {
            $Reserve = { param($p) -not (& $Exists $p) }.GetNewClosure()
        } else {
            $Reserve = {
                param($p)
                try {
                    [System.IO.File]::Open($p, [System.IO.FileMode]::CreateNew).Dispose()
                    $true
                } catch [System.IO.IOException] {
                    # Only a name collision is retried; other IO errors surface.
                    if (Test-Path -LiteralPath $p) { $false } else { throw }
                }
            }
        }
    }
    $base = "hotshot-{0:yyyyMMdd-HHmmss-fff}" -f $Timestamp
    $path = Join-Path $Dir "$base.png"
    $n = 1
    while (-not (& $Reserve $path)) {
        $path = Join-Path $Dir "$base-$n.png"
        $n++
    }
    return $path
}

function New-HotshotClipboardDataObject {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Builds an in-memory object; no system state changes.')]
    param(
        [Parameter(Mandatory)] [object]$Image,
        [Parameter(Mandatory)] [string]$ShotPath
    )

    $dataObj = New-Object System.Windows.Forms.DataObject
    $dataObj.SetImage($Image)
    $dataObj.SetText($ShotPath)
    $files = New-Object System.Collections.Specialized.StringCollection
    [void]$files.Add($ShotPath)
    $dataObj.SetFileDropList($files)
    return $dataObj
}

function Set-HotshotClipboardDataObject {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Interactive clipboard rewrite; failures only warn.')]
    param(
        [Parameter(Mandatory)] [object]$DataObject,
        [scriptblock]$SetDataObject = { param($o) [System.Windows.Forms.Clipboard]::SetDataObject($o, $true) }
    )

    try {
        & $SetDataObject $DataObject
    } catch {
        $line = "hotshot: could not rewrite the clipboard: $_"
        Write-Warning $line
        Write-HotshotLog -Line $line
    }
}

function Invoke-HotshotInjection {
    [CmdletBinding()]
    param(
        [AllowEmptyString()] [string]$Text,
        [IntPtr]$TerminalHandle = [IntPtr]::Zero,
        [switch]$NoType,
        [Parameter(Mandatory)] [string]$ShotPath,
        [scriptblock]$SetForeground = { param($h) [Hotshot.Native]::SetForegroundWindow($h) },
        [scriptblock]$GetForeground = { [Hotshot.Native]::GetForegroundWindow() },
        [scriptblock]$SendKeys = { param($k) [System.Windows.Forms.SendKeys]::SendWait($k) },
        [scriptblock]$Sleep = { Start-Sleep -Milliseconds 300 }
    )

    $verboseLogging = Get-HotshotVerboseLogging
    if ($NoType) { return }
    if (-not $Text) {
        $refusal = 'injection.control_chars_refused'
        if ($ShotPath -notmatch '[\x00-\x1F\x7F\u2028\u2029]' -and
            ((Test-HotshotShellMetacharacters -Path $ShotPath) -or $ShotPath -match '"')) {
            $refusal = 'injection.shell_metachars_refused'
        }
        $line = Format-HotshotDiagnostic -Severity WARN -Event $refusal `
            -Detail "path=$(Get-RedactedPath -Path $ShotPath -VerboseLogging $verboseLogging)"
        Write-Warning $line
        Write-HotshotLog -Line $line
    } elseif ($TerminalHandle -ne [IntPtr]::Zero) {
        $refocused = & $SetForeground $TerminalHandle
        & $Sleep
        # SetForegroundWindow can be refused (foreground lock, UIPI) and focus
        # can move during the sleep; never type into some other window. The
        # screenshot is already saved and on the clipboard.
        $foreground = & $GetForeground
        if ($null -eq $foreground -or [IntPtr]$foreground -ne $TerminalHandle) {
            $line = Format-HotshotDiagnostic -Severity WARN -Event 'injection.focus_lost' `
                -Detail "SetForegroundWindow=$([bool]$refocused); screenshot saved and on the clipboard"
            Write-Warning $line
            Write-HotshotLog -Line $line
            return
        }
        $escaped = ConvertTo-SendKeysEscaped -Text $Text
        try {
            & $SendKeys $escaped
        } catch {
            $line = Format-HotshotDiagnostic -Severity WARN -Event 'injection.sendkeys_failed' -Detail "$_"
            Write-Warning $line
            Write-HotshotLog -Line $line
        }
    } else {
        $line = Format-HotshotDiagnostic -Severity WARN -Event 'injection.no_foreground_terminal'
        Write-Warning $line
        Write-HotshotLog -Line $line
    }
}

Export-ModuleMember -Function Get-TargetCli, Get-HotshotTypedText, ConvertTo-SendKeysEscaped, `
    Get-HotshotVerboseLogging, Get-RedactedPath, Format-HotshotDiagnostic, `
    Get-HotshotLogPath, Write-HotshotLog, `
    Wait-HotshotClipboardImage, Get-HotshotShotPath, Resolve-HotshotDirectory, New-HotshotClipboardDataObject, `
    Set-HotshotClipboardDataObject, Invoke-HotshotInjection
