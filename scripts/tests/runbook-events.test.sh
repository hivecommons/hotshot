#!/usr/bin/env bash
# Test suite for scripts/runbook-events.sh.
#
# Hermetic: builds a throwaway runbook directory and source tree per case and
# points the guard at them with positional arguments. The final case runs the
# guard against the real repository so a stale runbook fails this suite.
#
# Usage: bash scripts/tests/runbook-events.test.sh
set -u

GUARD="$(cd "$(dirname "$0")/.." && pwd)/runbook-events.sh"
PASS=0
FAIL=0

check() { # $1 = description, $2 = condition result ($?)
    if [ "$2" -eq 0 ]; then
        PASS=$((PASS + 1))
        echo "ok - $1"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL - $1"
    fi
}

assert_eq() { # $1 = description, $2 = expected, $3 = actual
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1))
        echo "ok - $1"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL - $1"
        echo "    expected: $(printf '%q' "$2")"
        echo "    actual:   $(printf '%q' "$3")"
    fi
}

assert_contains() { # $1 = description, $2 = needle, $3 = haystack
    case "$3" in
        *"$2"*) check "$1" 0 ;;
        *)
            check "$1" 1
            echo "    expected to contain: $(printf '%q' "$2")"
            ;;
    esac
}

assert_not_contains() { # $1 = description, $2 = needle, $3 = haystack
    case "$3" in
        *"$2"*)
            check "$1" 1
            echo "    expected not to contain: $(printf '%q' "$2")"
            ;;
        *) check "$1" 0 ;;
    esac
}

TMP="$(mktemp -d /tmp/hotshot-runbook-events-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

# Runs the guard; BASH_ENV lets scripts/shell-coverage.sh trace its lines.
run_guard() {
    BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" bash "$GUARD" "$@" 2>&1
}

# fixture NAME: fresh runbook dir + source tree under $TMP/NAME.
# Sets RB (runbooks) and SRC (sources) for the caller.
fixture() {
    RB="$TMP/$1/runbooks"
    SRC="$TMP/$1/src"
    mkdir -p "$RB" "$SRC/Sources" "$SRC/linux" "$SRC/windows" "$SRC/Tests" "$SRC/windows/tests"
}

# ==============================================================================
# 1. Every runbook event emitted by some source: exit 0, one ok line each

fixture all-emitted
cat >"$RB/a.md" <<'EOF'
| `app.launched` (info) | started | — |
| `injection.ydotool_failed` (warn, Linux) | ydotool failed | — |
See version `v0.1.0` and the domain `io.hivecommons.hotshot` and `injection.sendkeys_failed` (Windows).
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF
cat >"$SRC/linux/capture.sh" <<'EOF'
log_event WARN injection.ydotool_failed "is ydotoold running?"
EOF
cat >"$SRC/windows/Capture.psm1" <<'EOF'
Format-HotshotDiagnostic -Severity WARN -Event 'injection.sendkeys_failed' -Detail "$_"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "all emitted: exit 0" 0 "$rc"
assert_contains "all emitted: swift literal accepted" "ok      app.launched" "$out"
assert_contains "all emitted: bash log_event argument accepted" "ok      injection.ydotool_failed" "$out"
assert_contains "all emitted: single-quoted PowerShell literal accepted" "ok      injection.sendkeys_failed" "$out"
assert_not_contains "all emitted: version string v0.1.0 is not treated as an event" "v0.1.0" "$out"
assert_not_contains "all emitted: dotted domain is not treated as an event" "io.hivecommons" "$out"
assert_eq "all emitted: exactly three events reported" 3 "$(grep -c '^ok ' <<<"$out")"

# ==============================================================================
# 2. Event named in a runbook but emitted nowhere: exit 1 and MISSING line

fixture orphan
cat >"$RB/a.md" <<'EOF'
`app.launched` and `watcher.renamed_event` are logged.
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "orphan: exit 1" 1 "$rc"
assert_contains "orphan: names the missing event" "MISSING watcher.renamed_event" "$out"
assert_contains "orphan: still reports the emitted one" "ok      app.launched" "$out"

# ==============================================================================
# 3. An event mentioned only in tests does not count as emitted

fixture tests-only
cat >"$RB/a.md" <<'EOF'
`injection.focus_lost` is logged.
EOF
cat >"$SRC/Tests/InjectorTests.swift" <<'EOF'
    XCTAssertEqual(event, "injection.focus_lost")
EOF
cat >"$SRC/windows/tests/capture.tests.ps1" <<'EOF'
    It 'warns injection.focus_lost' { 'injection.focus_lost' }
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "tests-only: exit 1" 1 "$rc"
assert_contains "tests-only: reported MISSING" "MISSING injection.focus_lost" "$out"

# ==============================================================================
# 4. An unquoted identifier in Swift (e.g. a method call) is not an emission

fixture unquoted
cat >"$RB/a.md" <<'EOF'
`watcher.stopped` is logged.
EOF
cat >"$SRC/Sources/Watcher.swift" <<'EOF'
    watcher.stopped()
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "unquoted: exit 1" 1 "$rc"
assert_contains "unquoted: reported MISSING" "MISSING watcher.stopped" "$out"

# ==============================================================================
# 5. Runbook directory with no event names fails loudly rather than vacuously

fixture empty
echo "No events here." >"$RB/a.md"
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "empty runbooks: exit 1" 1 "$rc"
assert_contains "empty runbooks: explains the failure" "no event names found" "$out"

# ==============================================================================
# 6. Multiple runbook files are all scanned; duplicates reported once

fixture multi
echo '`app.launched`' >"$RB/a.md"
printf '`app.launched` `watcher.started`\n' >"$RB/b.md"
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
    case watcherStarted = "watcher.started"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "multi: exit 0" 0 "$rc"
assert_eq "multi: each event listed once" 2 "$(grep -c '^ok ' <<<"$out")"

# ==============================================================================
# 7. The real repository: every event in runbooks/*.md is emitted

out="$(run_guard)"
rc=$?
assert_eq "repo: runbooks name only emitted events (exit 0)" 0 "$rc"
if [ "$rc" -ne 0 ]; then
    grep '^MISSING' <<<"$out" | sed 's/^/    /'
fi
if [ "$(grep -c '^ok ' <<<"$out")" -gt 0 ]; then
    check "repo: at least one event found in runbooks" 0
else
    check "repo: at least one event found in runbooks" 1
fi

# ==============================================================================
# 8. Three-segment event names (e.g. injection.iterm2.script) are recognized

fixture three-segment
cat >"$RB/a.md" <<'EOF'
| `injection.iterm2` | iTerm2 injection attempt | — |
| `injection.iterm2.script` (verbose-only) | AppleScript source | — |
EOF
cat >"$SRC/Sources/Injector.swift" <<'EOF'
    case injectionIterm2 = "injection.iterm2"
    case injectionIterm2Script = "injection.iterm2.script"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "three-segment: exit 0" 0 "$rc"
assert_contains "three-segment: three-segment name accepted" "ok      injection.iterm2" "$out"
assert_contains "three-segment: verbose-only three-segment name accepted" "ok      injection.iterm2.script" "$out"
assert_eq "three-segment: exactly two events reported" 2 "$(grep -c '^ok ' <<<"$out")"

# ==============================================================================
# 9. Three-segment event name missing from runbook fails the check

fixture three-segment-missing
cat >"$RB/a.md" <<'EOF'
| `injection.iterm2` | iTerm2 injection attempt | — |
| `injection.iterm2.script` (verbose-only) | AppleScript source | — |
EOF
cat >"$SRC/Sources/Injector.swift" <<'EOF'
    case injectionIterm2 = "injection.iterm2"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "three-segment-missing: exit 1" 1 "$rc"
assert_contains "three-segment-missing: reported MISSING" "MISSING injection.iterm2.script" "$out"
assert_contains "three-segment-missing: still reports the emitted one" "ok      injection.iterm2" "$out"

# ==============================================================================
# 10. Digits and extra segments are accepted on the bash log_event and
#     PowerShell literal paths too, not only Swift literals

fixture widened-emitters
cat >"$RB/a.md" <<'EOF'
| `clipboard.wl_copy2.retry` (warn, Linux) | wl-copy retried | — |
| `injection.sendkeys.v2_failed` (warn, Windows) | SendKeys v2 failed | — |
EOF
cat >"$SRC/linux/capture.sh" <<'EOF'
log_event WARN clipboard.wl_copy2.retry "retrying wl-copy"
EOF
cat >"$SRC/windows/Capture.psm1" <<'EOF'
Format-HotshotDiagnostic -Severity WARN -Event 'injection.sendkeys.v2_failed' -Detail "$_"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "widened emitters: exit 0" 0 "$rc"
assert_contains "widened emitters: bash log_event three-segment name with digit accepted" "ok      clipboard.wl_copy2.retry" "$out"
assert_contains "widened emitters: PowerShell three-segment name with digit accepted" "ok      injection.sendkeys.v2_failed" "$out"
assert_eq "widened emitters: exactly two events reported" 2 "$(grep -c '^ok ' <<<"$out")"

# ==============================================================================
# 11. Reverse-DNS identifiers under every skipped TLD are ignored on the
#     runbook side even when no source literal happens to spell them out

fixture reverse-dns
cat >"$RB/a.md" <<'EOF'
| `app.launched` (info) | started | — |
Files carrying `com.apple.quarantine` are skipped; see `org.freedesktop.portal.desktop`,
`net.example.tool`, `io.hivecommons.hotshot` and `dev.example.helper`.
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "reverse-dns: exit 0" 0 "$rc"
for tld in com org net io dev; do
    assert_not_contains "reverse-dns: ${tld}.* token is not treated as an event" "MISSING ${tld}." "$out"
done
assert_eq "reverse-dns: exactly one event reported" 1 "$(grep -c '^ok ' <<<"$out")"

# ==============================================================================
# 12. Reverse-DNS identifiers under TLDs beyond the original five are ignored

fixture reverse-dns-extra
cat >"$RB/a.md" <<'EOF'
| `app.launched` (info) | started | — |
Identifiers such as `co.example.identifier` and `uk.example.tool` are not events.
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "reverse-dns-extra: exit 0" 0 "$rc"
assert_not_contains "reverse-dns-extra: co.* token is not treated as an event" "co.example" "$out"
assert_not_contains "reverse-dns-extra: uk.* token is not treated as an event" "uk.example" "$out"

# ==============================================================================
# 13. An excluded TLD that is also an emitted event category fails loudly

fixture tld-collision
cat >"$RB/a.md" <<'EOF'
`dev.started` and `app.launched` are logged.
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case devStarted = "dev.started"
    case appLaunched = "app.launched"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "tld-collision: exit 1" 1 "$rc"
assert_contains "tld-collision: names the colliding prefix" "'dev.started' is emitted" "$out"

# ==============================================================================
# 14. Fatal `die` / `Fail` messages of the capture scripts must be quoted in a
#     runbook; only the text before an interpolation or a spaced em dash is required

fixture fatal-quoted
cat >"$RB/a.md" <<'EOF'
| `app.launched` (info) | started | - |
| `no capture tool found`, `cannot create screenshot directory <dir>` | x | - |
| `capture cancelled or timed out (no image appeared on the clipboard)` | x | - |
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF
cat >"$SRC/linux/hotshot-capture.sh" <<'EOF'
die() {
    echo "hotshot: $*" >&2
}
mkdir -p "$D" || die "cannot create screenshot directory $(redact "$D")"
EOF
# The real script separates install hints with a spaced em dash (UTF-8 bytes).
printf 'have grim || die "no capture tool found \xe2\x80\x94 install grim"\n' >>"$SRC/linux/hotshot-capture.sh"
cat >"$SRC/windows/hotshot-capture.ps1" <<'EOF'
function Fail([string]$msg) { exit 1 }
if (-not $img) { Fail 'capture cancelled or timed out (no image appeared on the clipboard)' }
EOF
cat >"$SRC/linux/install.sh" <<'EOF'
die "an install error that no runbook covers"
EOF
mkdir -p "$SRC/linux/tests"
cat >"$SRC/linux/tests/hotshot-capture.test.sh" <<'EOF'
die "a fixture message"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "fatal quoted: exit 0" 0 "$rc"
assert_contains "fatal quoted: bash die prefix before the dash hint accepted" "ok      fatal: no capture tool found" "$out"
assert_contains "fatal quoted: bash die prefix before an interpolation accepted" "ok      fatal: cannot create screenshot directory" "$out"
assert_contains "fatal quoted: single-quoted PowerShell Fail accepted" "ok      fatal: capture cancelled or timed out (no image appeared on the clipboard)" "$out"
assert_not_contains "fatal quoted: non-capture scripts are not scanned" "install error" "$out"
assert_not_contains "fatal quoted: test fixtures are not scanned" "fixture message" "$out"
assert_eq "fatal quoted: exactly three fatal messages reported" 3 "$(grep -c '^ok      fatal: ' <<<"$out")"

# ==============================================================================
# 15. A fatal message no runbook quotes fails the check

fixture fatal-missing
cat >"$RB/a.md" <<'EOF'
`app.launched` is logged.
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF
cat >"$SRC/linux/hotshot-capture.sh" <<'EOF'
[ -s "$P" ] || die "screenshot file was not created"
EOF
cat >"$SRC/windows/hotshot-capture.ps1" <<'EOF'
    Fail "could not save screenshot in $(Get-RedactedPath -Path $Dir) ($detail)"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "fatal missing: exit 1" 1 "$rc"
assert_contains "fatal missing: names the bash message" "MISSING fatal: screenshot file was not created" "$out"
assert_contains "fatal missing: names the PowerShell message without its interpolation" "MISSING fatal: could not save screenshot in (" "$out"
assert_contains "fatal missing: still reports the emitted event" "ok      app.launched" "$out"

# ==============================================================================
# 16. Reverse direction: an event emitted by a source but named in no runbook
#     fails the check while documented events still report ok

fixture reverse-missing
cat >"$RB/a.md" <<'EOF'
`app.launched` is logged.
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
    case watcherNewFiles = "watcher.new_files"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "reverse missing: exit 1" 1 "$rc"
assert_contains "reverse missing: names the undocumented event" "MISSING watcher.new_files (emitted by a source, named in no runbook)" "$out"
assert_contains "reverse missing: still reports the documented one" "ok      app.launched" "$out"

# ==============================================================================
# 17. The reverse direction covers the bash log_event and PowerShell literal
#     extraction paths too, not only Swift raw values

fixture reverse-missing-scripts
cat >"$RB/a.md" <<'EOF'
`app.launched` is logged.
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF
cat >"$SRC/linux/capture.sh" <<'EOF'
log_event WARN injection.xdotool_failed
EOF
cat >"$SRC/windows/Capture.psm1" <<'EOF'
Format-HotshotDiagnostic -Severity WARN -Event 'injection.sendkeys_failed' -Detail "$_"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "reverse missing scripts: exit 1" 1 "$rc"
assert_contains "reverse missing scripts: names the bash log_event event" "MISSING injection.xdotool_failed (emitted by a source, named in no runbook)" "$out"
assert_contains "reverse missing scripts: names the PowerShell literal event" "MISSING injection.sendkeys_failed (emitted by a source, named in no runbook)" "$out"

# ==============================================================================
# 18. Emitted dotted literals that are not events (the NON_EVENT_LITERALS
#     allowlist) do not fail the reverse check

fixture non-event-literals
cat >"$RB/a.md" <<'EOF'
`app.launched` is logged.
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF
cat >"$SRC/Sources/ClipboardWatcher.swift" <<'EOF'
    pasteboardTypes "public.png"
EOF
cat >"$SRC/windows/Capture.psm1" <<'EOF'
$cli = 'aider.exe'
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "non-event literals: exit 0" 0 "$rc"
assert_not_contains "non-event literals: allowlisted UTI is not reported" "MISSING public.png" "$out"
assert_not_contains "non-event literals: allowlisted CLI name is not reported" "MISSING aider.exe" "$out"

# ==============================================================================
# 19. Reverse-DNS identifiers emitted by sources are skipped in the reverse
#     direction exactly as on the runbook side

fixture reverse-dns-emitted
cat >"$RB/a.md" <<'EOF'
`app.launched` is logged.
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF
cat >"$SRC/Sources/ScreenshotFiles.swift" <<'EOF'
    xattr "com.apple.quarantine"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "reverse-dns emitted: exit 0" 0 "$rc"
assert_not_contains "reverse-dns emitted: identifier is not reported" "MISSING com.apple.quarantine" "$out"

# ==============================================================================
# 20. The AutoHotkey wrapper's MsgBox popup text must be quoted in a runbook;
#     only the first quoted literal (the text before the interpolation) is required

fixture ahk-quoted
cat >"$RB/a.md" <<'EOF'
| `app.launched` (info) | started | - |
| `hotshot-capture.ps1 not found next to hotshot.ahk (<script path>)` (Windows popup) | wrapper could not find the capture script | - |
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF
cat >"$SRC/windows/hotshot.ahk" <<'EOF'
MsgBox "hotshot-capture.ps1 not found next to hotshot.ahk (" script ")", "hotshot", "Iconx"
EOF
cat >"$SRC/windows/tests/hotshot.ahk" <<'EOF'
MsgBox "a fixture popup"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "ahk quoted: exit 0" 0 "$rc"
assert_contains "ahk quoted: MsgBox popup text before the interpolation accepted" "ok      fatal: hotshot-capture.ps1 not found next to hotshot.ahk (" "$out"
assert_not_contains "ahk quoted: test fixtures are not scanned" "fixture popup" "$out"
assert_eq "ahk quoted: exactly one fatal message reported" 1 "$(grep -c '^ok      fatal: ' <<<"$out")"

# ==============================================================================
# 21. An AutoHotkey MsgBox popup no runbook quotes fails the check

fixture ahk-missing
cat >"$RB/a.md" <<'EOF'
`app.launched` is logged.
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF
cat >"$SRC/windows/hotshot.ahk" <<'EOF'
MsgBox "hotshot-capture.ps1 not found next to hotshot.ahk (" script ")"
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "ahk missing: exit 1" 1 "$rc"
assert_contains "ahk missing: names the popup text" "MISSING fatal: hotshot-capture.ps1 not found next to hotshot.ahk (" "$out"
assert_contains "ahk missing: still reports the emitted event" "ok      app.launched" "$out"

# ==============================================================================
# 22. A table row marked `Log line` must quote text a platform source writes

fixture log-line-quoted
cat >"$RB/a.md" <<'EOF'
| `app.launched` (info) | started | - |
| Log line `no terminal tracked` | nowhere to inject | focus a terminal |
Prose can mention `Log line` mid-sentence and quote `text no source writes`.
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF
cat >"$SRC/Sources/InjectionCoordinator.swift" <<'EOF'
    detail: "clipboard image detected but no terminal tracked"))
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "log line quoted: exit 0" 0 "$rc"
assert_contains "log line quoted: literal found in a source accepted" "ok      log line: no terminal tracked" "$out"
assert_not_contains "log line quoted: prose mention outside a table row is not checked" "text no source writes" "$out"
assert_eq "log line quoted: exactly one log line reported" 1 "$(grep -c '^ok      log line: ' <<<"$out")"

# ==============================================================================
# 23. A `Log line` row quoting text no source writes fails the check

fixture log-line-missing
cat >"$RB/a.md" <<'EOF'
| `app.launched` (info) | started | - |
| Log line `cannot determine tty ... defaulting to bracketed format` | stale row | - |
EOF
cat >"$SRC/Sources/Diagnostics.swift" <<'EOF'
    case appLaunched = "app.launched"
EOF
cat >"$SRC/Tests/InjectorTests.swift" <<'EOF'
    XCTAssertEqual(detail, "cannot determine tty ... defaulting to bracketed format")
EOF

out="$(run_guard "$RB" "$SRC")"
rc=$?
assert_eq "log line missing: exit 1" 1 "$rc"
assert_contains "log line missing: names the stale literal" "MISSING log line: cannot determine tty ... defaulting to bracketed format" "$out"
assert_contains "log line missing: still reports the emitted event" "ok      app.launched" "$out"
assert_eq "log line missing: a test-only occurrence does not count, exactly one log line MISSING" 1 "$(grep -c '^MISSING log line: ' <<<"$out")"

# ==============================================================================
# 24. Recovery verification names events each platform actually emits

RUNBOOK="$(cd "$(dirname "$GUARD")/.." && pwd)/runbooks/injection-failure.md"
verify="$(sed -n '/^### Linux and Windows$/,/^## 4\. /p' "$RUNBOOK")"
assert_contains "verify: Linux and Windows confirm CLI detection" '`terminal.cli_detected`' "$verify"
assert_contains "verify: Linux and Windows confirm the typing attempt" '`injection.typed`' "$verify"
assert_not_contains "verify: Linux and Windows are not told to wait for watcher events" 'watcher.new_screenshot' "$verify"
assert_not_contains "verify: Linux and Windows are not told to wait for pasteboard events" 'pasteboard.loaded' "$verify"

# ==============================================================================
# 25. The informational-events intro assigns injection.typed per platform

RUNBOOK="$(cd "$(dirname "$GUARD")/.." && pwd)/runbooks/injection-failure.md"
intro="$(sed -n '/^### Informational events$/,/^| Event /p' "$RUNBOOK")"
assert_not_contains "intro: macOS is not told it emits every event below" 'macOS emits all of the events below' "$intro"
assert_contains "intro: still names the Linux/Windows-only event" '`injection.typed`' "$intro"
assert_contains "intro: names the iTerm2 typing counterpart" '`injection.iterm2`' "$intro"
assert_contains "intro: names the Ctrl-V paste counterpart" '`injection.ctrl_v`' "$intro"
assert_contains "intro: says generic-terminal typing logs no attempt event" 'no attempt event at all' "$intro"

# ==============================================================================
# 26. The platform READMEs claim macOS parity only for terminal.cli_detected

README_DIR="$(cd "$(dirname "$GUARD")/.." && pwd)"
for platform in linux windows; do
    readme="$README_DIR/$platform/README.md"
    logging="$(sed -n '/^## Logging$/,/^## /p' "$readme" | tr '\n' ' ')"
    assert_contains "$platform README: Logging still names both INFO events" '`injection.typed`' "$logging"
    assert_not_contains "$platform README: no macOS-parity claim for the attempt event" "matching the macOS app's informational events" "$logging"
    assert_contains "$platform README: the attempt event is named as Linux/Windows-only" 'no macOS counterpart' "$logging"
done

# ==============================================================================
echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
