#!/usr/bin/env bash
# Check that every diagnostic event named in the runbooks is still emitted,
# and that every event a source emits is named in a runbook.
#
# The runbooks (runbooks/*.md) describe log events as backticked
# `category.event` names. Each one must appear as an event literal somewhere
# in the platform sources, otherwise an operator following the runbook greps
# for a line the binaries never write. And each event the sources emit must
# be named in a runbook, otherwise an operator matching warning lines
# against the runbook's event tables finds no entry for it. Renaming an
# event in Sources/HotshotCore/Diagnostics.swift, linux/hotshot-capture.sh
# or windows/hotshot-capture.ps1, or adding a new one without documenting
# it, is the drift this guard catches.
#
# The Linux and Windows capture scripts also stop on fatal errors with a plain
# `hotshot: <message>` line (`die` / `Fail`) and no event, so each of those
# messages must be quoted in a runbook too: a responder who sees one would
# otherwise find nothing to match it against. The AutoHotkey hotkey wrapper
# (`windows/hotshot.ahk`) has the same exposure through its `MsgBox` popup,
# which logs no event either, so its fixed popup text is required too. Only
# the fixed text before the first interpolation (`$...`) or the first spaced
# em dash is required, so a runbook can name a message without the redacted
# path or its install hint; for AutoHotkey the first quoted literal is that
# text, because interpolation only starts at its closing quote.
#
# A runbook table row whose first cell is marked `Log line `<text>`` quotes
# free-form log text (neither an event name nor a fatal message), so that text
# must appear in the platform sources too, or an operator greps for a line the
# binaries never write — the drift that left a pre-`terminal.tty_unknown` row
# behind in runbooks/injection-failure.md. The marker is opt-in, so rows that
# name events or fatal messages are unaffected.
#
# Prints one `ok`/`MISSING` line per runbook event and per fatal message, one
# `MISSING` line per emitted event no runbook names, one `ok`/`MISSING` line
# per log-line literal a runbook row marks, and exits 1 if any are missing.
#
# Usage: bash scripts/runbook-events.sh [RUNBOOK_DIR SOURCE_DIR...]
#   (defaults: runbooks Sources linux windows, relative to the repo root)
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [ "$#" -ge 2 ]; then
    RUNBOOK_DIR="$1"
    shift
    SOURCE_DIRS=("$@")
else
    RUNBOOK_DIR="$ROOT/runbooks"
    SOURCE_DIRS=("$ROOT/Sources" "$ROOT/linux" "$ROOT/windows")
fi

# First segments that mark a reverse-DNS identifier (`com.apple.quarantine`),
# which fits the event alphabet but is not an event. Add a TLD here when a
# runbook starts naming identifiers under it. Never add an emitted event
# category (`app` is one): the check below fails if the list could hide one.
REVERSE_DNS_TLDS="com org net io dev co uk de"
# Quoted dotted literals the sources emit that are not diagnostic events:
# CLI executable names, an AutoHotkey script name, macOS UTIs and an SF
# Symbol name that happen to fit the event alphabet. The reverse check
# (an event emitted by a source must be named in a runbook) skips them.
# Add a literal here only when it is not an event; a real event belongs in
# runbooks/injection-failure.md, not in this list.
NON_EVENT_LITERALS="aider.exe camera.viewfinder claude.exe copilot.exe gemini.exe hotshot.ahk opencode.exe public.jpeg public.png public.tiff user32.dll"
tld_alternation="${REVERSE_DNS_TLDS// /|}"

# Event names are `<category>.<event>...` in lowercase snake_case; each segment
# starts with a letter and may contain digits and underscores
# (e.g. `iterm2`, `injection.iterm2.script`). Version strings like `v0.1.0` are
# skipped because segments starting with digits are excluded. Reverse-DNS
# identifiers (`io.hivecommons.hotshot`, `com.apple.quarantine`) fit the
# alphabet, so tokens whose first segment is in REVERSE_DNS_TLDS are dropped.
# Other backticked dotted tokens in the runbooks (file names) contain
# characters outside that alphabet and are skipped.
tokens="$(grep -ohE '`[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+`' "$RUNBOOK_DIR"/*.md 2>/dev/null | tr -d '`' | sort -u)"
events="$(grep -vE "^(${tld_alternation})\\." <<<"$tokens")"
excluded="$(grep -E "^(${tld_alternation})\\." <<<"$tokens")"

if [ -z "$events" ]; then
    echo "FAIL: no event names found in $RUNBOOK_DIR/*.md" >&2
    exit 1
fi

# Swift and PowerShell quote the literal ("app.launched" / 'app.launched');
# the bash script passes it bare as log_event's second argument. Test
# directories are excluded so a fixture naming an event does not count as
# the binary emitting it.
quoted_literals() {
    grep -rhoE "[\"'][a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+[\"']" "$@" --include='*.swift' --include='*.ps1' --include='*.psm1' --exclude-dir=Tests --exclude-dir=tests 2>/dev/null | tr -d "\"'"
}
bash_log_events() {
    grep -rhoE 'log_event +[A-Z]+ +[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+'  "$@" --include='*.sh' --exclude-dir=Tests --exclude-dir=tests 2>/dev/null | awk '{print $3}'
}
emitted="$({ quoted_literals "${SOURCE_DIRS[@]}"; bash_log_events "${SOURCE_DIRS[@]}"; } | sort -u)"

# A runbook token dropped as reverse-DNS that a source also emits as a literal
# would be an event silently hidden from the guard, so refuse to run rather
# than skip it. Sources also quote real reverse-DNS strings
# (`com.apple.quarantine`), so only two-segment `category.event` tokens count.
status=0
while IFS= read -r token; do
    grep -qE '^[a-z0-9_]+\.[a-z0-9_]+$' <<<"$token" || continue
    if grep -qxF "$token" <<<"$emitted"; then
        echo "FAIL: '$token' is emitted by a source but excluded as reverse-DNS (its prefix is in REVERSE_DNS_TLDS); remove the prefix from the list" >&2
        status=1
    fi
done <<<"$excluded"
[ "$status" -eq 0 ] || exit 1

while IFS= read -r event; do
    if grep -qxF "$event" <<<"$emitted"; then
        echo "ok      $event"
    else
        echo "MISSING $event (named in runbooks, emitted by no source)"
        status=1
    fi
done <<<"$events"

# Reverse direction: an event a source emits but no runbook names leaves an
# operator triaging a failure with no entry to match, so every emitted event
# must appear in the runbooks too. The same $emitted extraction feeds both
# directions. Reverse-DNS identifiers are skipped exactly as on the runbook
# side (the collision check above still refuses a two-segment token a
# runbook names), and literals that merely fit the event alphabet without
# being events are the NON_EVENT_LITERALS allowlist above.
while IFS= read -r event; do
    [ -n "$event" ] || continue
    case " $NON_EVENT_LITERALS " in
        *" $event "*) continue ;;
    esac
    grep -qE "^(${tld_alternation})\\." <<<"$event" && continue
    grep -qxF "$event" <<<"$events" && continue
    echo "MISSING $event (emitted by a source, named in no runbook)"
    status=1
done <<<"$emitted"

# Fatal messages of the capture scripts: `die "..."` in bash, `Fail '...'` or
# `Fail "..."` in PowerShell, and the AutoHotkey wrapper's `MsgBox "..."`
# popup. Test directories are excluded as above. The em dash is spelled as
# UTF-8 bytes so the match does not depend on the locale.
em_dash=$'\xe2\x80\x94'
fatal_messages() {
    {
        {
            grep -rhoE '(^|[^[:alnum:]_])die "[^"]*"' "$@" --include='*capture*.sh' --exclude-dir=Tests --exclude-dir=tests 2>/dev/null
            grep -rhoE "(^|[^[:alnum:]_])Fail ['\"][^'\"]*['\"]" "$@" --include='*capture*.ps1' --include='*capture*.psm1' --exclude-dir=Tests --exclude-dir=tests 2>/dev/null
        } | sed -E "s/^.*(die|Fail) ['\"]//; s/['\"]\$//; s/\\$.*//; s/ ${em_dash}.*//; s/[[:space:]]+\$//"
        # AutoHotkey v2 interpolates by closing the quote and concatenating
        # (`" (" script ")"`), so the first quoted literal of a MsgBox is the
        # whole fixed text and a trailing ` (` opens the interpolation — the
        # same pre-interpolation-prefix rule as the `$` cut above. Only the
        # command form with a space and a double quote (`MsgBox "..."`) is
        # recognised.
        grep -rhoE '(^|[^[:alnum:]_])MsgBox "[^"]*"' "$@" --include='*.ahk' --exclude-dir=Tests --exclude-dir=tests 2>/dev/null |
            sed -E "s/^.*MsgBox \"//; s/['\"]\$//; s/[[:space:]]+\$//"
    } | grep -v '^$' | sort -u
}
runbook_text="$(cat "$RUNBOOK_DIR"/*.md)"
while IFS= read -r message; do
    [ -n "$message" ] || continue
    if grep -qF -- "$message" <<<"$runbook_text"; then
        echo "ok      fatal: $message"
    else
        echo "MISSING fatal: $message (printed by a capture script or the AutoHotkey wrapper, quoted in no runbook)"
        status=1
    fi
done <<<"$(fatal_messages "${SOURCE_DIRS[@]}")"

# Plain log-line literals: a table row whose first cell is marked
# `Log line `<text>`` quotes free-form text the binaries write, not a dotted
# event name and not a fatal message, so no check above covers it — the
# `terminal.tty_unknown` rename (#137) once left such a row matching a line
# no build emits, and an operator's grep dead-ended. The marker is opt-in:
# only rows that carry it are checked, and the quoted text must appear in a
# platform source (test directories excluded as above), so a rename cannot
# leave a dead row behind again.
log_line_literals() {
    grep -hoE '^[|][[:space:]]*Log line `[^`]+`' "$RUNBOOK_DIR"/*.md 2>/dev/null |
        sed -E 's/^.*Log line `//; s/`$//'
}
while IFS= read -r literal; do
    [ -n "$literal" ] || continue
    if grep -rlF --include='*.swift' --include='*.sh' --include='*.ps1' --include='*.psm1' --include='*.ahk' \
        --exclude-dir=Tests --exclude-dir=tests -- "$literal" "${SOURCE_DIRS[@]}" >/dev/null 2>&1; then
        echo "ok      log line: $literal"
    else
        echo "MISSING log line: $literal (quoted in a runbook, written by no source)"
        status=1
    fi
done <<<"$(log_line_literals)"

exit "$status"
