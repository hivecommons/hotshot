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
    # the call (a broken sink must never fail a capture).
    if (-not $PSBoundParameters.ContainsKey('MaxBytes') -and $env:HOTSHOT_LOG_MAX_BYTES -match '^\d+$') {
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

Export-ModuleMember -Function Get-TargetCli, Get-HotshotTypedText, ConvertTo-SendKeysEscaped, `
    Get-HotshotVerboseLogging, Get-RedactedPath, Format-HotshotDiagnostic, `
    ConvertTo-HotshotToastXml, Show-HotshotFailureNotification, `
    Get-HotshotLogPath, Add-HotshotDiagnosticLog, Write-HotshotDiagnostic, `
    Wait-HotshotClipboardImage, Get-HotshotShotPath, Resolve-HotshotDirectory, New-HotshotClipboardDataObject, `
    Set-HotshotClipboardDataObject, Invoke-HotshotInjection
