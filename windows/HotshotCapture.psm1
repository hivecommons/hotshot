# Helper functions for hotshot-capture.ps1. Side-effecting collaborators
# (clipboard, Win32, SendKeys, sleeps) are scriptblock parameters that default
# to the real calls so tests can substitute them.
#
# This file is UTF-8 with a BOM, and must stay that way: Windows PowerShell
# 5.1 (the host both launchers start the capture script with) reads a
# BOM-less file as ANSI, where the em dash in the double-quoted update
# messages becomes a smart quote that ends the string early and breaks the
# module's parse. The winps test suite catches a lost BOM in CI.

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
    $cimError = $null
    $all = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue -ErrorVariable cimError |
        Select-Object ProcessId, ParentProcessId, Name, CommandLine
    if (-not $all) {
        # A running Windows session always has processes, so an empty answer
        # means the query failed. Parity with the macOS and Linux event: without
        # it the fallback reads as an ordinary `cli=unknown` detection. The
        # error id names the failure and carries no path or command line.
        $reason = 'no processes returned'
        if ($cimError) { $reason = $cimError[0].FullyQualifiedErrorId }
        Write-HotshotDiagnostic -Severity WARN -Event 'cli.detection_unavailable' `
            -Detail "Win32_Process query failed: $reason"
        return 'unknown'
    }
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
            # The process Name is matched with the same leaf-and-extension rule
            # as the CommandLine tokens below (contract/ai-cli-targets.json):
            # claude-code.exe must classify like a claude-code argv token, which
            # the previous .exe-suffixed literals missed.
            $nameLeaf = ($name -split '[\\/]')[-1] -replace '\.(exe|cmd|bat|ps1|mjs|js|cjs)$', ''
            if ($nameLeaf -eq 'claude' -or $nameLeaf -eq 'claude-code') { $sawClaude = $true }
            if ($nameLeaf -in @('copilot', 'aider', 'opencode')) { $sawPlain = $true }
            if ($nameLeaf -eq 'gemini') { $sawGemini = $true }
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

# --- Fatal-failure user notification (issue #415) -----------------------------
# Both Windows launchers start hotshot-capture.ps1 with a hidden window
# (-WindowStyle Hidden from the Start Menu shortcut, "Hide" from hotshot.ahk),
# so Fail's Write-Error text is never rendered anywhere: a fatal capture
# failure gave the user no visible signal at all. Parity with the Linux
# port's die (notify-send) and the macOS app's user notifications: surface
# the failure as a toast carrying the already-redacted message. Local-only;
# nothing leaves the machine.

function ConvertTo-HotshotToastXml {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Message
    )

    # The message carries Get-RedactedPath's literal "<redacted>" and, with
    # HOTSHOT_VERBOSE_LOGGING=1, raw .NET error text, so every XML
    # metacharacter must be escaped: LoadXml would otherwise fail (or accept
    # "<redacted>" as markup) and the toast would never show.
    $escaped = [System.Security.SecurityElement]::Escape($Message)
    return ('<toast><visual><binding template="ToastGeneric"><text>hotshot</text>' +
        "<text>$escaped</text></binding></visual></toast>")
}

function Show-HotshotWinRtToast {
    # Private (not exported): the toast itself. Loading the WinRT types
    # throws where the Windows Runtime projection is unavailable (pwsh 7 on
    # .NET 5+, Server Core) - that exception is how
    # Show-HotshotFailureNotification selects its fallback, so it must
    # propagate, never be swallowed here.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Message,
        # Toasts are attributed to an AppUserModelId; the notification
        # platform can silently drop an unregistered one, so borrow the AUMID
        # of powershell.exe - both launchers start the script with it.
        [string]$AppId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
    )

    $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
    $null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
    $xml.LoadXml((ConvertTo-HotshotToastXml -Message $Message))
    $toast = New-Object Windows.UI.Notifications.ToastNotification $xml
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($AppId).Show($toast)
}

function Show-HotshotMessageBox {
    # Private (not exported): the fallback for hosts where the WinRT toast
    # projection is unavailable. MessageBox creates its own top-level window,
    # so it is visible even though both launchers hide the script's console.
    # WinForms is loaded by the entry script (Set-HotshotClipboardDataObject
    # relies on that too).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Message,
        [string]$Caption = 'hotshot'
    )

    [void][System.Windows.Forms.MessageBox]::Show($Message, $Caption,
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error)
}

function Show-HotshotFailureNotification {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Message,
        [scriptblock]$ShowToast,
        [scriptblock]$ShowFallback
    )

    if (-not $ShowToast) {
        $ShowToast = { param([string]$m) Show-HotshotWinRtToast -Message $m }
    }
    if (-not $ShowFallback) {
        $ShowFallback = { param([string]$m) Show-HotshotMessageBox -Message $m }
    }
    try {
        & $ShowToast $Message
    } catch {
        try {
            & $ShowFallback $Message
        } catch {
            # The notification is best-effort: failing to surface the message
            # must never replace the fatal error the user needs. Routed through
            # Write-HotshotDiagnostic so it is mirrored to the local log like
            # every other diagnostic (#414), even though the fatal line itself
            # is already mirrored by Fail. The raw ErrorRecord is unbounded, so
            # only the exception type is logged unless HOTSHOT_VERBOSE_LOGGING=1
            # (#77, #494), the same shape as clipboard.rewrite_failed (#477).
            $notifyError = $_.Exception.GetBaseException()
            $detail = $notifyError.GetType().Name
            if (Get-HotshotVerboseLogging) { $detail = "${detail}: $($notifyError.Message)" }
            Write-HotshotDiagnostic -Severity WARN -Event 'notify.user_failed' -Detail $detail
        }
    }
}

# --- Local diagnostic sink (issue #414) ---------------------------------------
# The Start Menu shortcut and hotshot.ahk launch hotshot-capture.ps1 with a
# hidden window, so its stderr — every warning and fatal message — is
# unreachable when a hotkey capture fails. Each diagnostic line is mirrored,
# best-effort, into a bounded per-user log. Override the location with
# HOTSHOT_LOG_FILE and the cap (bytes) with HOTSHOT_LOG_MAX_BYTES. Like every
# other diagnostic (#77) this stays local-only: no exporter, no network flow.

# Every hotkey press is a fresh process appending to the one shared log, so each
# mirrored line is stamped "<local time> run=<run id>" (#517) and lines group by
# run even when concurrent captures interleave. The id is start time plus pid;
# neither is sensitive (#77).
$script:HotshotRunId = '{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $PID

function Get-HotshotLogPath {
    [CmdletBinding()]
    param()
    if ($env:HOTSHOT_LOG_FILE) { return $env:HOTSHOT_LOG_FILE }
    if (-not $env:LOCALAPPDATA) { return $null }
    return Join-Path $env:LOCALAPPDATA 'Hotshot\capture.log'
}

function Add-HotshotDiagnosticLog {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Best-effort local log append; failures are swallowed and never change capture behaviour.')]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Line,
        [int]$MaxBytes = 65536
    )
    $path = Get-HotshotLogPath
    if (-not $path) { return }
    # HOTSHOT_LOG_MAX_BYTES overrides the default cap; an explicit -MaxBytes
    # argument wins, and a non-numeric value is ignored rather than breaking
    # the call (a broken sink must never fail a capture). Zero is rejected
    # like a non-numeric value and falls back to the default: a 0-byte cap
    # does not bound the log, it empties it after every appended line
    # (keep = Length - 0/2 leaves Substring(Length), the empty string), the
    # same misconfiguration the Linux guard rejects as "not a positive
    # integer" (#567, #525).
    if (-not $PSBoundParameters.ContainsKey('MaxBytes') -and $env:HOTSHOT_LOG_MAX_BYTES -match '^\d+$' -and [int]$env:HOTSHOT_LOG_MAX_BYTES -gt 0) {
        $MaxBytes = [int]$env:HOTSHOT_LOG_MAX_BYTES
    }
    try {
        $dir = Split-Path -Parent $path
        if ($dir) { [System.IO.Directory]::CreateDirectory($dir) | Out-Null }
        [System.IO.File]::AppendAllText($path, "$(Get-Date -Format 'yyyy-MM-ddTHH:mm:ssK') run=$script:HotshotRunId $Line`r`n")
        if ((Get-Item -LiteralPath $path).Length -gt $MaxBytes) {
            # Keep only the newest half so the log stays bounded.
            $text = [System.IO.File]::ReadAllText($path)
            $keep = [Math]::Max(0, $text.Length - [int]($MaxBytes / 2))
            [System.IO.File]::WriteAllText($path, $text.Substring($keep))
        }
    } catch {
        # A broken sink (read-only folder, full disk) must never fail a capture.
    }
}

function Write-HotshotDiagnostic {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [ValidateSet('INFO', 'WARN', 'ERROR')] [string]$Severity,
        [Parameter(Mandatory)] [string]$Event,
        [string]$Detail
    )
    $line = Format-HotshotDiagnostic -Severity $Severity -Event $Event -Detail $Detail
    Write-Warning $line
    Add-HotshotDiagnosticLog -Line $line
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
        # The capture carries on (the path is still typed), so this WARN line
        # is the only evidence the clipboard does not hold the screenshot. Like
        # the save and reservation errors in hotshot-capture.ps1, only the
        # exception type is logged unless HOTSHOT_VERBOSE_LOGGING=1 (#77, #477).
        $rewriteError = $_.Exception.GetBaseException()
        $detail = $rewriteError.GetType().Name
        if (Get-HotshotVerboseLogging) { $detail = "${detail}: $($rewriteError.Message)" }
        Write-HotshotDiagnostic -Severity WARN -Event 'clipboard.rewrite_failed' -Detail $detail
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
        [scriptblock]$Sleep = { Start-Sleep -Milliseconds 300 },
        # Info-level diagnostics go to stderr like the other events (the
        # warning stream is reserved for WARN) and are mirrored to the local
        # log like every other diagnostic line (#414); injectable for the
        # Pester suite like every other collaborator.
        [scriptblock]$WriteInfo = {
            param([string]$Line)
            [Console]::Error.WriteLine($Line)
            Add-HotshotDiagnosticLog -Line $Line
        }
    )

    $verboseLogging = Get-HotshotVerboseLogging
    if ($NoType) { return }
    if (-not $Text) {
        $refusal = 'injection.control_chars_refused'
        if ($ShotPath -notmatch '[\x00-\x1F\x7F\u2028\u2029]' -and
            ((Test-HotshotShellMetacharacters -Path $ShotPath) -or $ShotPath -match '"')) {
            $refusal = 'injection.shell_metachars_refused'
        }
        Write-HotshotDiagnostic -Severity WARN -Event $refusal `
            -Detail "path=$(Get-RedactedPath -Path $ShotPath -VerboseLogging $verboseLogging)"
    } elseif ($TerminalHandle -ne [IntPtr]::Zero) {
        # Parity with the macOS app's injection.ctrl_v: confirms an attempt
        # was made, so a following focus_lost / sendkeys_failed warning is
        # distinguishable from "nothing was attempted".
        & $WriteInfo (Format-HotshotDiagnostic -Severity INFO -Event 'injection.typed')
        $refocused = & $SetForeground $TerminalHandle
        & $Sleep
        # SetForegroundWindow can be refused (foreground lock, UIPI) and focus
        # can move during the sleep; never type into some other window. The
        # screenshot is already saved and on the clipboard.
        $foreground = & $GetForeground
        if ($null -eq $foreground -or [IntPtr]$foreground -ne $TerminalHandle) {
            Write-HotshotDiagnostic -Severity WARN -Event 'injection.focus_lost' `
                -Detail "SetForegroundWindow=$([bool]$refocused); screenshot saved and on the clipboard"
            return
        }
        $escaped = ConvertTo-SendKeysEscaped -Text $Text
        try {
            & $SendKeys $escaped
        } catch {
            # The raw ErrorRecord can echo material built from the screenshot
            # path (a SendKeys parse error names the offending token), so only
            # a bounded summary is logged unless HOTSHOT_VERBOSE_LOGGING=1
            # (#77, #494), the same shape as clipboard.rewrite_failed (#477):
            # the exception type, plus whether the escaped keystroke string
            # itself was rejected (an ArgumentException from SendKeys) as a
            # stable boolean.
            $sendkeysError = $_.Exception.GetBaseException()
            $detail = "$($sendkeysError.GetType().Name); keystroke_parse=$($sendkeysError -is [System.ArgumentException])"
            if ($verboseLogging) { $detail = "${detail}: $($sendkeysError.Message)" }
            Write-HotshotDiagnostic -Severity WARN -Event 'injection.sendkeys_failed' -Detail $detail
        }
    } else {
        Write-HotshotDiagnostic -Severity WARN -Event 'injection.no_foreground_terminal'
    }
}

# --- Version and self-update (issue #543) --------------------------------------
# The Windows port has no menu, so "show the version" and "update when a
# newer release is available" are commands on the entry script (-Version,
# -CheckUpdate, -Update). Those commands run from a terminal on purpose,
# unlike the documented hotkey launch (whose console is hidden), so they
# print straight to stdout/stderr where the user is looking: they use
# neither Show-HotshotFailureNotification (whose toast exists for hotkey
# launches) nor the diagnostic events, and the capture path never calls
# into them — pressing the hotkey contacts no network and waits for no
# update. Side-effecting collaborators (registry, network, archive, child
# processes, msiexec) are scriptblock parameters that default to the real
# calls, like everywhere else in this module.

# Ceiling (seconds) for every request the version commands make, so a
# blocked network cannot hang the terminal. HOTSHOT_UPDATE_TIMEOUT overrides
# it, mirroring the Linux port's variable of the same name. Zero is rejected
# like a non-numeric value and falls back to the default: the callers use
# 0 as their "unset" sentinel, so a zero here would survive as -TimeoutSec 0,
# which PowerShell reads as an infinite timeout — the exact hang the
# ceiling exists to prevent (#567).
function Get-HotshotUpdateTimeout {
    [CmdletBinding()]
    param()
    if ($env:HOTSHOT_UPDATE_TIMEOUT -match '^\d+$' -and [int]$env:HOTSHOT_UPDATE_TIMEOUT -gt 0) { return [int]$env:HOTSHOT_UPDATE_TIMEOUT }
    return 10
}

# The releases every version command asks (anonymous HTTPS, this project's
# own). One definition: Get-HotshotLatestRelease and Invoke-HotshotUpdate
# both default their $ApiUrl to it, and the entry script's -CheckUpdate error
# names the same URL.
$script:HotshotReleasesApiUrl = 'https://api.github.com/repos/hivecommons/hotshot/releases/latest'

# Windows PowerShell 5.1 negotiates TLS 1.0 by default, which GitHub refuses;
# ask for TLS 1.2 before any request the version commands make. One
# definition both request paths (the release read and the file download)
# call, so they cannot drift apart.
function Set-HotshotTls12 {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Only ORs TLS 1.2 into the protocol list the version commands already use.')]
    param()

    [Net.ServicePointManager]::SecurityProtocol = `
        [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
}

# Compare two release versions (X.Y.Z, the shape Test-HotshotReleaseVersion
# accepts) field by field (#543): returns '<', '=' or '>' rather than a
# boolean, which cannot carry all three states. Three fields exactly, the
# shape contract/version-fixtures.json pins for every port — the macOS
# app's ReleaseVersion compares the same three. The callers pass versions
# the guard accepted; anything else would make the [int] casts throw.
function Compare-HotshotVersion {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string]$Left,
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string]$Right
    )

    $a = @($Left -split '\.')
    $b = @($Right -split '\.')
    for ($i = 0; $i -lt 3; $i++) {
        $va = if ($i -lt $a.Count) { [int]$a[$i] } else { 0 }
        $vb = if ($i -lt $b.Count) { [int]$b[$i] } else { 0 }
        if ($va -lt $vb) { return '<' }
        if ($va -gt $vb) { return '>' }
    }
    return '='
}

# True when $Version is a plain three-field release version (X.Y.Z), the
# only shape the version commands compare and stamp — the same contract
# every port's updater enforces (contract/version-fixtures.json); 'dev', a
# leading 'v', two-field and four-field numbers, prerelease suffixes and
# anything else are not.
function Test-HotshotReleaseVersion {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string]$Version
    )

    return ($Version -cmatch '^\d+\.\d+\.\d+$')
}

# Detects an install made from the hotshot-X.Y.Z-x64.msi package. Windows
# Installer publishes the package's Add/Remove Programs entry (what Settings
# > Apps shows) under the Uninstall registry keys, with the package's
# ProductVersion as DisplayVersion — the one place an MSI install records
# its version, since the scripts the package drops are the same 'dev'
# placeholder copies windows\install.ps1 installs. Per-user packages land in
# HKCU, a per-machine install (the MSI is built per-user, but msiexec can be
# forced to install it for all users) in HKLM; the updater never runs as
# administrator, so that case is reported instead of updated.
function Get-HotshotMsiInstall {
    [CmdletBinding()]
    param(
        # All Add/Remove Programs entries as objects with DisplayName /
        # DisplayVersion / PSPath, user hive first.
        [scriptblock]$GetEntries = {
            $roots = @(
                'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
                'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
                'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
            )
            foreach ($root in $roots) {
                if (Test-Path -LiteralPath $root) {
                    Get-ItemProperty -Path (Join-Path $root '*') -ErrorAction SilentlyContinue
                }
            }
        }
    )

    $entries = @(& $GetEntries | Where-Object { $_ })
    $match = @($entries | Where-Object { "$($_.DisplayName)" -eq 'hotshot' })
    if (-not $match.Count) {
        return [pscustomobject]@{ Installed = $false; Version = ''; Machine = $false }
    }
    $entry = $match[0]
    # The PSPath of an HKLM entry names HKEY_LOCAL_MACHINE; an HKCU entry
    # (the per-user package this project ships) does not.
    $machine = ("$($entry.PSPath)" -match 'HKEY_LOCAL_MACHINE')
    return [pscustomobject]@{
        Installed = $true
        Version   = "$($entry.DisplayVersion)"
        Machine   = $machine
    }
}

# The version -Version reports: the MSI package's recorded version for an
# MSI install (its scripts carry the 'dev' placeholder), the placeholder
# windows\install.ps1 stamped for a script install.
function Get-HotshotInstalledVersion {
    [CmdletBinding()]
    param(
        [AllowEmptyString()] [string]$ScriptVersion = 'dev',
        [scriptblock]$GetMsiInstall
    )

    if (-not $GetMsiInstall) {
        $GetMsiInstall = { Get-HotshotMsiInstall }
    }
    $msi = & $GetMsiInstall
    if ($msi.Installed) { return "$($msi.Version)" }
    return $ScriptVersion
}

# The newest published release, from this project's own releases over HTTPS
# — an anonymous GET carrying nothing about the user. Returns an object with
# the release's Version (X.Y.Z, no 'v') and the download URLs of the Windows
# MSI package and the SHA-256 published next to it ($null when the release
# carries none); throws when the answer is unreadable or not a plain release.
function Get-HotshotLatestRelease {
    [CmdletBinding()]
    param(
        [string]$ApiUrl = $script:HotshotReleasesApiUrl,
        [int]$TimeoutSec = 0,
        [scriptblock]$FetchJson
    )

    if ($TimeoutSec -le 0) { $TimeoutSec = Get-HotshotUpdateTimeout }
    if (-not $FetchJson) {
        $FetchJson = {
            param([string]$Uri, [int]$Timeout)
            Set-HotshotTls12
            Invoke-RestMethod -Uri $Uri -TimeoutSec $Timeout -ErrorAction Stop
        }
    }
    $release = & $FetchJson $ApiUrl $TimeoutSec
    if (-not $release -or -not "$($release.tag_name)") {
        throw 'the latest-release answer named no tag'
    }
    # A tag names a release exactly when it is 'v' + X.Y.Z — the strict
    # shape every port's updater accepts (contract/version-fixtures.json) —
    # so a tag without the leading 'v' (or with odd casing) is refused here
    # just as the macOS app's ReleaseVersion(tag:) refuses it.
    $tag = "$($release.tag_name)"
    $version = ''
    if ($tag.StartsWith('v')) { $version = $tag.Substring(1) }
    if (-not (Test-HotshotReleaseVersion -Version $version)) {
        throw "the latest-release tag '$tag' is not a plain release version"
    }
    $assets = @($release.assets)
    $msi = @($assets | Where-Object { "$($_.name)" -eq "hotshot-$version-x64.msi" })
    $sha = @($assets | Where-Object { "$($_.name)" -eq "hotshot-$version-x64.msi.sha256" })
    $msiUrl = $null
    if ($msi.Count) { $msiUrl = "$($msi[0].browser_download_url)" }
    $shaUrl = $null
    if ($sha.Count) { $shaUrl = "$($sha[0].browser_download_url)" }
    return [pscustomobject]@{
        Version      = $version
        MsiUrl       = $msiUrl
        MsiSha256Url = $shaUrl
    }
}

# The one line `hotshot-capture.ps1 -CheckUpdate` prints: whether a newer
# release is published, in the words the Linux port's --check-update uses.
function Get-HotshotUpdateMessage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string]$Current,
        [Parameter(Mandatory = $true)] [string]$Latest
    )

    if ($Current -eq 'dev') {
        return "hotshot dev (development copy); latest release: $Latest"
    }
    switch (Compare-HotshotVersion -Left $Current -Right $Latest) {
        '<' { return "hotshot $Current -> $Latest is available; run 'hotshot-capture.ps1 -Update' to install it" }
        '=' { return "hotshot $Current (up to date)" }
        default { return "hotshot $Current is newer than the latest release ($Latest) — not updating" }
    }
}

# Stamps a release into the entry script's placeholder line — the same
# rewrite windows\install.ps1 performs at install time and -Update performs
# on the staged copy. A literal string replace (not -replace): the
# replacement text contains '$', which the regex replacement syntax would
# otherwise reinterpret. Throws when the placeholder is not there exactly
# once, so a source whose placeholder moved cannot silently install with a
# stale stamp.
function Set-HotshotVersionStamp {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Builds the stamped text in memory; the caller writes it.')]
    param(
        [Parameter(Mandatory = $true)] [string]$Text,
        [Parameter(Mandatory = $true)] [string]$Version
    )

    $placeholder = '$script:HotshotVersion = ''dev'''
    $count = [regex]::Matches($Text, [regex]::Escape($placeholder)).Count
    if ($count -ne 1) {
        throw "the script has $count '$placeholder' placeholder lines to stamp; expected exactly one"
    }
    return $Text.Replace($placeholder, ('$script:HotshotVersion = ''' + $Version + ''''))
}

# Downloads one file over HTTPS with the update timeout. Separate function
# so Invoke-HotshotUpdate and Get-HotshotStagedRelease can inject the same
# default. Invoke-WebRequest's progress bar makes downloads crawl in some
# hosts, so it is turned off for the call.
function Save-HotshotHttpsFile {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Writes only the caller-named download target; the updater refuses to run as administrator.')]
    param(
        [Parameter(Mandatory = $true)] [string]$Url,
        [Parameter(Mandatory = $true)] [string]$OutFile,
        [int]$TimeoutSec = 0
    )

    if ($TimeoutSec -le 0) { $TimeoutSec = Get-HotshotUpdateTimeout }
    Set-HotshotTls12
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $Url -OutFile $OutFile -TimeoutSec $TimeoutSec -ErrorAction Stop
}

# Runs a hotshot-capture.ps1 copy's own -Version command in a child Windows
# PowerShell — the host both launchers start the script with — and returns
# its exit code and stdout, so the updater can check a downloaded or newly
# installed copy without trusting it to be loaded in this process.
function Invoke-HotshotVersionProbe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path
    )

    # Redirecting a native command's stderr under $ErrorActionPreference
    # 'Stop' turns its first stderr line into a terminating error on Windows
    # PowerShell 5.1, and a failed probe writes to stderr, so relax it for
    # the call.
    $ErrorActionPreference = 'Continue'
    $out = @(& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $Path -Version 2>$null)
    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = "$(@($out))" }
}

# Default collaborators the update commands share, defined once so the
# stager's and the updater's copies cannot drift apart: Invoke-HotshotUpdate
# resolves them (these, or the scriptblocks its caller passed) and hands them
# down to Get-HotshotStagedRelease; the tests inject their own.
$script:HotshotDownloadFile = {
    param([string]$Url, [string]$OutFile, [int]$Timeout)
    Save-HotshotHttpsFile -Url $Url -OutFile $OutFile -TimeoutSec $Timeout
}
$script:HotshotExpandArchive = {
    param([string]$Zip, [string]$Destination)
    Expand-Archive -Path $Zip -DestinationPath $Destination -ErrorAction Stop
}
$script:HotshotRunScript = {
    param([string]$Path)
    Invoke-HotshotVersionProbe -Path $Path
}

# Downloads a release's source archive, unpacks windows\ from it, stamps the
# release into the staged entry script, and checks the staged copy before
# anything touches the installed files: it must parse, run, and report
# exactly the release asked for (-ExpectVersion — the version the staged
# copy's -Version reports, which is the release for a script install and the
# still-installed MSI's version for an MSI install, whose record the staged
# copy's -Version consults). Returns Ok with the staged file paths, or the
# Reason it cannot be used.
function Get-HotshotStagedRelease {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Writes only inside the caller-named staging directory.')]
    param(
        [Parameter(Mandatory = $true)] [string]$Version,
        [Parameter(Mandatory = $true)] [string]$TempRoot,
        [string]$ExpectVersion = $Version,
        [int]$TimeoutSec = 0,
        [scriptblock]$DownloadFile,
        [scriptblock]$ExpandArchive,
        [scriptblock]$RunScript
    )

    if ($TimeoutSec -le 0) { $TimeoutSec = Get-HotshotUpdateTimeout }
    if (-not $DownloadFile) { $DownloadFile = $script:HotshotDownloadFile }
    if (-not $ExpandArchive) { $ExpandArchive = $script:HotshotExpandArchive }
    if (-not $RunScript) { $RunScript = $script:HotshotRunScript }
    New-Item -ItemType Directory -Force -Path $TempRoot | Out-Null

    # The "Source (zip)" asset of the release's tag, over HTTPS from this
    # project's own releases only.
    $zip = Join-Path $TempRoot "hotshot-v$Version.zip"
    try {
        & $DownloadFile "https://github.com/hivecommons/hotshot/archive/refs/tags/v$Version.zip" $zip $TimeoutSec
    } catch {
        $e = $_.Exception.GetBaseException()
        return [pscustomobject]@{ Ok = $false; Reason = "could not download the v$Version release archive ($($e.GetType().Name))" }
    }
    $extract = Join-Path $TempRoot 'release'
    try {
        & $ExpandArchive $zip $extract
    } catch {
        return [pscustomobject]@{ Ok = $false; Reason = "could not unpack the v$Version release archive ($($_.Exception.GetBaseException().GetType().Name))" }
    }
    if (-not (Test-Path -LiteralPath $extract)) {
        return [pscustomobject]@{ Ok = $false; Reason = "could not unpack the v$Version release archive" }
    }
    # GitHub names the archive's root directory after the release; accept
    # whatever it is. An archive without the windows scripts — or one whose
    # extraction left several roots — matches no single directory.
    $winDirs = @(
        Get-ChildItem -Path $extract -Directory -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName 'windows' } |
            Where-Object { Test-Path -LiteralPath $_ }
    )
    if ($winDirs.Count -ne 1) {
        return [pscustomobject]@{ Ok = $false; Reason = "the v$Version release archive has no single windows folder" }
    }
    $newScript = Join-Path $winDirs[0] 'hotshot-capture.ps1'
    $newModule = Join-Path $winDirs[0] 'HotshotCapture.psm1'
    if (-not (Test-Path -LiteralPath $newScript) -or -not (Test-Path -LiteralPath $newModule)) {
        return [pscustomobject]@{ Ok = $false; Reason = "the v$Version release archive has no windows\hotshot-capture.ps1 or no HotshotCapture.psm1" }
    }

    # Stage the scripts with the release stamped into the entry script, next
    # to the module it imports (the probe below runs the staged copy, which
    # imports the module from its own folder).
    $stage = Join-Path $TempRoot 'stage'
    try {
        $text = Set-HotshotVersionStamp -Text ([System.IO.File]::ReadAllText($newScript)) -Version $Version
    } catch {
        return [pscustomobject]@{ Ok = $false; Reason = "$($_.Exception.Message)" }
    }
    $stagedScript = Join-Path $stage 'hotshot-capture.ps1'
    try {
        New-Item -ItemType Directory -Force -Path $stage -ErrorAction Stop | Out-Null
        [System.IO.File]::WriteAllText($stagedScript, $text)
        Copy-Item -LiteralPath $newModule -Destination (Join-Path $stage 'HotshotCapture.psm1') -Force -ErrorAction Stop
    } catch {
        return [pscustomobject]@{ Ok = $false; Reason = "could not stage the v$Version scripts ($($_.Exception.GetBaseException().GetType().Name))" }
    }
    $ahk = $null
    $newAhk = Join-Path $winDirs[0] 'hotshot.ahk'
    if (Test-Path -LiteralPath $newAhk) { $ahk = $newAhk }

    # bash -n's equivalent: the staged script must parse before it runs.
    $parseErrors = $null
    [void][System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$parseErrors)
    if (@($parseErrors).Count) {
        return [pscustomobject]@{ Ok = $false; Reason = "the downloaded v$Version script does not parse" }
    }
    $run = & $RunScript $stagedScript
    if ($run.ExitCode -ne 0 -or "$($run.Output)" -ne "hotshot $ExpectVersion") {
        return [pscustomobject]@{ Ok = $false; Reason = "the downloaded v$Version script did not verify (it reported '$($run.Output)')" }
    }
    return [pscustomobject]@{
        Ok     = $true
        Script = $stagedScript
        Module = (Join-Path $stage 'HotshotCapture.psm1')
        Ahk    = $ahk
        Reason = ''
    }
}

# `hotshot-capture.ps1 -Update`: replace the installed copy with the newest
# release when one is newer, and do nothing when it is not. A development
# copy (no recorded version), or one ahead of the latest release, is never
# moved backwards. The download is HTTPS from this project's own releases
# only, and no administrator rights are ever requested: an install made from
# the hotshot-X.Y.Z-x64.msi package is updated with that package (its
# SHA-256 checked against the one published with the release), an install
# made with windows\install.ps1 with the scripts from the release — never
# one over the other (runbooks/release-rollback.md). The old copy stays in
# place until the new one has been checked, and is put back if the check of
# the installed copy fails. Returns 0 when done or nothing was needed, 1 on
# failure; prints progress to $WriteOut and failures to $WriteErr.
function Invoke-HotshotUpdate {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Per-user self-update the user asked for with -Update; never elevates and restores the previous copy when verification fails.')]
    param(
        # The running entry script and the module beside it (what -Update
        # replaces for a script install; what -Version re-runs for an MSI
        # install's verification).
        [Parameter(Mandatory = $true)] [string]$ScriptPath,
        [Parameter(Mandatory = $true)] [string]$ModulePath,
        [AllowEmptyString()] [string]$ScriptVersion = 'dev',
        [string]$ApiUrl = $script:HotshotReleasesApiUrl,
        [int]$TimeoutSec = 0,
        [scriptblock]$GetMsiInstall,
        [scriptblock]$GetLatestRelease,
        [scriptblock]$DownloadFile,
        [scriptblock]$ExpandArchive,
        [scriptblock]$RunScript,
        [scriptblock]$RunMsi,
        [scriptblock]$WriteOut = { param([string]$Line) [Console]::Out.WriteLine($Line) },
        [scriptblock]$WriteErr = { param([string]$Line) [Console]::Error.WriteLine($Line) },
        # Staging directory (tests pass their own; the default is removed on exit).
        [string]$TempRoot
    )

    if ($TimeoutSec -le 0) { $TimeoutSec = Get-HotshotUpdateTimeout }
    if (-not $GetMsiInstall) { $GetMsiInstall = { Get-HotshotMsiInstall } }
    if (-not $GetLatestRelease) {
        $GetLatestRelease = {
            param([string]$Url, [int]$Timeout)
            Get-HotshotLatestRelease -ApiUrl $Url -TimeoutSec $Timeout
        }
    }
    if (-not $DownloadFile) { $DownloadFile = $script:HotshotDownloadFile }
    if (-not $ExpandArchive) { $ExpandArchive = $script:HotshotExpandArchive }
    if (-not $RunScript) { $RunScript = $script:HotshotRunScript }
    if (-not $RunMsi) {
        # msiexec /i or /x with the package path, silent, per-user — the
        # same invocation the CI packaging job uses, which needs no
        # elevation for this per-user MSI.
        $RunMsi = {
            param([string]$MsiPath, [switch]$Uninstall)
            $verb = '/i'
            if ($Uninstall) { $verb = '/x' }
            $p = Start-Process msiexec.exe -ArgumentList $verb, "`"$MsiPath`"", '/qn' -Wait -PassThru
            return $p.ExitCode
        }
    }

    $removeTemp = $false
    if (-not $TempRoot) {
        $TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('hotshot-update-' + [guid]::NewGuid())
        $removeTemp = $true
    }
    New-Item -ItemType Directory -Force -Path $TempRoot | Out-Null
    try {
        return (Update-HotshotInstalledCopy -ScriptPath $ScriptPath -ModulePath $ModulePath -ScriptVersion $ScriptVersion `
                -ApiUrl $ApiUrl -TimeoutSec $TimeoutSec -GetMsiInstall $GetMsiInstall -GetLatestRelease $GetLatestRelease `
                -DownloadFile $DownloadFile -ExpandArchive $ExpandArchive -RunScript $RunScript -RunMsi $RunMsi `
                -WriteOut $WriteOut -WriteErr $WriteErr -TempRoot $TempRoot)
    } finally {
        if ($removeTemp) {
            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue -LiteralPath $TempRoot
        }
    }
}

# Private (not exported): Invoke-HotshotUpdate's body, after the default
# collaborators and the staging directory are in place. $current is the
# version the update starts from.
function Update-HotshotInstalledCopy {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private body of Invoke-HotshotUpdate, the per-user self-update the user asked for with -Update.')]
    param(
        [Parameter(Mandatory = $true)] [string]$ScriptPath,
        [Parameter(Mandatory = $true)] [string]$ModulePath,
        [AllowEmptyString()] [string]$ScriptVersion = 'dev',
        [string]$ApiUrl,
        [int]$TimeoutSec,
        $GetMsiInstall,
        $GetLatestRelease,
        $DownloadFile,
        $ExpandArchive,
        $RunScript,
        $RunMsi,
        $WriteOut,
        $WriteErr,
        [string]$TempRoot
    )

    $msi = & $GetMsiInstall
    if ($msi.Installed -and $msi.Machine) {
        & $WriteErr ('hotshot: hotshot is installed from an MSI for all users; -Update never asks for ' +
            'administrator rights — update it from Settings > Apps, or reinstall it per user with windows\install.ps1')
        return 1
    }

    try {
        $latest = & $GetLatestRelease $ApiUrl $TimeoutSec
    } catch {
        $e = $_.Exception.GetBaseException()
        & $WriteErr "hotshot: could not read the latest release from $ApiUrl ($($e.GetType().Name))"
        return 1
    }

    $current = $ScriptVersion
    if ($msi.Installed) {
        $current = "$($msi.Version)"
        if (-not (Test-HotshotReleaseVersion -Version $current)) {
            & $WriteErr "hotshot: the installed hotshot package records no readable version ('$current'); not updating"
            return 1
        }
    } elseif ($current -eq 'dev') {
        & $WriteOut "hotshot dev (development copy) — not updating; install a release with windows\install.ps1"
        return 0
    }

    $cmp = Compare-HotshotVersion -Left $current -Right $latest.Version
    if ($cmp -eq '=') {
        & $WriteOut "hotshot $current — already up to date"
        return 0
    }
    if ($cmp -eq '>') {
        & $WriteOut "hotshot $current is newer than the latest release ($($latest.Version)) — not updating"
        return 0
    }

    # Both install ways verify the release's scripts before anything touches
    # the installed copy: they must parse, run, and report the release asked
    # for. For an MSI install the staged copy's -Version consults the
    # still-installed package's record, so that is what it is told to report.
    $expect = $latest.Version
    if ($msi.Installed) { $expect = $current }
    $staged = Get-HotshotStagedRelease -Version $latest.Version -TempRoot $TempRoot -ExpectVersion $expect `
        -TimeoutSec $TimeoutSec -DownloadFile $DownloadFile -ExpandArchive $ExpandArchive -RunScript $RunScript
    if (-not $staged.Ok) {
        & $WriteErr "hotshot: $($staged.Reason)"
        return 1
    }

    # --- MSI install: update with the release's own package -----------------
    if ($msi.Installed) {
        if (-not $latest.MsiUrl -or -not $latest.MsiSha256Url) {
            & $WriteErr "hotshot: the v$($latest.Version) release publishes no hotshot-$($latest.Version)-x64.msi with a SHA-256; not updating"
            return 1
        }
        $msiPath = Join-Path $TempRoot "hotshot-$($latest.Version)-x64.msi"
        try {
            & $DownloadFile $latest.MsiUrl $msiPath $TimeoutSec
            & $DownloadFile $latest.MsiSha256Url "$msiPath.sha256" $TimeoutSec
        } catch {
            $e = $_.Exception.GetBaseException()
            & $WriteErr "hotshot: could not download the v$($latest.Version) package ($($e.GetType().Name))"
            return 1
        }
        # Check the package against the SHA-256 published with the release
        # (the first word of the .sha256 asset, sha256sum's format).
        $published = ''
        try {
            $first = @(Get-Content -LiteralPath "$msiPath.sha256" -ErrorAction Stop | Where-Object { $_ })[0]
            if ($first) { $published = @($first -split '\s+' | Where-Object { $_ })[0] }
            $actual = (Get-FileHash -LiteralPath $msiPath -Algorithm SHA256 -ErrorAction Stop).Hash
        } catch {
            $e = $_.Exception.GetBaseException()
            & $WriteErr "hotshot: could not check the v$($latest.Version) package ($($e.GetType().Name))"
            return 1
        }
        if (-not $published -or $published.ToLower() -ne $actual.ToLower()) {
            & $WriteErr "hotshot: the downloaded hotshot-$($latest.Version)-x64.msi does not match the SHA-256 published with the v$($latest.Version) release"
            return 1
        }

        & $WriteOut "Updating hotshot $current -> $($latest.Version) from the release package ..."
        $code = & $RunMsi $msiPath
        if ($code -ne 0) {
            # A failed Windows Installer major upgrade rolls back, so the
            # previous version should still be installed; check before
            # saying so instead of assuming it.
            $after = & $GetMsiInstall
            if ($after.Installed -and "$($after.Version)" -eq $current) {
                & $WriteErr "hotshot: the v$($latest.Version) package did not install (msiexec exit code $code); hotshot $current is still installed"
            } else {
                & $WriteErr "hotshot: the v$($latest.Version) package did not install (msiexec exit code $code); see runbooks/release-rollback.md"
            }
            return 1
        }
        $now = & $GetMsiInstall
        $run = & $RunScript $ScriptPath
        if (-not $now.Installed -or "$($now.Version)" -ne $latest.Version -or
            $run.ExitCode -ne 0 -or "$($run.Output)" -ne "hotshot $($latest.Version)") {
            & $WriteErr ("hotshot: the v$($latest.Version) install did not verify (it recorded '$($now.Version)' and " +
                "reported '$($run.Output)'); see runbooks/release-rollback.md to put hotshot $current back")
            return 1
        }
        & $WriteOut "Updated: hotshot $current -> $($latest.Version)"
        return 0
    }

    # --- script install: replace the scripts in place ------------------------
    # The old files stay in place until the new ones have been checked, and
    # are put back if the check of the installed copy fails. Only the files
    # that exist are replaced (hotshot.ahk is optional), and the install
    # folder — the one windows\install.ps1 chose — is kept.
    & $WriteOut "Updating hotshot $current -> $($latest.Version) ..."
    $backup = Join-Path $TempRoot 'backup'
    $files = @(
        @{ Source = $staged.Script; Target = $ScriptPath },
        @{ Source = $staged.Module; Target = $ModulePath }
    )
    $ahkTarget = Join-Path (Split-Path -Parent $ScriptPath) 'hotshot.ahk'
    if ($staged.Ahk -and (Test-Path -LiteralPath $ahkTarget)) {
        $files += @{ Source = $staged.Ahk; Target = $ahkTarget }
    }
    try {
        New-Item -ItemType Directory -Force -Path $backup -ErrorAction Stop | Out-Null
        foreach ($f in $files) {
            # Back up the copy that is installed now (the target), so a
            # failed verification can put it back.
            Copy-Item -LiteralPath $f.Target -Destination (Join-Path $backup (Split-Path -Leaf $f.Target)) -Force -ErrorAction Stop
        }
    } catch {
        $e = $_.Exception.GetBaseException()
        & $WriteErr "hotshot: could not back up the installed scripts ($($e.GetType().Name))"
        return 1
    }
    try {
        foreach ($f in $files) {
            # Replace atomically, never by writing over the live file: the
            # new copy is staged as "<name>.new" beside the one it replaces
            # and exchanged with it through [System.IO.File]::Replace (the
            # Win32 ReplaceFile API), which swaps the two in one step — so
            # a kill or power loss mid-copy can no longer leave a partial
            # script at the install path, the installed file is not touched
            # until the swap, and an interrupted swap leaves the previous
            # version or the complete new one (#554). Move-Item -Force is
            # deliberately not used: the FileSystemProvider implements it
            # as delete-then-rename, and a kill in that gap leaves the
            # install path with no file at all.
            Copy-Item -LiteralPath $f.Source -Destination "$($f.Target).new" -Force -ErrorAction Stop
            # The third argument is the backup ReplaceFile writes the
            # replaced copy to; there is none (the module keeps its own
            # backup above). [NullString]::Value passes that null — a bare
            # $null binds to a .NET string parameter as "", which
            # File.Replace rejects ("The value cannot be an empty string").
            [System.IO.File]::Replace("$($f.Target).new", $f.Target, [NullString]::Value)
        }
    } catch {
        foreach ($f in $files) {
            Remove-Item -LiteralPath "$($f.Target).new" -Force -ErrorAction SilentlyContinue
            Copy-Item -LiteralPath (Join-Path $backup (Split-Path -Leaf $f.Target)) -Destination $f.Target -Force -ErrorAction SilentlyContinue
        }
        & $WriteErr "hotshot: could not install the v$($latest.Version) scripts — the previous copy was put back"
        return 1
    }
    $run = & $RunScript $ScriptPath
    if ($run.ExitCode -ne 0 -or "$($run.Output)" -ne "hotshot $($latest.Version)") {
        foreach ($f in $files) {
            Copy-Item -LiteralPath (Join-Path $backup (Split-Path -Leaf $f.Target)) -Destination $f.Target -Force -ErrorAction Stop
        }
        & $WriteErr "hotshot: the installed v$($latest.Version) script did not verify — the previous copy was put back"
        return 1
    }
    & $WriteOut "Updated: $ScriptPath (hotshot $current -> $($latest.Version))"
    return 0
}

Export-ModuleMember -Function Get-TargetCli, Get-HotshotTypedText, ConvertTo-SendKeysEscaped, `
    Get-HotshotVerboseLogging, Get-RedactedPath, Format-HotshotDiagnostic, `
    ConvertTo-HotshotToastXml, Show-HotshotFailureNotification, `
    Get-HotshotLogPath, Add-HotshotDiagnosticLog, Write-HotshotDiagnostic, `
    Wait-HotshotClipboardImage, Get-HotshotShotPath, Resolve-HotshotDirectory, New-HotshotClipboardDataObject, `
    Set-HotshotClipboardDataObject, Invoke-HotshotInjection, `
    Compare-HotshotVersion, Test-HotshotReleaseVersion, Get-HotshotUpdateTimeout, Get-HotshotMsiInstall, `
    Get-HotshotInstalledVersion, Get-HotshotLatestRelease, Get-HotshotUpdateMessage, `
    Set-HotshotVersionStamp, Invoke-HotshotVersionProbe, `
    Get-HotshotStagedRelease, Invoke-HotshotUpdate
