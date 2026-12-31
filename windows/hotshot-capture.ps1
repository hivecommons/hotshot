# hotshot for Windows — capture a screenshot, load the clipboard, and type the
# path into the focused terminal in the format its AI CLI understands.
#
# Behavior contract (parity with the macOS app):
#   1. Open the Snipping Tool region overlay (ms-screenclip:) and wait for the
#      captured image to land on the clipboard.
#   2. Save it as a PNG and rewrite the clipboard with a single multi-format
#      entry: the image (CF_BITMAP/PNG), the plain-text path (CF_UNICODETEXT),
#      and a file drop list (the Explorer-copy equivalent of macOS' file URL).
#   3. Detect which AI CLI runs in the terminal that was focused before the
#      overlay (walking its child processes), refocus it, and type:
#        claude                     -> "[path] "  (bracketed)
#        copilot / aider / opencode -> path (double-quoted if it has spaces) + " "
#        gemini                     -> @"path" + " "  (always double-quoted)
#        unknown                    -> "[path] "  (historical default)
#
# Usage: powershell -ExecutionPolicy Bypass -File hotshot-capture.ps1 [-NoType] [-Dir <folder>]
#        powershell -ExecutionPolicy Bypass -File hotshot-capture.ps1 -Version | -CheckUpdate | -Update
#
#   -Version      print the installed version ("hotshot dev" for a checkout
#                 copy; windows\install.ps1 records the release it installs,
#                 and an MSI install reports the version Windows recorded
#                 for the package)
#   -CheckUpdate  ask this project's releases whether a newer one is
#                 published (one short HTTPS request, only when run)
#   -Update       update to the newest release when it is newer, the way
#                 hotshot was installed (windows/README.md, "Version and
#                 updates"); the capture hotkey never contacts the network
#                 or waits for an update
[CmdletBinding()]
param(
    [switch]$NoType,
    [string]$Dir = "$(if ($env:HOTSHOT_DIR) { $env:HOTSHOT_DIR } else { Join-Path ([Environment]::GetFolderPath('MyPictures')) 'hotshot' })",
    [switch]$Version,
    [switch]$CheckUpdate,
    [switch]$Update
)

$ErrorActionPreference = 'Stop'

# Installed version (#543), recorded by windows\install.ps1 and the -Update
# command when they install a release: the same git-describe release
# scripts/build.sh stamps into the macOS binary's BuildVersion.swift and
# linux/install.sh records for the Linux script. The committed placeholder
# is 'dev', so a checkout copy — or one installed from a checkout that is
# not exactly at a release tag — reports 'dev', and -Update never moves such
# a copy. An install made from the hotshot-X.Y.Z-x64.msi package reports the
# version Windows recorded for the package instead (Get-HotshotInstalledVersion).
$script:HotshotVersion = 'dev'

Import-Module (Join-Path $PSScriptRoot 'HotshotCapture.psm1') -Force

# --- version and self-update (#543) -------------------------------------------
# These commands run from a terminal on purpose, unlike the hotkey launch
# (whose console is hidden), so they print straight to stdout/stderr where
# the user is looking: they use neither Fail (whose toast and capture-log
# mirror exist for hotkey launches) nor the diagnostic events, and the
# capture path below never calls into them — pressing the hotkey contacts
# no network and waits for no update.
if ($Version) {
    Write-Output ("hotshot " + (Get-HotshotInstalledVersion -ScriptVersion $script:HotshotVersion))
    exit 0
}
if ($CheckUpdate) {
    $releaseApi = 'https://api.github.com/repos/hivecommons/hotshot/releases/latest'
    try {
        $latestRelease = Get-HotshotLatestRelease -ApiUrl $releaseApi
    } catch {
        $reason = $_.Exception.GetBaseException().GetType().Name
        [Console]::Error.WriteLine("hotshot: could not read the latest release from $releaseApi ($reason)")
        exit 1
    }
    $installedVersion = Get-HotshotInstalledVersion -ScriptVersion $script:HotshotVersion
    Write-Output (Get-HotshotUpdateMessage -Current $installedVersion -Latest $latestRelease.Version)
    exit 0
}
if ($Update) {
    exit (Invoke-HotshotUpdate -ScriptPath $PSCommandPath -ModulePath (Join-Path $PSScriptRoot 'HotshotCapture.psm1') `
            -ScriptVersion $script:HotshotVersion)
}

function Fail([string]$msg) {
    $line = "hotshot: $msg"
    Write-Error $line -ErrorAction Continue
    # Both launchers hide this console (-WindowStyle Hidden from the Start
    # Menu shortcut, "Hide" from hotshot.ahk), so the Write-Error text alone
    # is never rendered anywhere. Surface the failure to the user the way the
    # Linux port's die calls notify-send and the macOS app posts a user
    # notification: a toast carrying the already-redacted message (#415). A
    # notification failure only warns; it must not mask the exit below.
    Show-HotshotFailureNotification -Message $msg
    # The hidden window also means stderr is unreachable after the fact, so
    # mirror the fatal line to the local log for triage (#414).
    Add-HotshotDiagnosticLog -Line $line
    exit 1
}

# Any other terminating error would end the script with its text going only to
# the hidden console: no log line, no toast. Route it through Fail. Exception
# messages can embed the screenshot path, so only the type is shown unless
# verbose logging is on (#77).
trap {
    # Without the module there is nothing to report through: rethrow.
    if (-not (Get-Command Get-HotshotVerboseLogging -ErrorAction SilentlyContinue)) { break }
    $unexpected = $_.Exception.GetBaseException()
    $detail = $unexpected.GetType().Name
    if (Get-HotshotVerboseLogging) { $detail = "${detail}: $($unexpected.Message)" }
    Fail "capture failed unexpectedly ($detail)"
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Add-Type -Namespace Hotshot -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
'@

# --- 0. remember the focused terminal BEFORE the capture overlay -------------
$termHwnd = [Hotshot.Native]::GetForegroundWindow()
$termPid = [uint32]0
[void][Hotshot.Native]::GetWindowThreadProcessId($termHwnd, [ref]$termPid)

# --- 1. capture via the Snipping Tool overlay ---------------------------------
$seqBefore = [Hotshot.Native]::GetClipboardSequenceNumber()
Start-Process 'ms-screenclip:'   # Snipping overlay; result lands on the clipboard

$img = Wait-HotshotClipboardImage -SequenceBefore $seqBefore -Deadline (Get-Date).AddSeconds(60)
if (-not $img) { Fail 'capture cancelled or timed out (no image appeared on the clipboard)' }

# --- 2. save PNG + multi-format clipboard -------------------------------------
$Dir = Resolve-HotshotDirectory -Dir $Dir
try {
    # New-Item -Force suppresses some IOExceptions, including a parent that
    # is a file. CreateDirectory accepts existing folders but throws on failure.
    [System.IO.Directory]::CreateDirectory($Dir) | Out-Null
} catch {
    Fail "cannot create screenshot directory $(Get-RedactedPath -Path $Dir) ($($_.Exception.GetBaseException().GetType().Name))"
}
try {
    $shotPath = Get-HotshotShotPath -Dir $Dir
} catch {
    # Non-collision reservation errors (read-only folder, ACL) are rethrown
    # by Get-HotshotShotPath; report them like the Linux port's
    # "cannot reserve" die. The .NET message embeds the full path, so only
    # the exception type is shown and the folder is redacted (#77).
    # GetBaseException() unwraps the MethodInvocationException PowerShell
    # puts around the [System.IO.File]::Open failure.
    Fail "cannot reserve a screenshot file in $(Get-RedactedPath -Path $Dir) ($($_.Exception.GetBaseException().GetType().Name))"
}
try {
    $img.Save($shotPath, [System.Drawing.Imaging.ImageFormat]::Png)
} catch {
    $saveError = $_.Exception.GetBaseException()
    # Drop the empty reservation so a failed save leaves no stray file.
    if ((Test-Path -LiteralPath $shotPath) -and ((Get-Item -LiteralPath $shotPath).Length -eq 0)) {
        Remove-Item -LiteralPath $shotPath -Force -ErrorAction SilentlyContinue
    }
    # Like the reservation error above: the .NET save message can embed the
    # directory and filename (System.Drawing.Common's DirectoryNotFound
    # check names both), so only the exception type is shown and the folder
    # is redacted (#77). The full message is kept for HOTSHOT_VERBOSE_LOGGING=1.
    $detail = $saveError.GetType().Name
    if (Get-HotshotVerboseLogging) { $detail = "${detail}: $($saveError.Message)" }
    Fail "could not save screenshot in $(Get-RedactedPath -Path $Dir) ($detail)"
}

$dataObj = New-HotshotClipboardDataObject -Image $img -ShotPath $shotPath
Set-HotshotClipboardDataObject -DataObject $dataObj

# --- 3. CLI detection ----------------------------------------------------------
$cli = Get-TargetCli $termPid
# Parity with the macOS app's terminal.cli_detected: the detection result (and
# so the path format chosen) leaves a greppable line on stderr instead of no
# evidence at all. The CLI name is not sensitive; no terminal identifier is
# included. Like every other diagnostic line it is also mirrored to the local
# log (#414), because a hotkey launch hides stderr.
$cliLine = Format-HotshotDiagnostic -Severity INFO -Event 'terminal.cli_detected' -Detail "cli=$cli"
[Console]::Error.WriteLine($cliLine)
Add-HotshotDiagnosticLog -Line $cliLine

$text = Get-HotshotTypedText -ShotPath $shotPath -Cli $cli

# --- 4. typed injection ---------------------------------------------------------
Invoke-HotshotInjection -Text $text -TerminalHandle $termHwnd -NoType:$NoType -ShotPath $shotPath

Write-Output $shotPath
