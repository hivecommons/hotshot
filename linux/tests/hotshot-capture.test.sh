#!/usr/bin/env bash
# Test suite for linux/hotshot-capture.sh.
#
# Hermetic: no display server, no capture tools, and no clipboard are needed.
# The end-to-end tests run the real script against a fake X11 session whose
# external tools (maim, xclip, xdotool) are PATH stubs, and classify_cli is
# exercised against a real /proc process tree spawned by the test.
#
# Usage: bash linux/tests/hotshot-capture.test.sh
set -u

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/hotshot-capture.sh"
PASS=0
FAIL=0

# jq parses the shared contract fixtures below, and the Wayland focus
# stubs run the real script's jq-dependent sway/hyprland focus detection,
# so the suite needs it on the host. Fail up front with the install hint
# instead of one generic failure plus silently skipped fixture cases.
if ! command -v jq >/dev/null 2>&1; then
    echo "FAIL - this suite requires jq (contract fixtures, sway/hyprland focus detection); install jq" >&2
    exit 1
fi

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

TMP="$(mktemp -d /tmp/hotshot-test.XXXXXX)"
# The capture script mirrors diagnostics into a bounded local log (issue #414).
# Point every run in this suite at a temp file — exported for the plain
# `bash "$SCRIPT"` runs, spelled out in the env -i ones — so the suite never
# touches the real state directory.
HOTSHOT_LOG_FILE="$TMP/capture.log"
HOTSHOT_LOG_MAX_BYTES=65536
HOTSHOT_RUN_ID="$(date +%Y%m%d-%H%M%S)-$$" # the sourced helpers expect it (#517)
export HOTSHOT_LOG_FILE HOTSHOT_LOG_MAX_BYTES HOTSHOT_RUN_ID
CHILD_PIDS=()
cleanup() {
    local pid
    for pid in "${CHILD_PIDS[@]:-}"; do
        kill -- "-$pid" 2>/dev/null || kill "$pid" 2>/dev/null
    done
    rm -rf "$TMP"
}
trap cleanup EXIT

# --- extract pure functions from the script ----------------------------------
# The script dies early without a graphical session, so unit tests pull the
# function definitions out verbatim instead of sourcing the whole file.
extract_fn() { # $1 = function name
    sed -n "/^$1() {/,/^}$/p" "$SCRIPT"
}
eval "$(extract_fn file_uri)"
assert_eq "file_uri: unreserved characters and separators"  \
    'file:///tmp/Az09-._~/shot.png' "$(file_uri '/tmp/Az09-._~/shot.png')"
assert_eq "file_uri: reserved characters and UTF-8 bytes"  \
    'file:///tmp/a%20%23%25%3F%3A%27%C3%A9.png' "$(file_uri "/tmp/a #%?:'é.png")"
assert_eq "file_uri: controls cannot add URI list entries"  \
    'file:///tmp/a%0D%0A%09b.png' "$(file_uri $'/tmp/a\r\n\tb.png')"
eval "$(extract_fn shell_escape)"
eval "$(extract_fn has_control_chars)"
eval "$(extract_fn has_shell_metachars)"
eval "$(extract_fn typed_text)"
eval "$(extract_fn default_pictures_dir)"
eval "$(extract_fn normalize_shot_dir)"
eval "$(extract_fn have)"
eval "$(extract_fn ydotool_supports_escape_flag)"
eval "$(extract_fn children_fallback)"
eval "$(extract_fn descendants)"
eval "$(extract_fn classify_cli)"
eval "$(extract_fn log_event)"
eval "$(extract_fn append_log)"
eval "$(extract_fn redact)"
eval "$(extract_fn unique_shot_path)"

# ==============================================================================
# shell_escape
# ==============================================================================
assert_eq "shell_escape: plain path unchanged" \
    "/home/u/Pictures/hotshot-1.png" \
    "$(shell_escape '/home/u/Pictures/hotshot-1.png')"

assert_eq "shell_escape: space" 'a\ b' "$(shell_escape 'a b')"
assert_eq "shell_escape: tab" "a\\$(printf '\t')b" "$(shell_escape "a$(printf '\t')b")"
assert_eq "shell_escape: double quote" 'a\"b' "$(shell_escape 'a"b')"
assert_eq "shell_escape: single quote" "a\\'b" "$(shell_escape "a'b")"
assert_eq "shell_escape: backslash" 'a\\b' "$(shell_escape 'a\b')"
assert_eq "shell_escape: dollar and backtick" 'a\$b\`c' "$(shell_escape 'a$b`c')"
assert_eq "shell_escape: full special set" \
    '\!\"\#\$\&\(\)\*\,\;\<\>\?\[\]\^\{\}\|' \
    "$(shell_escape '!"#$&()*,;<>?[]^{}|')"
assert_eq "shell_escape: empty string" "" "$(shell_escape '')"
# Characters the macOS app does NOT escape must pass through untouched.
assert_eq "shell_escape: safe chars untouched" 'a-b_c.d~e/f:g@h=i+j%k' \
    "$(shell_escape 'a-b_c.d~e/f:g@h=i+j%k')"

# ==============================================================================
# has_control_chars (parity with macOS containsControlCharacters)
# ==============================================================================
! has_control_chars '/home/u/Pictures/hotshot-1.png'
check "has_control_chars: plain path -> no" $?
! has_control_chars '/home/u/spaced dir/hotshot-1.png'
check "has_control_chars: space is not a control char" $?
has_control_chars "$(printf '/tmp/evil\n/hotshot-1.png')"
check "has_control_chars: newline -> yes" $?
has_control_chars "$(printf '/tmp/evil\r/hotshot-1.png')"
check "has_control_chars: carriage return -> yes" $?
has_control_chars "$(printf '/tmp/a\tb/hotshot-1.png')"
check "has_control_chars: tab -> yes" $?
has_control_chars "$(printf '/tmp/a\033b/hotshot-1.png')"
check "has_control_chars: escape (0x1b) -> yes" $?
has_control_chars "$(printf '/tmp/a\177b/hotshot-1.png')"
check "has_control_chars: DEL (0x7f) -> yes" $?
has_control_chars "/tmp/a$(printf '\342\200\250')b/hotshot-1.png"
check "has_control_chars: U+2028 line separator -> yes" $?
has_control_chars "/tmp/a$(printf '\342\200\251')b/hotshot-1.png"
check "has_control_chars: U+2029 paragraph separator -> yes" $?

# ==============================================================================
# has_shell_metachars (parity with macOS containsShellCommandMetacharacters)
# ==============================================================================
! has_shell_metachars '/home/u/Pictures/hotshot-1.png'
check "has_shell_metachars: plain path -> no" $?
! has_shell_metachars '/home/u/spaced dir/(a)/hotshot-1.png'
check "has_shell_metachars: space and parens are not in the set" $?
for mc in '$' '`' ';' '|' '&' '<' '>' '!'; do
    has_shell_metachars "/home/u/a${mc}b/hotshot-1.png"
    check "has_shell_metachars: '$mc' -> yes" $?
done

# ==============================================================================
# typed_text against the shared typing/refusal fixtures
# ==============================================================================
# contract/typed-text-fixtures.json pins the typing and refusal rules the
# macOS app (HotshotCore.typedScreenshotText), this script (typed_text) and
# the Windows module (Get-HotshotTypedText) each implement: the same path
# and CLI kind must type the same text, or refuse (type nothing), on all
# three. A null expectation comes back from jq as the empty string, which is
# exactly what typed_text echoes for a refusal.
TYPED_FIXTURES="$(cd "$(dirname "$SCRIPT")/.." && pwd)/contract/typed-text-fixtures.json"
typed_fixture_count="$(jq '.cases | length' "$TYPED_FIXTURES")"
check "typed-text fixtures: file has cases" "$([ "${typed_fixture_count:-0}" -gt 0 ] && echo 0 || echo 1)"
# A kind added to the contract without a typed-text fixture case would be
# silently untested on every platform, so every kind (and the unknown
# fallback the contract's noMatch names) must appear in a fixture case.
TYPED_TARGETS="$(cd "$(dirname "$SCRIPT")/.." && pwd)/contract/ai-cli-targets.json"
while IFS= read -r typed_kind; do
    ok=1
    jq -e --arg k "$typed_kind" '[.cases[].cli] | any(. == $k)' "$TYPED_FIXTURES" >/dev/null && ok=0
    check "typed-text fixtures: kind '$typed_kind' appears in a fixture case" "$ok"
done < <(jq -r '.kinds | keys[]' "$TYPED_TARGETS"; echo unknown)
for ((i = 0; i < typed_fixture_count; i++)); do
    fx_name="$(jq -r ".cases[$i].name" "$TYPED_FIXTURES")"
    fx_path="$(jq -r ".cases[$i].path" "$TYPED_FIXTURES")"
    fx_cli="$(jq -r ".cases[$i].cli" "$TYPED_FIXTURES")"
    fx_expect="$(jq -r ".cases[$i].expect.linux // empty" "$TYPED_FIXTURES")"
    fx_got="$(typed_text "$fx_path" "$fx_cli")"
    assert_eq "typed-text fixture: $fx_name" "$fx_expect" "$fx_got"
done

# ==============================================================================
# default_pictures_dir (issue #174: xdg-user-dirs does not export the variable)
# ==============================================================================
XDGSTUBS="$TMP/xdgstubs"
mkdir -p "$XDGSTUBS"
cat >"$XDGSTUBS/xdg-user-dir" <<'STUB'
#!/usr/bin/env bash
[ "$1" = "PICTURES" ] && echo "/home/u/Bilder"
STUB
chmod +x "$XDGSTUBS/xdg-user-dir"
assert_eq "default_pictures_dir: uses xdg-user-dir PICTURES" "/home/u/Bilder" \
    "$(unset XDG_PICTURES_DIR; PATH="$XDGSTUBS:$PATH" default_pictures_dir)"
assert_eq "default_pictures_dir: exported XDG_PICTURES_DIR wins" "/mnt/pics" \
    "$(XDG_PICTURES_DIR=/mnt/pics PATH="$XDGSTUBS:$PATH" default_pictures_dir)"
cat >"$XDGSTUBS/home-xdg" <<'STUB'
#!/usr/bin/env bash
echo "$HOME"
STUB
mkdir -p "$TMP/homexdg" && cp "$XDGSTUBS/home-xdg" "$TMP/homexdg/xdg-user-dir" && chmod +x "$TMP/homexdg/xdg-user-dir"
assert_eq "default_pictures_dir: xdg-user-dir answering \$HOME means unset" "/home/x/Pictures" \
    "$(unset XDG_PICTURES_DIR; HOME=/home/x PATH="$TMP/homexdg:$PATH" default_pictures_dir)"
mkdir -p "$TMP/emptyxdg" && printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/emptyxdg/xdg-user-dir" && chmod +x "$TMP/emptyxdg/xdg-user-dir"
assert_eq "default_pictures_dir: empty xdg-user-dir answer falls back" "/home/x/Pictures" \
    "$(unset XDG_PICTURES_DIR; HOME=/home/x PATH="$TMP/emptyxdg:$PATH" default_pictures_dir)"
NOXDG="$TMP/noxdg"
mkdir -p "$NOXDG"
assert_eq "default_pictures_dir: falls back to \$HOME/Pictures" "/home/x/Pictures" \
    "$(unset XDG_PICTURES_DIR; HOME=/home/x PATH="$NOXDG" default_pictures_dir)"

# ==============================================================================
# ydotool_supports_escape_flag (issue #466: ydotool 1.0.4 drops unknown
# backslash escapes from typed strings; --escape=0 disables it, but older
# releases reject the option, so it is passed only on the probe's say-so)
# ==============================================================================
YDOPROBE="$TMP/ydoprobe"
mkdir -p "$YDOPROBE/new" "$YDOPROBE/old" "$YDOPROBE/dead"
cat >"$YDOPROBE/new/ydotool" <<'EOF'
#!/usr/bin/env bash
# ydotool >= 1.0.4: help lists the option.
echo "Usage: type [OPTION]... [STRINGS]..."
echo "  -e, --escape=BOOL          Escape enable (1) or disable (0)"
EOF
cat >"$YDOPROBE/old/ydotool" <<'EOF'
#!/usr/bin/env bash
# ydotool <= 1.0.3: no --escape in the option list.
echo "Usage: type [OPTION]... [STRINGS]..."
echo "  -d, --key-delay=N          Delay N milliseconds between keys"
EOF
cat >"$YDOPROBE/dead/ydotool" <<'EOF'
#!/usr/bin/env bash
# ydotoold not running: connect fails, no help at all.
echo "failed to connect socket: No such file or directory"
exit 2
EOF
chmod +x "$YDOPROBE"/*/ydotool

ok=1; ( PATH="$YDOPROBE/new:$PATH"; ydotool_supports_escape_flag ) && ok=0
check "ydotool_supports_escape_flag: help advertising --escape -> yes" "$ok"
ok=1; ( PATH="$YDOPROBE/old:$PATH"; ydotool_supports_escape_flag ) || ok=0
check "ydotool_supports_escape_flag: help lacking --escape -> no" "$ok"
ok=1; ( PATH="$YDOPROBE/dead:$PATH"; ydotool_supports_escape_flag ) || ok=0
check "ydotool_supports_escape_flag: ydotool that cannot run -> no" "$ok"

# The runbook tells an operator how to spot an installed script that predates
# the #466 fix; the marker it greps for must really be in the shipped script.
marker="$(grep -oE "grep -c -- '[^']+' \"\\\$\(command -v hotshot-capture\)\"" \
    "$(dirname "$SCRIPT")/../runbooks/injection-failure.md" | cut -d"'" -f2)"
ok=1; [ -n "$marker" ] && grep -q -- "$marker" "$SCRIPT" && ok=0
check "runbook: the #466 fix marker is present in hotshot-capture.sh" "$ok"

# ==============================================================================
# log_event / append_log / redact (issue #77: redacted local diagnostics;
# issue #414: the lines are mirrored to a bounded local log so a hotkey
# launch with no terminal can still be diagnosed)
# ==============================================================================
rm -f "$HOTSHOT_LOG_FILE"
assert_eq "log_event: formats stable event + severity, no detail" \
    "hotshot [INFO] watcher.started" \
    "$(log_event INFO watcher.started 2>&1)"
assert_eq "log_event: appends detail when present" \
    "hotshot [WARN] injection.tool_missing: install 'xdotool'" \
    "$(log_event WARN injection.tool_missing "install 'xdotool'" 2>&1)"
assert_eq "log_event: omits colon for empty detail" \
    "hotshot [ERROR] clipboard.copyq_failed" \
    "$(log_event ERROR clipboard.copyq_failed "" 2>&1)"
grep -Eqx "[0-9T:+-]+ run=[0-9]{8}-[0-9]{6}-[0-9]+ hotshot \[WARN\] injection.tool_missing: install 'xdotool'" "$HOTSHOT_LOG_FILE"
check "log_event: mirrors the line to the local log with a timestamp and run id (#517)" $?
# Two runs appending to one log stay attributable: each line names its own run.
HOTSHOT_RUN_ID=run-A append_log "hotshot [INFO] a"
HOTSHOT_RUN_ID=run-B append_log "hotshot [INFO] b"
grep -q " run=run-A hotshot \[INFO\] a$" "$HOTSHOT_LOG_FILE" && grep -q " run=run-B hotshot \[INFO\] b$" "$HOTSHOT_LOG_FILE"
check "append_log: interleaved runs are told apart by run id (#517)" $?

# append_log: best-effort sink; a hotkey launch has no stderr destination.
rm -rf "$TMP/logdir"
HOTSHOT_LOG_FILE="$TMP/logdir/nested/capture.log"
append_log "hotshot [INFO] watcher.started"
ok=1; [ -s "$TMP/logdir/nested/capture.log" ] && ok=0
check "append_log: creates the state directory and the log" $ok
grep -q " hotshot \[INFO\] watcher.started$" "$TMP/logdir/nested/capture.log"
check "append_log: writes the line verbatim after the run stamp" $?
# Past HOTSHOT_LOG_MAX_BYTES only the newest half of the file is kept
# (10 -> tail -c 5 of a 23-byte file leaves the last 5 bytes).
printf '0123456789ABCDEFGH\n' >"$TMP/logdir/nested/capture.log"
HOTSHOT_LOG_MAX_BYTES=10
append_log "IJK"
ok=1; [ "$(wc -c <"$TMP/logdir/nested/capture.log")" -eq 5 ] && ok=0
check "append_log: past the cap the log is trimmed to the newest half" $ok
grep -q "IJK$" "$TMP/logdir/nested/capture.log"
check "append_log: the newest line survives the trim" $?
ok=0; grep -q "0123456789ABCDEF" "$TMP/logdir/nested/capture.log" && ok=1
check "append_log: the oldest bytes are dropped" $ok
# A sink that cannot exist never fails the run and prints nothing.
: >"$TMP/logblocker"
HOTSHOT_LOG_FILE="$TMP/logblocker/sub/capture.log"
out="$(append_log "hotshot [WARN] clipboard.xclip_failed" 2>&1)"
rc=$?
assert_eq "append_log: broken sink exits 0" "0" "$rc"
assert_eq "append_log: broken sink prints nothing" "" "$out"
# Restore the suite-wide sink for the e2e runs below.
HOTSHOT_LOG_FILE="$TMP/capture.log"
HOTSHOT_LOG_MAX_BYTES=65536

assert_eq "redact: hides the value by default" \
    "<redacted>" "$(redact '/home/u/Pictures/hotshot/shot-1.png')"
assert_eq "redact: reveals the value under HOTSHOT_VERBOSE_LOGGING=1" \
    "/home/u/Pictures/hotshot/shot-1.png" \
    "$(HOTSHOT_VERBOSE_LOGGING=1 redact '/home/u/Pictures/hotshot/shot-1.png')"
assert_eq "redact: does not treat other truthy values as opt-in" \
    "<redacted>" "$(HOTSHOT_VERBOSE_LOGGING=true redact '/tmp/hotshot/shot-1.png')"

# ==============================================================================
# unique_shot_path (issue #167: same-instant captures must not overwrite)
# ==============================================================================
UNIQDIR="$TMP/uniq"
mkdir -p "$UNIQDIR"
first="$(unique_shot_path "$UNIQDIR" 20260304-050607-123)"
assert_eq "unique_shot_path: free name keeps the plain timestamp" \
    "$UNIQDIR/hotshot-20260304-050607-123.png" "$first"
[ -e "$first" ] && ok=0 || ok=1
check "unique_shot_path: the returned name is already reserved on disk" $ok
printf 'PNG' >"$first"
second="$(unique_shot_path "$UNIQDIR" 20260304-050607-123)"
assert_eq "unique_shot_path: taken name gets a -1 suffix" \
    "$UNIQDIR/hotshot-20260304-050607-123-1.png" "$second"
printf 'PNG' >"$second"
third="$(unique_shot_path "$UNIQDIR" 20260304-050607-123)"
assert_eq "unique_shot_path: suffix keeps counting" \
    "$UNIQDIR/hotshot-20260304-050607-123-2.png" "$third"
ok=1; [ "$(find "$UNIQDIR" -name 'hotshot-*.png' | wc -l)" -eq 3 ] && ok=0
check "unique_shot_path: earlier captures are left intact" $ok
ok=1; [ "$(cat "$first")$(cat "$second")" = "PNGPNG" ] && ok=0
check "unique_shot_path: reserved names do not clobber existing content" $ok

# An empty reservation (no PNG written yet) already blocks the name, so a
# second invocation that lands between reserve and capture skips it.
RACEDIR="$TMP/race"
mkdir -p "$RACEDIR"
raced_a="$(unique_shot_path "$RACEDIR" 20260304-050607-124)"
raced_b="$(unique_shot_path "$RACEDIR" 20260304-050607-124)"
assert_eq "unique_shot_path: an empty reservation pushes the next pick to -1" \
    "$RACEDIR/hotshot-20260304-050607-124-1.png" "$raced_b"
assert_eq "unique_shot_path: the first reservation is untouched" \
    "$RACEDIR/hotshot-20260304-050607-124.png" "$raced_a"

# A reservation that fails for any reason other than "name taken" (here: the
# directory is not writable) must fail instead of looping on -N forever.
RODIR="$TMP/readonly"
mkdir -p "$RODIR"
if [ "$(id -u)" -eq 0 ]; then
    # root ignores mode bits, so skip rather than hang the suite
    check "unique_shot_path: unwritable directory fails instead of looping (skipped as root)" 0
    check "unique_shot_path: unwritable directory reserves nothing (skipped as root)" 0
else
    chmod 500 "$RODIR"
    ro_out="$(timeout 5 bash -c "$(extract_fn unique_shot_path); unique_shot_path '$RODIR' 20260304-050607-125")"
    rc=$?
    assert_eq "unique_shot_path: unwritable directory fails instead of looping" "1" "$rc"
    assert_eq "unique_shot_path: unwritable directory echoes no path" "" "$ro_out"
    chmod 700 "$RODIR"
    ok=1; [ -z "$(find "$RODIR" -name 'hotshot-*' 2>/dev/null)" ] && ok=0
    check "unique_shot_path: unwritable directory reserves nothing" $ok
fi

# ==============================================================================
# descendants / classify_cli against a real /proc tree
# ==============================================================================
# Build fake CLI binaries whose /proc/<pid>/comm will read "claude",
# "copilot", etc. The kernel names a shebang-run script after the script
# file, so a tiny bash wrapper around sleep carries the right comm on any
# distro. Copying the sleep binary does not: on Ubuntu 26.04 (Rust coreutils)
# the copy does not behave as sleep under another name, the tree dies at
# once, and every comm-based classification silently sees only the root.
# The fixture loop below spawns one binary per fixture leaf, so the set is
# derived from the fixtures themselves: a future leaf missing from a
# hand-written list would fail confusingly on a nonexistent $FAKEBIN/<leaf>
# instead of a red classification assert.
FIXTURES="$(cd "$(dirname "$SCRIPT")/.." && pwd)/contract/ai-cli-fixtures.json"
TARGETS="$(cd "$(dirname "$SCRIPT")/.." && pwd)/contract/ai-cli-targets.json"
mapfile -t fixture_leaves < <(jq -r '[.cases[].leaves[]] | unique | .[]' "$FIXTURES")
FAKEBIN="$TMP/fakebin"
mkdir -p "$FAKEBIN"
for name in claude copilot aider opencode gemini "${fixture_leaves[@]}"; do
    printf '#!/bin/bash\nsleep "$@"\n' >"$FAKEBIN/$name"
    chmod +x "$FAKEBIN/$name"
done

# Wait until the process tree rooted at $2 is visible to /proc instead of
# sleeping a fixed 0.3s: readiness is detected, not guessed, so a tree that
# is ready in a few milliseconds is not paid the full fixed wait. Ready means
# the tree holds at least $3 processes (root included) and every remaining
# argument is visible in it the way classify_cli reads a tree — as a
# process's comm base name or the leaf name of one of its argv tokens. A
# forked-but-not-yet-exec'd grandchild still carries the spawning shell's
# argv, whose token leaves match no final name, so a site that waits on a
# grandchild's name gates on the real exec. A site whose required name is
# already a leaf of an argv the tree shows at spawn (an interpreter-wrapped
# root, or a literal $FAKEBIN/<name> argument) may pass before a background
# child has exec'd; that is consequence-free, because classify_cli applies
# the identical rule to the identical argv, so the intermediate state
# already classifies to the asserted value. The 10ms poll and the ~1s
# ceiling (100 tries, plus per-iteration scan time) keep a tree that never
# forms failing the check below — and the assert that follows — instead of
# hanging the suite; that check's FAIL line goes to stderr so it stays
# visible when wait_for_tree runs inside a command substitution
# (spawn_tree), whose capture would otherwise swallow it and mangle the
# echoed pid.
wait_for_tree() { # $1 = label, $2 = root pid, $3 = min process count, $4.. = required names
    local label="$1" root="$2" min="$3" tree pid comm tok names name ok try
    shift 3
    for ((try = 0; try < 100; try++)); do
        ok=1
        mapfile -t tree < <(descendants "$root" 2>/dev/null)
        [ "${#tree[@]}" -ge "$min" ] || ok=0
        if [ "$ok" = 1 ]; then
            names=""
            for pid in "${tree[@]}"; do
                comm="$(cat "/proc/$pid/comm" 2>/dev/null || true)"
                names+="${comm##*/}"$'\n'
                while IFS= read -r -d '' tok || [ -n "$tok" ]; do
                    names+="${tok##*/}"$'\n'
                done < <(cat "/proc/$pid/cmdline" 2>/dev/null || true)
            done
            for name in "$@"; do
                grep -qxF "$name" <<<"$names" || { ok=0; break; }
            done
        fi
        [ "$ok" = 1 ] && return 0
        sleep 0.01
    done
    check "tree readiness: $label never became visible within ~1s" 1 >&2
    return 1
}

spawn_tree() { # $1 = CLI binary to run as a grandchild; echoes root pid
    setsid bash -c "bash -c '\"$FAKEBIN/$1\" 300' & wait" >/dev/null 2>&1 &
    local pid=$!
    CHILD_PIDS+=("$pid")
    wait_for_tree "$1 grandchild" "$pid" 2 "$1" # let the grandchild exec
    echo "$pid"
}

root="$(spawn_tree claude)"
assert_eq "classify_cli: claude grandchild -> claude" "claude" "$(classify_cli "$root")"

root="$(spawn_tree copilot)"
assert_eq "classify_cli: copilot grandchild -> plain" "plain" "$(classify_cli "$root")"

root="$(spawn_tree aider)"
assert_eq "classify_cli: aider grandchild -> plain" "plain" "$(classify_cli "$root")"

root="$(spawn_tree opencode)"
assert_eq "classify_cli: opencode grandchild -> plain" "plain" "$(classify_cli "$root")"

root="$(spawn_tree gemini)"
assert_eq "classify_cli: gemini grandchild -> gemini" "gemini" "$(classify_cli "$root")"

# Path-qualified argv[0]: only the leaf name of the argv token matches.
setsid bash -c "bash -c 'exec -a /opt/homebrew/bin/gemini sleep 300' & wait" >/dev/null 2>&1 &
node_root=$!
CHILD_PIDS+=("$node_root")
wait_for_tree "path-qualified gemini tree" "$node_root" 2 gemini
assert_eq "classify_cli: path-qualified gemini argv -> gemini" "gemini" "$(classify_cli "$node_root")"

setsid bash -c "bash -c 'exec -a gemini sleep 300' & bash -c 'exec -a opencode sleep 300' & wait" >/dev/null 2>&1 &
gm_root=$!
CHILD_PIDS+=("$gm_root")
wait_for_tree "gemini + opencode sibling tree" "$gm_root" 3 gemini opencode
assert_eq "classify_cli: gemini + opencode siblings -> plain" "plain" "$(classify_cli "$gm_root")"

setsid bash -c "bash -c 'exec -a gemini sleep 300' & bash -c 'exec -a claude sleep 300' & wait" >/dev/null 2>&1 &
gc_root=$!
CHILD_PIDS+=("$gc_root")
wait_for_tree "gemini + claude sibling tree" "$gc_root" 3 gemini claude
assert_eq "classify_cli: gemini + claude siblings -> plain" "plain" "$(classify_cli "$gc_root")"

# Two tabs under one terminal server: claude and copilot siblings -> plain.
setsid bash -c "bash -c 'exec -a copilot sleep 300' & bash -c 'exec -a claude sleep 300' & wait" >/dev/null 2>&1 &
mixed_root=$!
CHILD_PIDS+=("$mixed_root")
wait_for_tree "claude + copilot sibling tree" "$mixed_root" 3 copilot claude
assert_eq "classify_cli: claude + copilot siblings -> plain" "plain" "$(classify_cli "$mixed_root")"

# Shared contract fixtures (contract/ai-cli-fixtures.json): every case is a
# set of sibling processes, one per leaf name, under one root.
fixture_count="$(jq '.cases | length' "$FIXTURES")"
check "contract fixtures: file has cases" "$([ "${fixture_count:-0}" -gt 0 ] && echo 0 || echo 1)"
# A name added to the contract's kinds without a fixture leaf would be
# silently untested on every platform, so every name must appear in a leaf.
while IFS= read -r spec_name; do
    ok=1
    jq -e --arg n "$spec_name" '[.cases[].leaves[]] | any(. == $n)' "$FIXTURES" >/dev/null && ok=0
    check "contract fixtures: kinds name '$spec_name' appears in a fixture leaf" "$ok"
done < <(jq -r '.kinds[].names[]' "$TARGETS")
# The reverse direction of the loop above: the fixtures only carry contract
# names, so a name added to classify_cli's case blocks without a contract
# edit replays green on every platform while the Swift and PowerShell
# classifiers keep answering "unknown" for that executable. Every name the
# case blocks compare must therefore be declared in the contract's kinds.
mapfile -t case_names < <(
    extract_fn classify_cli \
        | sed -n 's/^ *\([a-z0-9][a-z0-9| -]*\)) saw_[a-z]*=1 ;;$/\1/p' \
        | tr '|' '\n' | tr -d ' ' | sort -u
)
ok=1
[ "${#case_names[@]}" -gt 0 ] && ok=0
check "classify_cli: case blocks name at least one AI CLI" "$ok"
for impl_name in "${case_names[@]}"; do
    ok=1
    jq -e --arg n "$impl_name" '[.kinds[].names[]] | any(. == $n)' "$TARGETS" >/dev/null && ok=0
    check "classify_cli: case-block name '$impl_name' is declared in the contract kinds" "$ok"
done
for ((i = 0; i < fixture_count; i++)); do
    fx_name="$(jq -r ".cases[$i].name" "$FIXTURES")"
    fx_expect="$(jq -r ".cases[$i].expect" "$FIXTURES")"
    mapfile -t fx_leaves < <(jq -r ".cases[$i].leaves[]" "$FIXTURES")
    fx_cmd=""
    for leaf in "${fx_leaves[@]}"; do
        fx_cmd+="\"$FAKEBIN/$leaf\" 300 & "
    done
    setsid bash -c "${fx_cmd}wait" >/dev/null 2>&1 &
    fx_root=$!
    CHILD_PIDS+=("$fx_root")
    wait_for_tree "contract fixture $fx_name tree" "$fx_root" "$(( ${#fx_leaves[@]} + 1 ))" "${fx_leaves[@]}"
    assert_eq "contract fixture: $fx_name" "$fx_expect" "$(classify_cli "$fx_root")"
done

setsid sleep 300 >/dev/null 2>&1 &
plain_root=$!
CHILD_PIDS+=("$plain_root")
assert_eq "classify_cli: no AI CLI in tree -> unknown" "unknown" "$(classify_cli "$plain_root")"

# node/python-wrapped CLI: comm is the interpreter, cmdline names the script.
# Emulate via a bash process whose cmdline contains .../wrapbin/claude.
mkdir -p "$TMP/wrapbin"
printf '#!/usr/bin/env bash\nsleep 300\n' >"$TMP/wrapbin/claude"
chmod +x "$TMP/wrapbin/claude"
setsid bash "$TMP/wrapbin/claude" >/dev/null 2>&1 &
wrapped=$!
CHILD_PIDS+=("$wrapped")
wait_for_tree "interpreter-wrapped claude tree" "$wrapped" 1 claude
assert_eq "classify_cli: interpreter-wrapped claude (cmdline match) -> claude" \
    "claude" "$(classify_cli "$wrapped")"

got="$(descendants "$root" | head -n1)"
assert_eq "descendants: first entry is the root pid" "$root" "$got"
descendants "$root" | grep -qx "$root"
check "descendants: includes root" $?
ok=1; [ "$(descendants "$root" | wc -l)" -ge 2 ] && ok=0
check "descendants: walks children (>=2 pids)" $ok

# ==============================================================================
# argument parsing (runs before session detection — no display needed)
# ==============================================================================
rm -f "$HOTSHOT_LOG_FILE"
out="$(BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" bash "$SCRIPT" --bogus 2>&1)"
rc=$?
assert_eq "unknown option: exit code 2" "2" "$rc"
case "$out" in *"unknown option '--bogus'"*) check "unknown option: message names the flag" 0 ;; *) check "unknown option: message names the flag" 1 ;; esac
# Issue #414: a hotkey launch has no readable stderr, so the fatal line must
# also be mirrored to the local log.
grep -q " run=.* hotshot: unknown option '--bogus' (try --help)$" "$HOTSHOT_LOG_FILE"
check "unknown option: fatal line is mirrored to the local log" $?

out="$(BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" bash "$SCRIPT" --help 2>&1)"
rc=$?
assert_eq "--help: exit code 0" "0" "$rc"
case "$out" in *"Usage: hotshot-capture.sh"*) check "--help: prints usage line" 0 ;; *) check "--help: prints usage line" 1 ;; esac

BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" bash "$SCRIPT" --dir 2>/dev/null
rc=$?
ok=1; [ "$rc" -ne 0 ] && ok=0
check "--dir without argument: non-zero exit" $ok

# no session at all -> die with the expected message
out="$(env -u WAYLAND_DISPLAY -u DISPLAY -u XDG_SESSION_TYPE BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" PATH="$PATH" bash "$SCRIPT" 2>&1)"
rc=$?
assert_eq "no graphical session: exit 1" "1" "$rc"
case "$out" in *"no graphical session detected"*) check "no graphical session: message" 0 ;; *) check "no graphical session: message" 1 ;; esac

# ==============================================================================
# end-to-end on a fake X11 session (stubbed maim/xclip/xdotool)
# ==============================================================================
STUBS="$TMP/stubs"
mkdir -p "$STUBS"
TYPELOG="$TMP/typed.log"
CLIPLOG="$TMP/clip.log"
YDOLOG="$TMP/ydoargs.log"

cat >"$STUBS/maim" <<'EOF'
#!/usr/bin/env bash
# last argument is the output path
for out in "$@"; do :; done
printf 'PNG' >"$out"
EOF

cat >"$STUBS/xclip" <<EOF
#!/usr/bin/env bash
echo "\$@" >>"$CLIPLOG"
EOF

cat >"$STUBS/xdotool" <<EOF
#!/usr/bin/env bash
case "\$1" in
    getactivewindow) echo 4242 ;;
    getwindowpid) echo "\${HOTSHOT_TEST_FOCUS_PID:?}" ;;
    windowactivate) : ;;
    type) shift; while [ "\$1" != "--" ]; do shift; done; shift; printf '%s' "\$*" >>"$TYPELOG" ;;
esac
EOF
chmod +x "$STUBS"/*

run_e2e() { # $1 = focus pid; remaining args passed to the script
    local focus="$1"
    shift
    rm -f "$TYPELOG" "$CLIPLOG"
    env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$STUBS:/usr/bin:/bin" \
        HOTSHOT_DIR="$TMP/shots" HOTSHOT_TEST_FOCUS_PID="$focus" \
        bash "$SCRIPT" "$@"
}

# Focused terminal runs claude -> bracketed path typed.
root="$(spawn_tree claude)"
shot="$(run_e2e "$root" --full 2>"$TMP/e2e.err")"
rc=$?
assert_eq "e2e claude: exit 0" "0" "$rc"
ok=1; [ -s "$shot" ] && ok=0
check "e2e claude: screenshot file created and echoed" $ok
assert_eq "e2e claude: typed bracketed path" "[$shot] " "$(cat "$TYPELOG")"
grep -q -- "-t image/png -i $shot" "$CLIPLOG"
check "e2e claude: clipboard loaded via xclip image/png" $?
grep -q "hotshot \[INFO\] terminal.cli_detected: cli=claude" "$TMP/e2e.err"
check "e2e claude: CLI detection result logged as INFO" $?
grep -q "hotshot \[INFO\] injection.typed$" "$TMP/e2e.err"
check "e2e claude: typed-injection attempt logged as INFO" $?

# Focused terminal runs gemini -> @path typed.
root="$(spawn_tree gemini)"
shot="$(run_e2e "$root" --full 2>"$TMP/e2e-gemini.err")"
assert_eq "e2e gemini: typed @path" "@$shot " "$(cat "$TYPELOG")"
grep -q "hotshot \[INFO\] terminal.cli_detected: cli=gemini" "$TMP/e2e-gemini.err"
check "e2e gemini: CLI detection result logged as INFO" $?

# Relative / ~ directories are typed as absolute paths (issue #190).
root="$(spawn_tree claude)"
shot="$(cd "$TMP" && run_e2e "$root" --full --dir rel-shots)"
assert_eq "e2e relative --dir: typed path is absolute" "$TMP/rel-shots" "$(dirname "$shot")"
shot="$(HOME="$TMP/fakehome" run_e2e "$root" --full --dir \~/tilde-shots)"
assert_eq "e2e ~ --dir: typed path is rooted at HOME" "$TMP/fakehome/tilde-shots" "$(dirname "$shot")"
shot="$(HOME="$TMP/barehome" run_e2e "$root" --full --dir \~)"
assert_eq "e2e bare ~ --dir: shot saved directly under HOME" "$TMP/barehome" "$(dirname "$shot")"
assert_eq "e2e bare ~ --dir: typed path is rooted at HOME" "[$shot] " "$(cat "$TYPELOG")"

# Focused terminal runs copilot -> escaped bare path typed.
root="$(spawn_tree copilot)"
mkdir -p "$TMP/spaced dir"
shot="$(run_e2e "$root" --full --dir "$TMP/spaced dir" 2>"$TMP/e2e-copilot.err")"
rc=$?
assert_eq "e2e copilot: exit 0" "0" "$rc"
esc="$(shell_escape "$shot")"
assert_eq "e2e copilot: typed escaped bare path (space escaped)" "$esc " "$(cat "$TYPELOG")"
case "$(cat "$TYPELOG")" in *'\ '*) check "e2e copilot: space in dir actually escaped" 0 ;; *) check "e2e copilot: space in dir actually escaped" 1 ;; esac
grep -q "hotshot \[INFO\] terminal.cli_detected: cli=plain" "$TMP/e2e-copilot.err"
check "e2e copilot: CLI detection result logged as INFO (copilot -> plain form)" $?

# Unknown CLI -> bracketed default.
shot="$(run_e2e "$plain_root" --full 2>"$TMP/e2e-unknown.err")"
assert_eq "e2e unknown CLI: typed bracketed default" "[$shot] " "$(cat "$TYPELOG")"
grep -q "hotshot \[INFO\] terminal.cli_detected: cli=unknown" "$TMP/e2e-unknown.err"
check "e2e unknown CLI: detection fallback logged as INFO" $?

# --no-type suppresses injection but still captures + clipboard.
root="$(spawn_tree claude)"
shot="$(run_e2e "$root" --full --no-type 2>"$TMP/e2e-notype.err")"
rc=$?
assert_eq "e2e --no-type: exit 0" "0" "$rc"
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e --no-type: nothing typed" $ok
ok=1; [ -s "$shot" ] && ok=0
check "e2e --no-type: screenshot still created" $ok
grep -q "hotshot \[INFO\] terminal.cli_detected: cli=claude" "$TMP/e2e-notype.err"
check "e2e --no-type: CLI detection result still logged as INFO" $?
! grep -q "injection.typed" "$TMP/e2e-notype.err"
check "e2e --no-type: no typed-injection INFO event" $?

# Control character in the directory -> capture + clipboard proceed, typing refused.
root="$(spawn_tree claude)"
nl_dir="$TMP/evil
dir"
out="$(run_e2e "$root" --full --dir "$nl_dir" 2>"$TMP/e2e-ctrl.err")"
rc=$?
assert_eq "e2e control-char dir: exit 0" "0" "$rc"
ok=1; [ -s "$out" ] && ok=0
check "e2e control-char dir: screenshot still created" $ok
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e control-char dir: nothing typed" $ok
grep -q "injection.control_chars_refused" "$TMP/e2e-ctrl.err"
check "e2e control-char dir: refusal warning printed" $?
! grep -q "injection.typed" "$TMP/e2e-ctrl.err"
check "e2e control-char dir: no typed-injection INFO event (nothing attempted)" $?

# Shell metacharacter in the directory -> bracketed path refused, capture proceeds.
root="$(spawn_tree claude)"
mc_dir="$TMP/shots;rm"
out="$(run_e2e "$root" --full --dir "$mc_dir" 2>"$TMP/e2e-meta.err")"
rc=$?
assert_eq "e2e metachar dir: exit 0" "0" "$rc"
ok=1; [ -s "$out" ] && ok=0
check "e2e metachar dir: screenshot still created" $ok
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e metachar dir: nothing typed" $ok
grep -q "injection.shell_metachars_refused" "$TMP/e2e-meta.err"
check "e2e metachar dir: refusal warning printed" $?
! grep -q "injection.typed" "$TMP/e2e-meta.err"
check "e2e metachar dir: no typed-injection INFO event (nothing attempted)" $?
grep -q -- "-t image/png -i $out" "$CLIPLOG"
check "e2e metachar dir: clipboard still loaded" $?

# Control-char + shell-metachar in the directory -> control char label takes priority.
root="$(spawn_tree claude)"
both_dir="$TMP/shots;rm
dir"
out="$(run_e2e "$root" --full --dir "$both_dir" 2>"$TMP/e2e-both.err")"
rc=$?
assert_eq "e2e both-char dir: exit 0" "0" "$rc"
ok=1; [ -s "$out" ] && ok=0
check "e2e both-char dir: screenshot still created" $ok
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e both-char dir: nothing typed" $ok
grep -q "injection.control_chars_refused" "$TMP/e2e-both.err"
check "e2e both-char dir: control chars label used" $?
! grep -q "injection.shell_metachars_refused" "$TMP/e2e-both.err"
check "e2e both-char dir: shell metachars label not used" $?

# No HOTSHOT_DIR / --dir -> SHOT_DIR resolves through xdg-user-dir (issue #174).
# run_e2e always pins HOTSHOT_DIR, so these runs set the environment directly;
# the stub sits ahead of the capture stubs so the lookup never depends on
# whether the host has xdg-user-dirs installed.
XDGE2E="$TMP/xdge2e"
mkdir -p "$XDGE2E"
cp "$STUBS/maim" "$STUBS/xclip" "$STUBS/xdotool" "$XDGE2E/"
cat >"$XDGE2E/xdg-user-dir" <<EOF
#!/usr/bin/env bash
[ "\$1" = "PICTURES" ] && echo "$TMP/Bilder"
EOF
chmod +x "$XDGE2E"/*
root="$(spawn_tree claude)"
rm -f "$TYPELOG" "$CLIPLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$XDGE2E:/usr/bin:/bin" \
    HOTSHOT_TEST_FOCUS_PID="$root" bash "$SCRIPT" --full 2>"$TMP/e2e-xdg.err")"
rc=$?
assert_eq "e2e xdg-user-dir: exit 0" "0" "$rc"
case "$shot" in "$TMP/Bilder/hotshot/"*.png) check "e2e xdg-user-dir: shot saved under <xdg-user-dir PICTURES>/hotshot" 0 ;; *) check "e2e xdg-user-dir: shot saved under <xdg-user-dir PICTURES>/hotshot ($shot)" 1 ;; esac
if [ -s "$shot" ]; then check "e2e xdg-user-dir: screenshot file created" 0; else check "e2e xdg-user-dir: screenshot file created" 1; fi
assert_eq "e2e xdg-user-dir: typed bracketed path" "[$shot] " "$(cat "$TYPELOG")"

# Exported XDG_PICTURES_DIR wins over xdg-user-dir.
root="$(spawn_tree claude)"
rm -f "$TYPELOG" "$CLIPLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$XDGE2E:/usr/bin:/bin" \
    XDG_PICTURES_DIR="$TMP/pics" HOTSHOT_TEST_FOCUS_PID="$root" bash "$SCRIPT" --full 2>"$TMP/e2e-xdgenv.err")"
rc=$?
assert_eq "e2e XDG_PICTURES_DIR: exit 0" "0" "$rc"
case "$shot" in "$TMP/pics/hotshot/"*.png) check "e2e XDG_PICTURES_DIR: exported dir wins over xdg-user-dir" 0 ;; *) check "e2e XDG_PICTURES_DIR: exported dir wins over xdg-user-dir ($shot)" 1 ;; esac
if [ -s "$shot" ]; then check "e2e XDG_PICTURES_DIR: screenshot file created" 0; else check "e2e XDG_PICTURES_DIR: screenshot file created" 1; fi

# Capture failure (maim dies) -> script dies, no typing.
cat >"$STUBS/failmaim" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$STUBS/failmaim"
mv "$STUBS/maim" "$STUBS/maim.ok" && mv "$STUBS/failmaim" "$STUBS/maim"
mkdir -p "$TMP/failshots"
run_e2e "$plain_root" --full --dir "$TMP/failshots" >/dev/null 2>&1
rc=$?
assert_eq "e2e capture failure: exit 1" "1" "$rc"
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e capture failure: nothing typed" $ok
# The name was reserved as an empty file before maim ran; the EXIT trap must
# drop that reservation so a failed capture leaves no 0-byte PNG behind.
ok=1; [ -z "$(find "$TMP/failshots" -name 'hotshot-*.png' 2>/dev/null)" ] && ok=0
check "e2e capture failure: empty reservation removed from the shot dir" $ok
mv "$STUBS/maim.ok" "$STUBS/maim"

# Reservation failure (shot dir exists but is not writable) -> die before any
# capture tool runs; the path itself stays redacted in the message.
if [ "$(id -u)" -eq 0 ]; then
    check "e2e unwritable dir: exit 1 (skipped as root)" 0
    check "e2e unwritable dir: die message names the reservation, path redacted (skipped as root)" 0
    check "e2e unwritable dir: nothing typed (skipped as root)" 0
else
    mkdir -p "$TMP/roshots"
    chmod 500 "$TMP/roshots"
    # timeout: a regression that keeps probing -N names would otherwise hang here
    rm -f "$TYPELOG" "$CLIPLOG"
    timeout 10 env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$STUBS:/usr/bin:/bin" \
        HOTSHOT_DIR="$TMP/shots" HOTSHOT_TEST_FOCUS_PID="$plain_root" \
        bash "$SCRIPT" --full --dir "$TMP/roshots" >/dev/null 2>"$TMP/e2e-ro.err"
    rc=$?
    assert_eq "e2e unwritable dir: exit 1" "1" "$rc"
    grep -q "cannot reserve a screenshot file in <redacted>" "$TMP/e2e-ro.err"
    check "e2e unwritable dir: die message names the reservation, path redacted" $?
    ok=1; [ ! -e "$TYPELOG" ] && ok=0
    check "e2e unwritable dir: nothing typed" $ok
    chmod 700 "$TMP/roshots"
fi

# X11 fallback: no maim on PATH -> scrot captures instead. The stub mimics
# scrot >= 1.0: without -o/--overwrite it refuses to clobber an existing file
# and writes <name>_000.png instead (exit 0), so the capture must pass -o to
# land in the pre-reserved path.
SCROTSTUBS="$TMP/scrotstubs"
mkdir -p "$SCROTSTUBS"
SCROTLOG="$TMP/scrot.log"
cp "$STUBS/xclip" "$STUBS/xdotool" "$SCROTSTUBS/"
cat >"$SCROTSTUBS/scrot" <<EOF
#!/usr/bin/env bash
echo "\$@" >>"$SCROTLOG"
overwrite=0
for a in "\$@"; do case "\$a" in -o|--overwrite) overwrite=1 ;; esac; done
for out in "\$@"; do :; done
if [ "\$overwrite" -eq 0 ] && [ -e "\$out" ]; then
    out="\${out%.png}_000.png"
fi
printf 'PNG' >"\$out"
EOF
chmod +x "$SCROTSTUBS"/*
root="$(spawn_tree claude)"
rm -f "$TYPELOG" "$CLIPLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$SCROTSTUBS:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/shots" HOTSHOT_TEST_FOCUS_PID="$root" \
    bash "$SCRIPT" --full)"
rc=$?
assert_eq "e2e scrot fallback: exit 0" "0" "$rc"
ok=1; [ -s "$shot" ] && ok=0
check "e2e scrot fallback: screenshot created via scrot" $ok
assert_eq "e2e scrot fallback: typed bracketed path" "[$shot] " "$(cat "$TYPELOG")"
case "$(cat "$SCROTLOG")" in -o*) ok=0 ;; *) ok=1 ;; esac
check "e2e scrot fallback: scrot is passed -o to overwrite the reservation" $ok
ok=1; [ -z "$(find "$TMP/shots" -name 'hotshot-*_000.png' 2>/dev/null)" ] && ok=0
check "e2e scrot fallback: no stray _000 file left beside the reservation" $ok

# ==============================================================================
# end-to-end on a fake Wayland session (stubbed grim/slurp/wl-copy/wtype,
# focus detection via a stubbed sway IPC + real jq)
# ==============================================================================
WSTUBS="$TMP/wstubs"
mkdir -p "$WSTUBS"
GRIMLOG="$TMP/grim.log"

cat >"$WSTUBS/grim" <<EOF
#!/usr/bin/env bash
echo "\$@" >>"$GRIMLOG"
for out in "\$@"; do :; done
printf 'PNG' >"\$out"
EOF

cat >"$WSTUBS/slurp" <<'EOF'
#!/usr/bin/env bash
echo "10,20 300x200"
EOF

cat >"$WSTUBS/wl-copy" <<EOF
#!/usr/bin/env bash
cat >/dev/null
echo "\$@" >>"$CLIPLOG"
EOF

cat >"$WSTUBS/wtype" <<EOF
#!/usr/bin/env bash
while [ "\$1" != "--" ]; do shift; done
shift
printf '%s' "\$*" >>"$TYPELOG"
EOF

# sway IPC: report the test-chosen pid as the focused window.
cat >"$WSTUBS/swaymsg" <<'EOF'
#!/usr/bin/env bash
printf '{"nodes":[{"focused":true,"pid":%s}]}\n' "${HOTSHOT_TEST_FOCUS_PID:?}"
EOF
chmod +x "$WSTUBS"/*

run_e2e_wayland() { # $1 = focus pid; remaining args passed to the script
    local focus="$1"
    shift
    rm -f "$TYPELOG" "$CLIPLOG" "$GRIMLOG"
    env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
        PATH="$WSTUBS:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
        HOTSHOT_TEST_FOCUS_PID="$focus" \
        bash "$SCRIPT" "$@"
}

# Focused sway window runs claude -> bracketed path typed via wtype.
root="$(spawn_tree claude)"
shot="$(run_e2e_wayland "$root" --full 2>"$TMP/we2e.err")"
rc=$?
assert_eq "e2e wayland claude: exit 0" "0" "$rc"
ok=1; [ -s "$shot" ] && ok=0
check "e2e wayland claude: screenshot file created and echoed" $ok
assert_eq "e2e wayland claude: typed bracketed path" "[$shot] " "$(cat "$TYPELOG")"
grep -q -- "--type image/png" "$CLIPLOG"
check "e2e wayland claude: clipboard loaded via wl-copy image/png" $?
grep -q "hotshot \[INFO\] terminal.cli_detected: cli=claude" "$TMP/we2e.err"
check "e2e wayland claude: CLI detection result logged as INFO" $?
grep -q "hotshot \[INFO\] injection.typed$" "$TMP/we2e.err"
check "e2e wayland claude: typed-injection attempt logged as INFO" $?

# Focused sway window runs copilot -> escaped bare path typed.
root="$(spawn_tree copilot)"
mkdir -p "$TMP/wayland spaced"
shot="$(run_e2e_wayland "$root" --full --dir "$TMP/wayland spaced")"
rc=$?
assert_eq "e2e wayland copilot: exit 0" "0" "$rc"
esc="$(shell_escape "$shot")"
assert_eq "e2e wayland copilot: typed escaped bare path" "$esc " "$(cat "$TYPELOG")"

# Region capture -> slurp geometry is passed to grim -g.
root="$(spawn_tree claude)"
shot="$(run_e2e_wayland "$root" --region)"
rc=$?
assert_eq "e2e wayland region: exit 0" "0" "$rc"
grep -q -- "-g 10,20 300x200" "$GRIMLOG"
check "e2e wayland region: slurp geometry forwarded to grim -g" $?

# Cancelled slurp (user hit Escape) -> die, nothing typed or captured.
cat >"$WSTUBS/slurp.ok" <<'EOF'
#!/usr/bin/env bash
echo "10,20 300x200"
EOF
chmod +x "$WSTUBS/slurp.ok"
cat >"$WSTUBS/slurp" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
run_e2e_wayland "$plain_root" --region >/dev/null 2>&1
rc=$?
assert_eq "e2e wayland cancelled slurp: exit 1" "1" "$rc"
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e wayland cancelled slurp: nothing typed" $ok
ok=1; [ -z "$(find "$TMP/wshots" -name 'hotshot-*.png' -empty 2>/dev/null)" ] && ok=0
check "e2e wayland cancelled slurp: empty reservation removed" $ok
mv "$WSTUBS/slurp.ok" "$WSTUBS/slurp"

# No grim on PATH -> die with install hint.
NOGRIM="$TMP/nogrim"
mkdir -p "$NOGRIM"
out="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 PATH="$NOGRIM:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/wshots" bash "$SCRIPT" --full 2>&1)"
rc=$?
assert_eq "e2e wayland no grim: exit 1" "1" "$rc"
case "$out" in *"install 'grim'"*) check "e2e wayland no grim: message names grim" 0 ;; *) check "e2e wayland no grim: message names grim" 1 ;; esac

# The local log is size-capped (issue #414): past HOTSHOT_LOG_MAX_BYTES only
# the newest half of the file is kept, so a hotkey-launched run cannot grow it
# without bound. The fatal message is longer than the 20-byte cap, so the run
# itself must perform the trim.
CAPTRIM="$TMP/captrim.log"
grim_msg="hotshot: no capture tool found — install 'grim' (and 'slurp' for region select)"
env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$CAPTRIM" HOTSHOT_LOG_MAX_BYTES=20 \
    WAYLAND_DISPLAY=wayland-1 PATH="$NOGRIM:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/wshots" bash "$SCRIPT" --full >/dev/null 2>&1
rc=$?
assert_eq "e2e log cap: exit 1" "1" "$rc"
ok=1; [ "$(wc -c <"$CAPTRIM")" -eq 10 ] && ok=0
check "e2e log cap: log trimmed to half the cap" $ok
assert_eq "e2e log cap: newest bytes kept" \
    "$(printf '%s\n' "$grim_msg" | tail -c 10)" "$(cat "$CAPTRIM")"

# A non-numeric HOTSHOT_LOG_MAX_BYTES must not silently disable the cap
# (#525): unvalidated, the size comparison in append_log fails with a raw
# bash error on every appended line (stderr the hotkey launch mode cannot
# show) and the log grows without bound. The run warns through the mirrored
# log, falls back to the 65536 default, and still trims an oversized log.
BADCAP="$TMP/badcap.log"
head -c 70000 /dev/zero | tr '\0' x >"$BADCAP"
out="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$BADCAP" HOTSHOT_LOG_MAX_BYTES=64KB \
    WAYLAND_DISPLAY=wayland-1 PATH="$NOGRIM:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/wshots" bash "$SCRIPT" --full 2>&1)"
rc=$?
assert_eq "e2e bad log cap: exit 1" "1" "$rc"
grep -q "hotshot \[WARN\] config.invalid_log_max_bytes: HOTSHOT_LOG_MAX_BYTES='64KB' is not a positive integer; using 65536$" "$BADCAP"
check "e2e bad log cap: warning mirrored to the log" $?
case "$out" in *"integer expression expected"*) check "e2e bad log cap: no raw bash comparison error" 1 ;; *) check "e2e bad log cap: no raw bash comparison error" 0 ;; esac
# The fallback restores the default cap: the 70000-byte pre-filled log is
# trimmed to the newest 32768 bytes once a line is appended under it.
size="$(wc -c <"$BADCAP")"
ok=1; [ "$size" -gt 32768 ] && [ "$size" -lt 40000 ] && ok=0
check "e2e bad log cap: log trimmed under the 65536 default" $ok
# A zero cap is not a positive integer either: it would empty the log on
# every append, so it is rejected with the same warning.
ZEROCAP="$TMP/zerocap.log"
env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$ZEROCAP" HOTSHOT_LOG_MAX_BYTES=0 \
    WAYLAND_DISPLAY=wayland-1 PATH="$NOGRIM:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/wshots" bash "$SCRIPT" --full >/dev/null 2>&1
grep -q "hotshot \[WARN\] config.invalid_log_max_bytes: HOTSHOT_LOG_MAX_BYTES='0' is not a positive integer; using 65536$" "$ZEROCAP"
check "e2e zero log cap: rejected with the same warning" $?

# A leading-zero cap must not silently disable the trim either: bash reads a
# leading-zero literal as octal in append_log's $((cap / 2)), so `080` fails
# the expansion with `value too great for base` and the trim branch never
# runs. The value is normalized to its plain decimal (80), like the Windows
# module's [int] cast, so the cap holds without a warning.
OCTCAP="$TMP/octcap.log"
head -c 200 /dev/zero | tr '\0' x >"$OCTCAP"
out="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$OCTCAP" HOTSHOT_LOG_MAX_BYTES=080 \
    WAYLAND_DISPLAY=wayland-1 PATH="$NOGRIM:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/wshots" bash "$SCRIPT" --full 2>&1)"
rc=$?
assert_eq "e2e leading-zero log cap: exit 1" "1" "$rc"
case "$out" in *"value too great for base"*) check "e2e leading-zero log cap: no raw bash octal error" 1 ;; *) check "e2e leading-zero log cap: no raw bash octal error" 0 ;; esac
ok=1; ! grep -q "config.invalid_log_max_bytes" "$OCTCAP" && ok=0
check "e2e leading-zero log cap: accepted without warning" $ok
# Decimal 80: the 200-byte pre-filled log plus the appended fatal line is
# over the cap, so the run trims it to the newest 40 bytes.
size="$(wc -c <"$OCTCAP")"
assert_eq "e2e leading-zero log cap: log trimmed to half the decimal cap" "40" "$size"

# wtype missing -> ydotool fallback types the text. The stub is a ydotool
# older than 1.0.4: no --escape in its option list, and an unknown long
# option is rejected the way v0.1.8 does (exit 2, nothing typed), so the
# capture script may not pass --escape=0 without probing first (issue #466).
mkdir -p "$TMP/ydostubs"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wl-copy" "$WSTUBS/swaymsg" "$TMP/ydostubs/"
cat >"$TMP/ydostubs/ydotool" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$YDOLOG"
if [ "\$1" = type ] && [ "\$2" = --help ]; then
    echo "Usage: type [OPTION]... [STRINGS]..."
    echo "  -d, --key-delay=N          Delay N milliseconds between keys"
    exit 0
fi
for a in "\$@"; do
    if [ "\$a" = "--escape=0" ]; then
        echo "ydotool: type: error: unrecognised option '--escape=0'" >&2
        exit 2
    fi
done
while [ "\$1" != "--" ]; do shift; done
shift
printf '%s' "\$*" >>"$TYPELOG"
EOF
chmod +x "$TMP/ydostubs"/*
root="$(spawn_tree claude)"
rm -f "$TYPELOG" "$CLIPLOG" "$GRIMLOG" "$YDOLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
    PATH="$TMP/ydostubs:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    HOTSHOT_TEST_FOCUS_PID="$root" bash "$SCRIPT" --full)"
rc=$?
assert_eq "e2e wayland ydotool fallback: exit 0" "0" "$rc"
assert_eq "e2e wayland ydotool fallback: typed bracketed path" "[$shot] " "$(cat "$TYPELOG")"
ok=1; ! grep -q -- "--escape=0" "$YDOLOG" && ok=0
check "e2e wayland ydotool fallback: --escape=0 not passed to a ydotool without it" $ok

# wtype missing and ydotool is 1.0.4 (issue #466): command-line strings are
# escape-processed unless --escape=0 is passed, and every escape the tool
# does not know drops BOTH characters -- a shell-escaped path from a spaced
# directory would arrive mangled. The stub advertises --escape in its help
# (so the probe passes it) and mangles exactly like the real tool.
YDO14="$TMP/ydo14"
mkdir -p "$YDO14"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wl-copy" "$WSTUBS/swaymsg" "$YDO14/"
cat >"$YDO14/ydotool" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$YDOLOG"
if [ "\$1" = type ] && [ "\$2" = --help ]; then
    echo "Usage: type [OPTION]... [STRINGS]..."
    echo "  -e, --escape=BOOL          Escape enable (1) or disable (0)"
    exit 0
fi
text=""
sawsep=0
for a in "\$@"; do
    if [ "\$sawsep" = 0 ]; then
        [ "\$a" = "--" ] && sawsep=1
    else
        text="\$text\$a"
    fi
done
case " \$* " in
    *" --escape=0 "*) ;;
    *) text="\${text//\\\\?/}" ;;
esac
printf '%s' "\$text" >>"$TYPELOG"
EOF
chmod +x "$YDO14"/*
root="$(spawn_tree copilot)"
mkdir -p "$TMP/ydo14 spaced"
rm -f "$TYPELOG" "$CLIPLOG" "$GRIMLOG" "$YDOLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
    PATH="$YDO14:/usr/bin:/bin" HOTSHOT_DIR="$TMP/ydo14 spaced" \
    HOTSHOT_TEST_FOCUS_PID="$root" bash "$SCRIPT" --full)"
rc=$?
assert_eq "e2e wayland ydotool 1.0.4: exit 0" "0" "$rc"
esc="$(shell_escape "$shot")"
assert_eq "e2e wayland ydotool 1.0.4: typed escaped path from a spaced dir unchanged" "$esc " "$(cat "$TYPELOG")"
grep -q -- "--escape=0" "$YDOLOG"
check "e2e wayland ydotool 1.0.4: escape processing disabled via --escape=0" $?

# Hyprland focus detection: hyprctl activewindow -j supplies the pid.
HYPRSTUBS="$TMP/hyprstubs"
mkdir -p "$HYPRSTUBS"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wl-copy" "$WSTUBS/wtype" "$HYPRSTUBS/"
cat >"$HYPRSTUBS/hyprctl" <<'EOF'
#!/usr/bin/env bash
printf '{"pid":%s}\n' "${HOTSHOT_TEST_FOCUS_PID:?}"
EOF
chmod +x "$HYPRSTUBS"/*
root="$(spawn_tree copilot)"
rm -f "$TYPELOG" "$CLIPLOG" "$GRIMLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 HYPRLAND_INSTANCE_SIGNATURE=test \
    PATH="$HYPRSTUBS:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    HOTSHOT_TEST_FOCUS_PID="$root" bash "$SCRIPT" --full)"
rc=$?
assert_eq "e2e hyprland copilot: exit 0" "0" "$rc"
assert_eq "e2e hyprland copilot: typed escaped bare path" "$(shell_escape "$shot") " "$(cat "$TYPELOG")"

# Focus stolen during the capture (sway): the post-capture IPC query reports a
# different pid than the pre-capture one -> nothing is typed into the window
# that took focus; the screenshot is still saved and on the clipboard.
STEALSTUBS="$TMP/stealstubs"
mkdir -p "$STEALSTUBS"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wl-copy" "$WSTUBS/wtype" "$STEALSTUBS/"
STEALMARK="$TMP/steal.called"
cat >"$STEALSTUBS/swaymsg" <<EOF
#!/usr/bin/env bash
# First call (before the capture) reports the saved terminal; every later call
# reports that some other window has focus.
if [ -e "$STEALMARK" ]; then
    printf '{"nodes":[{"focused":true,"pid":%s}]}\n' 99999
else
    : >"$STEALMARK"
    printf '{"nodes":[{"focused":true,"pid":%s}]}\n' "\${HOTSHOT_TEST_FOCUS_PID:?}"
fi
EOF
chmod +x "$STEALSTUBS"/*
root="$(spawn_tree claude)"
rm -f "$TYPELOG" "$CLIPLOG" "$GRIMLOG" "$STEALMARK"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
    PATH="$STEALSTUBS:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    HOTSHOT_TEST_FOCUS_PID="$root" bash "$SCRIPT" --full 2>"$TMP/wsteal.err")"
rc=$?
assert_eq "e2e wayland focus stolen: exit 0" "0" "$rc"
ok=1; [ -s "$shot" ] && ok=0
check "e2e wayland focus stolen: screenshot still saved" $ok
grep -q -- "--type image/png" "$CLIPLOG"
check "e2e wayland focus stolen: clipboard still loaded" $?
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e wayland focus stolen: nothing typed" $ok
grep -q "hotshot \[WARN\] injection.focus_lost" "$TMP/wsteal.err"
check "e2e wayland focus stolen: focus_lost warning emitted" $?
grep -q "hotshot \[WARN\] injection.focus_lost" "$HOTSHOT_LOG_FILE"
check "e2e wayland focus stolen: focus_lost warning mirrored to the local log" $?

# Focus stolen during the capture (hyprland): same contract via hyprctl.
HYPRSTEAL="$TMP/hyprsteal"
mkdir -p "$HYPRSTEAL"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wl-copy" "$WSTUBS/wtype" "$HYPRSTEAL/"
cat >"$HYPRSTEAL/hyprctl" <<EOF
#!/usr/bin/env bash
if [ -e "$STEALMARK" ]; then
    printf '{"pid":%s}\n' 99999
else
    : >"$STEALMARK"
    printf '{"pid":%s}\n' "\${HOTSHOT_TEST_FOCUS_PID:?}"
fi
EOF
chmod +x "$HYPRSTEAL"/*
root="$(spawn_tree copilot)"
rm -f "$TYPELOG" "$CLIPLOG" "$GRIMLOG" "$STEALMARK"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 HYPRLAND_INSTANCE_SIGNATURE=test \
    PATH="$HYPRSTEAL:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    HOTSHOT_TEST_FOCUS_PID="$root" bash "$SCRIPT" --full 2>"$TMP/hsteal.err")"
rc=$?
assert_eq "e2e hyprland focus stolen: exit 0" "0" "$rc"
ok=1; [ -s "$shot" ] && ok=0
check "e2e hyprland focus stolen: screenshot still saved" $ok
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e hyprland focus stolen: nothing typed" $ok
grep -q "hotshot \[WARN\] injection.focus_lost" "$TMP/hsteal.err"
check "e2e hyprland focus stolen: focus_lost warning emitted" $?

# IPC answered before the capture but fails afterwards (sway): the focus
# check must fail closed like the X11 arm does when getactivewindow fails --
# an unknown focused window is never typed into.
IPCFAIL="$TMP/ipcfail"
mkdir -p "$IPCFAIL"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wl-copy" "$WSTUBS/wtype" "$IPCFAIL/"
cat >"$IPCFAIL/swaymsg" <<EOF
#!/usr/bin/env bash
if [ -e "$STEALMARK" ]; then
    echo "swaymsg: Unable to connect to sway" >&2
    exit 1
fi
: >"$STEALMARK"
printf '{"nodes":[{"focused":true,"pid":%s}]}\n' "\${HOTSHOT_TEST_FOCUS_PID:?}"
EOF
chmod +x "$IPCFAIL"/*
root="$(spawn_tree claude)"
rm -f "$TYPELOG" "$CLIPLOG" "$GRIMLOG" "$STEALMARK"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
    PATH="$IPCFAIL:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    HOTSHOT_TEST_FOCUS_PID="$root" bash "$SCRIPT" --full 2>"$TMP/ipcfail.err")"
rc=$?
assert_eq "e2e wayland IPC fails after capture: exit 0" "0" "$rc"
ok=1; [ -s "$shot" ] && ok=0
check "e2e wayland IPC fails after capture: screenshot still saved" $ok
grep -q -- "--type image/png" "$CLIPLOG"
check "e2e wayland IPC fails after capture: clipboard still loaded" $?
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e wayland IPC fails after capture: nothing typed" $ok
grep -q "hotshot \[WARN\] injection.focus_lost" "$TMP/ipcfail.err"
check "e2e wayland IPC fails after capture: focus_lost warning emitted" $?

# Hyprland reports no active window after the capture (pid null, e.g. focus
# moved to a layer-shell surface): same fail-closed contract.
HYPRNULL="$TMP/hyprnull"
mkdir -p "$HYPRNULL"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wl-copy" "$WSTUBS/wtype" "$HYPRNULL/"
cat >"$HYPRNULL/hyprctl" <<EOF
#!/usr/bin/env bash
if [ -e "$STEALMARK" ]; then
    printf '{"pid":null}\n'
else
    : >"$STEALMARK"
    printf '{"pid":%s}\n' "\${HOTSHOT_TEST_FOCUS_PID:?}"
fi
EOF
chmod +x "$HYPRNULL"/*
root="$(spawn_tree copilot)"
rm -f "$TYPELOG" "$CLIPLOG" "$GRIMLOG" "$STEALMARK"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 HYPRLAND_INSTANCE_SIGNATURE=test \
    PATH="$HYPRNULL:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    HOTSHOT_TEST_FOCUS_PID="$root" bash "$SCRIPT" --full 2>"$TMP/hyprnull.err")"
rc=$?
assert_eq "e2e hyprland null focus after capture: exit 0" "0" "$rc"
ok=1; [ -s "$shot" ] && ok=0
check "e2e hyprland null focus after capture: screenshot still saved" $ok
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e hyprland null focus after capture: nothing typed" $ok
grep -q "hotshot \[WARN\] injection.focus_lost" "$TMP/hyprnull.err"
check "e2e hyprland null focus after capture: focus_lost warning emitted" $?

# No compositor IPC (neither SWAYSOCK nor HYPRLAND_INSTANCE_SIGNATURE): there
# is no pre-capture pid to compare against, so the text is still typed.
root="$(spawn_tree claude)"
rm -f "$TYPELOG" "$CLIPLOG" "$GRIMLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 \
    PATH="$WSTUBS:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    bash "$SCRIPT" --full)"
rc=$?
assert_eq "e2e wayland no IPC: exit 0" "0" "$rc"
assert_eq "e2e wayland no IPC: typed bracketed default" "[$shot] " "$(cat "$TYPELOG")"

# ==============================================================================
# clipboard: copyq multi-format branch and degradation ladder
# ==============================================================================
COPYQLOG="$TMP/copyq.log"
CQSTUBS="$TMP/cqstubs"
mkdir -p "$CQSTUBS"
cp "$STUBS/maim" "$STUBS/xclip" "$STUBS/xdotool" "$CQSTUBS/"

run_e2e_stubs() { # $1 = stub dir, $2 = focus pid; remaining args passed on
    local stubs="$1" focus="$2"
    shift 2
    rm -f "$TYPELOG" "$CLIPLOG" "$COPYQLOG"
    env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$stubs:/usr/bin:/bin" \
        HOTSHOT_DIR="$TMP/shots" HOTSHOT_TEST_FOCUS_PID="$focus" \
        bash "$SCRIPT" "$@"
}

# copyq running -> one entry with image, path and URI, xclip unused.
cat >"$CQSTUBS/copyq" <<EOF
#!/usr/bin/env bash
[ "\$1" = "size" ] && { echo 1; exit 0; }
cat >"$TMP/copyq-image"
printf '%s\\0' "\$@" >"$COPYQLOG"
EOF
chmod +x "$CQSTUBS/copyq"
for cq_dir in "$TMP/shots" "$TMP/space #%?é"; do
    shot="$(run_e2e_stubs "$CQSTUBS" "$plain_root" --full --no-type --dir "$cq_dir")"
    rc=$?
    assert_eq "e2e copyq: exit 0" "0" "$rc"
    cq_args=()
    while IFS= read -r -d '' arg; do cq_args+=("$arg"); done <"$COPYQLOG"
    assert_eq "e2e copyq: exactly three MIME pairs" "7" "${#cq_args[@]}"
    assert_eq "e2e copyq: image MIME and stdin marker" "copy image/png -" "${cq_args[*]:0:3}"
    assert_eq "e2e copyq: text MIME" "text/plain" "${cq_args[3]}"
    assert_eq "e2e copyq: text path unchanged" "$shot" "${cq_args[4]}"
    assert_eq "e2e copyq: URI MIME" "text/uri-list" "${cq_args[5]}"
    case "$cq_dir" in
        "$TMP/shots") expected_uri="file://$TMP/shots/${shot##*/}" ;;
        *) expected_uri="file://$TMP/space%20%23%25%3F%C3%A9/${shot##*/}" ;;
    esac
    assert_eq "e2e copyq: encoded URI with exact CRLF" "${expected_uri}"$'\r\n' "${cq_args[6]}"
    cmp -s "$shot" "$TMP/copyq-image"
    check "e2e copyq: PNG supplied on stdin" $?
    ok=1; [ ! -e "$CLIPLOG" ] && ok=0
    check "e2e copyq: xclip not called when copyq owns the clipboard" "$ok"
done

# copyq multi-format copy fails -> image-only fallback, still exit 0.
cat >"$CQSTUBS/copyq" <<EOF
#!/usr/bin/env bash
[ "\$1" = "size" ] && { echo 1; exit 0; }
cat >/dev/null
echo "\$@" >>"$COPYQLOG"
case "\$*" in *text/plain*) exit 1 ;; esac
EOF
shot="$(run_e2e_stubs "$CQSTUBS" "$plain_root" --full 2>"$TMP/cq.err")"
rc=$?
assert_eq "e2e copyq multi-format failure: exit 0" "0" "$rc"
grep -qx -- "copy image/png -" "$COPYQLOG"
check "e2e copyq multi-format failure: falls back to image-only entry" $?
ok=1; ! grep -q "WARN" "$TMP/cq.err" && ok=0
check "e2e copyq multi-format failure: fallback success emits no warning" "$ok"

# Both copyq copies fail -> warning on stderr, capture still succeeds.
cat >"$CQSTUBS/copyq" <<EOF
#!/usr/bin/env bash
[ "\$1" = "size" ] && { echo 1; exit 0; }
cat >/dev/null
echo "\$@" >>"$COPYQLOG"
exit 1
EOF
shot="$(run_e2e_stubs "$CQSTUBS" "$plain_root" --full 2>"$TMP/cq.err")"
rc=$?
assert_eq "e2e copyq total failure: exit 0 (clipboard is best-effort)" "0" "$rc"
grep -q "clipboard.copyq_failed" "$TMP/cq.err"
check "e2e copyq total failure: warning names copyq" $?
ok=1; [ -s "$shot" ] && ok=0
check "e2e copyq total failure: screenshot still created" "$ok"

# copyq installed but its server is not running -> fall through to xclip.
cat >"$CQSTUBS/copyq" <<EOF
#!/usr/bin/env bash
[ "\$1" = "size" ] && exit 1
echo "\$@" >>"$COPYQLOG"
EOF
shot="$(run_e2e_stubs "$CQSTUBS" "$plain_root" --full)"
rc=$?
assert_eq "e2e copyq not running: exit 0" "0" "$rc"
grep -q -- "-t image/png -i $shot" "$CLIPLOG"
check "e2e copyq not running: xclip loads the clipboard instead" $?
ok=1; { [ ! -e "$COPYQLOG" ] || ! grep -q "^copy" "$COPYQLOG"; } && ok=0
check "e2e copyq not running: copyq copy never attempted" "$ok"

# ==============================================================================
# missing/failing tool degradation: warn, keep going, echo the path
# ==============================================================================
# X11 without xclip -> install hint on stderr, capture + typing still work.
NOXCLIP="$TMP/noxclip"
mkdir -p "$NOXCLIP"
cp "$STUBS/maim" "$STUBS/xdotool" "$NOXCLIP/"
shot="$(run_e2e_stubs "$NOXCLIP" "$plain_root" --full 2>"$TMP/noxclip.err")"
rc=$?
assert_eq "e2e no xclip: exit 0" "0" "$rc"
grep -q "install 'xclip'" "$TMP/noxclip.err"
check "e2e no xclip: warning names xclip" $?
assert_eq "e2e no xclip: still types the path" "[$shot] " "$(cat "$TYPELOG")"

# X11 without xdotool -> no focus, no typing; warning names the tool but
# redacts the path from normal diagnostics (issue #77).
NOXDO="$TMP/noxdo"
mkdir -p "$NOXDO"
cp "$STUBS/maim" "$STUBS/xclip" "$NOXDO/"
shot="$(run_e2e_stubs "$NOXDO" "$plain_root" --full 2>"$TMP/noxdo.err")"
rc=$?
assert_eq "e2e no xdotool: exit 0" "0" "$rc"
grep -q "install 'xdotool' for typed injection" "$TMP/noxdo.err"
check "e2e no xdotool: warning suggests xdotool" $?
grep -q -- "$shot" "$TMP/noxdo.err"
ok=$?; [ "$ok" -eq 0 ] && ok=1 || ok=0
check "e2e no xdotool: warning redacts the screenshot path by default" "$ok"
grep -q -- "path=<redacted>" "$TMP/noxdo.err"
check "e2e no xdotool: warning carries a stable redacted marker" $?
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e no xdotool: nothing typed" "$ok"

# Same as above, but HOTSHOT_VERBOSE_LOGGING=1 opts back into the raw path.
shot_v="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$NOXDO:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/vshots" HOTSHOT_TEST_FOCUS_PID="$plain_root" \
    HOTSHOT_VERBOSE_LOGGING=1 bash "$SCRIPT" --full 2>"$TMP/noxdo-verbose.err")"
grep -q -- "$shot_v" "$TMP/noxdo-verbose.err"
check "e2e no xdotool: HOTSHOT_VERBOSE_LOGGING=1 reveals the path" $?

# xdotool present but `type` fails -> warning, capture still succeeds.
FAILTYPE="$TMP/failtype"
mkdir -p "$FAILTYPE"
cp "$STUBS/maim" "$STUBS/xclip" "$FAILTYPE/"
cat >"$FAILTYPE/xdotool" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    getactivewindow) echo 4242 ;;
    getwindowpid) echo "${HOTSHOT_TEST_FOCUS_PID:?}" ;;
    windowactivate) : ;;
    type) exit 1 ;;
esac
EOF
chmod +x "$FAILTYPE/xdotool"
shot="$(run_e2e_stubs "$FAILTYPE" "$plain_root" --full 2>"$TMP/failtype.err")"
rc=$?
assert_eq "e2e xdotool type failure: exit 0" "0" "$rc"
grep -q "injection.xdotool_failed" "$TMP/failtype.err"
check "e2e xdotool type failure: warning emitted" $?
ok=1; [ -s "$shot" ] && ok=0
check "e2e xdotool type failure: screenshot still created and echoed" "$ok"

# Refocusing the saved terminal fails (window closed / WM refused) -> nothing
# is typed into whatever has focus; capture + clipboard still succeed.
FAILACTIVATE="$TMP/failactivate"
mkdir -p "$FAILACTIVATE"
cp "$STUBS/maim" "$STUBS/xclip" "$FAILACTIVATE/"
cat >"$FAILACTIVATE/xdotool" <<EOF
#!/usr/bin/env bash
case "\$1" in
    getactivewindow) echo 4242 ;;
    getwindowpid) echo "\${HOTSHOT_TEST_FOCUS_PID:?}" ;;
    windowactivate) exit 1 ;;
    type) shift; while [ "\$1" != "--" ]; do shift; done; shift; printf '%s' "\$*" >>"$TYPELOG" ;;
esac
EOF
chmod +x "$FAILACTIVATE/xdotool"
shot="$(run_e2e_stubs "$FAILACTIVATE" "$plain_root" --full 2>"$TMP/failactivate.err")"
rc=$?
assert_eq "e2e windowactivate failure: exit 0" "0" "$rc"
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e windowactivate failure: nothing typed" $ok
grep -q "hotshot \[WARN\] injection.focus_lost" "$TMP/failactivate.err"
check "e2e windowactivate failure: focus_lost warning emitted" $?
ok=1; [ -s "$shot" ] && ok=0
check "e2e windowactivate failure: screenshot still created and echoed" "$ok"
grep -q -- "-t image/png -i $shot" "$CLIPLOG"
check "e2e windowactivate failure: clipboard still loaded" $?

# windowactivate reports success but another window holds focus afterwards
# -> still nothing typed.
STOLEN="$TMP/stolenfocus"
mkdir -p "$STOLEN"
cp "$STUBS/maim" "$STUBS/xclip" "$STOLEN/"
cat >"$STOLEN/xdotool" <<EOF
#!/usr/bin/env bash
case "\$1" in
    getactivewindow)
        if [ -e "$STOLEN/activated" ]; then echo 9999; else echo 4242; fi ;;
    getwindowpid) echo "\${HOTSHOT_TEST_FOCUS_PID:?}" ;;
    windowactivate) : >"$STOLEN/activated" ;;
    type) shift; while [ "\$1" != "--" ]; do shift; done; shift; printf '%s' "\$*" >>"$TYPELOG" ;;
esac
EOF
chmod +x "$STOLEN/xdotool"
rm -f "$STOLEN/activated"
shot="$(run_e2e_stubs "$STOLEN" "$plain_root" --full 2>"$TMP/stolen.err")"
rc=$?
assert_eq "e2e focus stolen after activate: exit 0" "0" "$rc"
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e focus stolen after activate: nothing typed" $ok
grep -q "injection.focus_lost" "$TMP/stolen.err"
check "e2e focus stolen after activate: focus_lost warning emitted" $?
ok=1; [ -s "$shot" ] && ok=0
check "e2e focus stolen after activate: screenshot still created and echoed" "$ok"

# Two captures in the same instant (frozen clock) -> two distinct files.
FROZEN="$TMP/frozenclock"
mkdir -p "$FROZEN"
cp "$STUBS/maim" "$STUBS/xclip" "$STUBS/xdotool" "$FROZEN/"
printf '#!/usr/bin/env bash\necho 20260304-050607-123\n' >"$FROZEN/date"
chmod +x "$FROZEN/date"
rm -rf "$TMP/frozenshots"
shot1="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$FROZEN:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/frozenshots" HOTSHOT_TEST_FOCUS_PID="$plain_root" bash "$SCRIPT" --full --no-type 2>/dev/null)"
shot2="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$FROZEN:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/frozenshots" HOTSHOT_TEST_FOCUS_PID="$plain_root" bash "$SCRIPT" --full --no-type 2>/dev/null)"
assert_eq "e2e same-instant captures: first keeps the millisecond name" \
    "$TMP/frozenshots/hotshot-20260304-050607-123.png" "$shot1"
assert_eq "e2e same-instant captures: second gets a -1 suffix" \
    "$TMP/frozenshots/hotshot-20260304-050607-123-1.png" "$shot2"
ok=1; [ -s "$shot1" ] && [ -s "$shot2" ] && ok=0
check "e2e same-instant captures: both files exist" "$ok"

# busybox/musl date has no %3N and echoes a truncated "...-" timestamp -> the
# name must still carry three millisecond digits and no trailing dash.
BBDATE="$TMP/busyboxdate"
mkdir -p "$BBDATE"
cp "$STUBS/maim" "$STUBS/xclip" "$STUBS/xdotool" "$BBDATE/"
printf '#!/usr/bin/env bash\ncase "$1" in *%%3N) echo 20260304-050607- ;; *) echo 20260304-050607 ;; esac\n' >"$BBDATE/date"
chmod +x "$BBDATE/date"
rm -rf "$TMP/bbshots"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$BBDATE:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/bbshots" HOTSHOT_TEST_FOCUS_PID="$plain_root" bash "$SCRIPT" --full --no-type 2>/dev/null)"
case "$shot" in
    "$TMP/bbshots/hotshot-20260304-050607-"[0-9][0-9][0-9].png) ok=0 ;;
    *) ok=1 ;;
esac
check "e2e date without %3N: name keeps three millisecond digits ($shot)" "$ok"

# Same busybox date on bash < 5, which has no $EPOCHREALTIME: the fallback
# pads with "000" rather than leaving the milliseconds empty. Unsetting the
# special variable in the startup rc is how bash 5 loses it.
NOEPOCHRC="$TMP/noepoch.rc"
printf '[ -n "${HOTSHOT_COVERAGE_RC:-}" ] && . "$HOTSHOT_COVERAGE_RC"\nunset EPOCHREALTIME\n' >"$NOEPOCHRC"
rm -rf "$TMP/bbshots"
shot="$(env -i BASH_ENV="$NOEPOCHRC" HOTSHOT_COVERAGE_RC="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$BBDATE:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/bbshots" HOTSHOT_TEST_FOCUS_PID="$plain_root" bash "$SCRIPT" --full --no-type 2>/dev/null)"
assert_eq "e2e date without %3N and no EPOCHREALTIME: milliseconds fall back to 000" \
    "$TMP/bbshots/hotshot-20260304-050607-000.png" "$shot"

# Wayland without wl-copy -> install hint for wl-clipboard, typing still works.
NOWLCOPY="$TMP/nowlcopy"
mkdir -p "$NOWLCOPY"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wtype" "$WSTUBS/swaymsg" "$NOWLCOPY/"
rm -f "$TYPELOG" "$CLIPLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
    PATH="$NOWLCOPY:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    HOTSHOT_TEST_FOCUS_PID="$plain_root" \
    bash "$SCRIPT" --full 2>"$TMP/nowlcopy.err")"
rc=$?
assert_eq "e2e wayland no wl-copy: exit 0" "0" "$rc"
grep -q "install 'wl-clipboard'" "$TMP/nowlcopy.err"
check "e2e wayland no wl-copy: warning names wl-clipboard" $?
assert_eq "e2e wayland no wl-copy: still types the path" "[$shot] " "$(cat "$TYPELOG")"

# Wayland without wtype or ydotool -> warning names the tool but redacts
# the path from normal diagnostics (issue #77).
NOTYPER="$TMP/notyper"
mkdir -p "$NOTYPER"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wl-copy" "$WSTUBS/swaymsg" "$NOTYPER/"
rm -f "$TYPELOG" "$CLIPLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
    PATH="$NOTYPER:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    HOTSHOT_TEST_FOCUS_PID="$plain_root" \
    bash "$SCRIPT" --full 2>"$TMP/notyper.err")"
rc=$?
assert_eq "e2e wayland no typing tool: exit 0" "0" "$rc"
grep -q "install 'wtype'" "$TMP/notyper.err"
check "e2e wayland no typing tool: warning suggests wtype" $?
grep -q -- "$shot" "$TMP/notyper.err"
ok=$?; [ "$ok" -eq 0 ] && ok=1 || ok=0
check "e2e wayland no typing tool: warning redacts the screenshot path by default" "$ok"
grep -q -- "path=<redacted>" "$TMP/notyper.err"
check "e2e wayland no typing tool: warning carries a stable redacted marker" $?
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e wayland no typing tool: nothing typed" "$ok"

# Same as above, but HOTSHOT_VERBOSE_LOGGING=1 opts back into the raw path.
shot_v="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
    PATH="$NOTYPER:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wvshots" \
    HOTSHOT_TEST_FOCUS_PID="$plain_root" HOTSHOT_VERBOSE_LOGGING=1 \
    bash "$SCRIPT" --full 2>"$TMP/notyper-verbose.err")"
grep -q -- "$shot_v" "$TMP/notyper-verbose.err"
check "e2e wayland no typing tool: HOTSHOT_VERBOSE_LOGGING=1 reveals the path" $?

# wtype present but fails -> warning, capture still succeeds.
FAILWTYPE="$TMP/failwtype"
mkdir -p "$FAILWTYPE"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wl-copy" "$WSTUBS/swaymsg" "$FAILWTYPE/"
printf '#!/usr/bin/env bash\nexit 1\n' >"$FAILWTYPE/wtype"
chmod +x "$FAILWTYPE/wtype"
rm -f "$TYPELOG" "$CLIPLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
    PATH="$FAILWTYPE:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    HOTSHOT_TEST_FOCUS_PID="$plain_root" \
    bash "$SCRIPT" --full 2>"$TMP/failwtype.err")"
rc=$?
assert_eq "e2e wayland wtype failure: exit 0" "0" "$rc"
grep -q "injection.wtype_failed" "$TMP/failwtype.err"
check "e2e wayland wtype failure: warning emitted" $?
ok=1; [ -s "$shot" ] && ok=0
check "e2e wayland wtype failure: screenshot still created" "$ok"

# Screenshot directory cannot be created -> die before any capture.
: >"$TMP/notadir"
out="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$STUBS:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/notadir/sub" HOTSHOT_TEST_FOCUS_PID="$plain_root" \
    bash "$SCRIPT" --full 2>&1)"
rc=$?
assert_eq "e2e unwritable shot dir: exit 1" "1" "$rc"
case "$out" in *"cannot create screenshot directory"*) check "e2e unwritable shot dir: die message" 0 ;; *) check "e2e unwritable shot dir: die message" 1 ;; esac

# ==============================================================================
# X11 region mode (the default) and the remaining capture-tool branches
# ==============================================================================
MAIMLOG="$TMP/maim.log"
REGIONSTUBS="$TMP/regionstubs"
mkdir -p "$REGIONSTUBS"
cp "$STUBS/xclip" "$STUBS/xdotool" "$REGIONSTUBS/"
cat >"$REGIONSTUBS/maim" <<EOF
#!/usr/bin/env bash
echo "\$@" >>"$MAIMLOG"
for out in "\$@"; do :; done
printf 'PNG' >"\$out"
EOF
chmod +x "$REGIONSTUBS"/*

# No mode flag -> region capture: maim is invoked with -s (select) -u.
root="$(spawn_tree claude)"
rm -f "$MAIMLOG"
shot="$(run_e2e_stubs "$REGIONSTUBS" "$root")"
rc=$?
assert_eq "e2e x11 region default: exit 0" "0" "$rc"
grep -q -- "^-s -u $shot\$" "$MAIMLOG"
check "e2e x11 region default: maim called with -s -u" $?
assert_eq "e2e x11 region default: typed bracketed path" "[$shot] " "$(cat "$TYPELOG")"

# Explicit --region behaves the same; --full after --region wins (last flag).
rm -f "$MAIMLOG"
shot="$(run_e2e_stubs "$REGIONSTUBS" "$root" --region)"
grep -q -- "^-s -u $shot\$" "$MAIMLOG"
check "e2e x11 --region: maim called with -s -u" $?
rm -f "$MAIMLOG"
shot="$(run_e2e_stubs "$REGIONSTUBS" "$root" --region --full)"
grep -q -- "^-u $shot\$" "$MAIMLOG"
check "e2e x11 --region --full: last mode flag wins (no -s)" $?

# Region selection cancelled (maim -s exits non-zero) -> die, nothing typed.
CANCELMAIM="$TMP/cancelmaim"
mkdir -p "$CANCELMAIM"
cp "$STUBS/xclip" "$STUBS/xdotool" "$CANCELMAIM/"
printf '#!/usr/bin/env bash\nexit 1\n' >"$CANCELMAIM/maim"
chmod +x "$CANCELMAIM/maim"
out="$(run_e2e_stubs "$CANCELMAIM" "$plain_root" 2>&1)"
rc=$?
assert_eq "e2e x11 region cancelled: exit 1" "1" "$rc"
case "$out" in *"capture cancelled or maim failed"*) check "e2e x11 region cancelled: die names maim" 0 ;; *) check "e2e x11 region cancelled: die names maim" 1 ;; esac
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e x11 region cancelled: nothing typed" "$ok"

# scrot fallback in region mode -> scrot -o -s (same O_EXCL-mimicking stub).
SCROTLOG="$TMP/scrot.log"
SCROTREGION="$TMP/scrotregion"
mkdir -p "$SCROTREGION"
cp "$STUBS/xclip" "$STUBS/xdotool" "$SCROTSTUBS/scrot" "$SCROTREGION/"
chmod +x "$SCROTREGION"/*
rm -f "$SCROTLOG"
shot="$(run_e2e_stubs "$SCROTREGION" "$plain_root")"
rc=$?
assert_eq "e2e scrot region: exit 0" "0" "$rc"
grep -q -- "^-o -s $shot\$" "$SCROTLOG"
check "e2e scrot region: scrot called with -o -s" $?
assert_eq "e2e scrot region: typed bracketed path" "[$shot] " "$(cat "$TYPELOG")"

# scrot region cancelled -> die names scrot.
printf '#!/usr/bin/env bash\nexit 1\n' >"$SCROTREGION/scrot"
out="$(run_e2e_stubs "$SCROTREGION" "$plain_root" 2>&1)"
rc=$?
assert_eq "e2e scrot region cancelled: exit 1" "1" "$rc"
case "$out" in *"capture cancelled or scrot failed"*) check "e2e scrot region cancelled: die names scrot" 0 ;; *) check "e2e scrot region cancelled: die names scrot" 1 ;; esac

# scrot full-screen failure -> die names scrot (distinct from cancel message).
out="$(run_e2e_stubs "$SCROTREGION" "$plain_root" --full 2>&1)"
rc=$?
assert_eq "e2e scrot full failure: exit 1" "1" "$rc"
case "$out" in *"hotshot: scrot failed"*) check "e2e scrot full failure: die message" 0 ;; *) check "e2e scrot full failure: die message" 1 ;; esac

# maim full-screen failure -> "maim failed" (not the cancel wording).
out="$(run_e2e_stubs "$CANCELMAIM" "$plain_root" --full 2>&1)"
case "$out" in *"hotshot: maim failed"*) check "e2e maim full failure: die message" 0 ;; *) check "e2e maim full failure: die message" 1 ;; esac

# X11 with neither maim nor scrot -> die with install hint, no file created.
NOCAPTURE="$TMP/nocapture"
mkdir -p "$NOCAPTURE"
cp "$STUBS/xclip" "$STUBS/xdotool" "$NOCAPTURE/"
rm -rf "$TMP/nocapshots"
out="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 PATH="$NOCAPTURE:/usr/bin:/bin" \
    HOTSHOT_DIR="$TMP/nocapshots" HOTSHOT_TEST_FOCUS_PID="$plain_root" \
    bash "$SCRIPT" 2>&1)"
rc=$?
assert_eq "e2e x11 no capture tool: exit 1" "1" "$rc"
case "$out" in *"install 'maim'"*"'scrot'"*) check "e2e x11 no capture tool: message names maim and scrot" 0 ;; *) check "e2e x11 no capture tool: message names maim and scrot" 1 ;; esac
ok=1; [ -z "$(ls -A "$TMP/nocapshots" 2>/dev/null)" ] && ok=0
check "e2e x11 no capture tool: no screenshot file left behind" "$ok"

# Capture tool exits 0 but writes an empty file -> die, nothing typed.
EMPTYMAIM="$TMP/emptymaim"
mkdir -p "$EMPTYMAIM"
cp "$STUBS/xclip" "$STUBS/xdotool" "$EMPTYMAIM/"
cat >"$EMPTYMAIM/maim" <<'EOF'
#!/usr/bin/env bash
for out in "$@"; do :; done
: >"$out"
EOF
chmod +x "$EMPTYMAIM/maim"
out="$(run_e2e_stubs "$EMPTYMAIM" "$plain_root" --full 2>&1)"
rc=$?
assert_eq "e2e empty screenshot: exit 1" "1" "$rc"
case "$out" in *"screenshot file was not created"*) check "e2e empty screenshot: die message" 0 ;; *) check "e2e empty screenshot: die message" 1 ;; esac
ok=1; [ ! -e "$TYPELOG" ] && ok=0
check "e2e empty screenshot: nothing typed" "$ok"

# ==============================================================================
# clipboard/typing tool present but failing (X11 xclip, Wayland wl-copy, ydotool)
# ==============================================================================
FAILXCLIP="$TMP/failxclip"
mkdir -p "$FAILXCLIP"
cp "$STUBS/maim" "$STUBS/xdotool" "$FAILXCLIP/"
printf '#!/usr/bin/env bash\nexit 1\n' >"$FAILXCLIP/xclip"
chmod +x "$FAILXCLIP/xclip"
shot="$(run_e2e_stubs "$FAILXCLIP" "$plain_root" --full 2>"$TMP/failxclip.err")"
rc=$?
assert_eq "e2e xclip failure: exit 0 (clipboard is best-effort)" "0" "$rc"
grep -q "clipboard.xclip_failed" "$TMP/failxclip.err"
check "e2e xclip failure: warning emitted" $?
assert_eq "e2e xclip failure: still types the path" "[$shot] " "$(cat "$TYPELOG")"

FAILWLCOPY="$TMP/failwlcopy"
mkdir -p "$FAILWLCOPY"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wtype" "$WSTUBS/swaymsg" "$FAILWLCOPY/"
printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 1\n' >"$FAILWLCOPY/wl-copy"
chmod +x "$FAILWLCOPY/wl-copy"
rm -f "$TYPELOG" "$CLIPLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
    PATH="$FAILWLCOPY:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    HOTSHOT_TEST_FOCUS_PID="$plain_root" \
    bash "$SCRIPT" --full 2>"$TMP/failwlcopy.err")"
rc=$?
assert_eq "e2e wl-copy failure: exit 0 (clipboard is best-effort)" "0" "$rc"
grep -q "clipboard.wl_copy_failed" "$TMP/failwlcopy.err"
check "e2e wl-copy failure: warning emitted" $?
assert_eq "e2e wl-copy failure: still types the path" "[$shot] " "$(cat "$TYPELOG")"

# ydotool present (no wtype) but fails -> warning hints at ydotoold.
FAILYDO="$TMP/failydo"
mkdir -p "$FAILYDO"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wl-copy" "$WSTUBS/swaymsg" "$FAILYDO/"
printf '#!/usr/bin/env bash\nexit 1\n' >"$FAILYDO/ydotool"
chmod +x "$FAILYDO/ydotool"
rm -f "$TYPELOG" "$CLIPLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
    PATH="$FAILYDO:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    HOTSHOT_TEST_FOCUS_PID="$plain_root" \
    bash "$SCRIPT" --full 2>"$TMP/failydo.err")"
rc=$?
assert_eq "e2e ydotool failure: exit 0" "0" "$rc"
grep -q "injection.ydotool_failed: is ydotoold running?" "$TMP/failydo.err"
check "e2e ydotool failure: warning asks whether ydotoold is running" $?
ok=1; [ -s "$shot" ] && ok=0
check "e2e ydotool failure: screenshot still created" "$ok"

# ==============================================================================
# focus detection edge cases
# ==============================================================================
# sway reports no focused pid (jq yields "null") -> treated as unknown CLI.
NULLFOCUS="$TMP/nullfocus"
mkdir -p "$NULLFOCUS"
cp "$WSTUBS/grim" "$WSTUBS/slurp" "$WSTUBS/wl-copy" "$WSTUBS/wtype" "$NULLFOCUS/"
printf '#!/usr/bin/env bash\necho "{\"nodes\":[]}"\n' >"$NULLFOCUS/swaymsg"
chmod +x "$NULLFOCUS/swaymsg"
rm -f "$TYPELOG" "$CLIPLOG"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$TMP/sway.sock" \
    PATH="$NULLFOCUS:/usr/bin:/bin" HOTSHOT_DIR="$TMP/wshots" \
    bash "$SCRIPT" --full 2>"$TMP/nullfocus.err")"
rc=$?
assert_eq "e2e sway null focus: exit 0" "0" "$rc"
assert_eq "e2e sway null focus: falls back to bracketed default" "[$shot] " "$(cat "$TYPELOG")"
ok=1; ! grep -q "/proc/null" "$TMP/nullfocus.err" && ok=0
check "e2e sway null focus: never probes /proc/null" "$ok"

# X11: xdotool cannot report the active window -> no windowactivate, typing
# still happens with the bracketed default.
NOWIN="$TMP/nowin"
mkdir -p "$NOWIN"
XDOLOG="$TMP/xdo.log"
cp "$STUBS/maim" "$STUBS/xclip" "$NOWIN/"
cat >"$NOWIN/xdotool" <<EOF
#!/usr/bin/env bash
echo "\$1" >>"$XDOLOG"
case "\$1" in
    getactivewindow) exit 1 ;;
    getwindowpid) echo "should not be asked" >&2; exit 1 ;;
    type) shift; while [ "\$1" != "--" ]; do shift; done; shift; printf '%s' "\$*" >>"$TYPELOG" ;;
esac
EOF
chmod +x "$NOWIN/xdotool"
rm -f "$XDOLOG"
shot="$(run_e2e_stubs "$NOWIN" "$plain_root" --full 2>"$TMP/nowin.err")"
rc=$?
assert_eq "e2e x11 no active window: exit 0" "0" "$rc"
assert_eq "e2e x11 no active window: typed bracketed default" "[$shot] " "$(cat "$TYPELOG")"
ok=1; ! grep -qx "getwindowpid" "$XDOLOG" && ok=0
check "e2e x11 no active window: getwindowpid skipped" "$ok"
ok=1; ! grep -qx "windowactivate" "$XDOLOG" && ok=0
check "e2e x11 no active window: windowactivate skipped" "$ok"

# Interpreter-wrapped copilot/aider/opencode (cmdline match) -> plain.
for wrapped_cli in copilot aider opencode; do
    printf '#!/usr/bin/env bash\nsleep 300\n' >"$TMP/wrapbin/$wrapped_cli"
    chmod +x "$TMP/wrapbin/$wrapped_cli"
    setsid bash "$TMP/wrapbin/$wrapped_cli" >/dev/null 2>&1 &
    wrapped=$!
    CHILD_PIDS+=("$wrapped")
    wait_for_tree "interpreter-wrapped $wrapped_cli tree" "$wrapped" 1 "$wrapped_cli"
    assert_eq "classify_cli: interpreter-wrapped $wrapped_cli (cmdline match) -> plain" \
        "plain" "$(classify_cli "$wrapped")"
done

# ==============================================================================
# desktop notifications (notify-send present)
# ==============================================================================
NOTIFYLOG="$TMP/notify.log"
NOTIFYSTUBS="$TMP/notifystubs"
mkdir -p "$NOTIFYSTUBS"
cp "$STUBS/maim" "$STUBS/xclip" "$STUBS/xdotool" "$NOTIFYSTUBS/"
cat >"$NOTIFYSTUBS/notify-send" <<EOF
#!/usr/bin/env bash
echo "\$@" >>"$NOTIFYLOG"
EOF
chmod +x "$NOTIFYSTUBS/notify-send"

# Success -> one notification naming the detected CLI.
root="$(spawn_tree claude)"
rm -f "$NOTIFYLOG"
shot="$(run_e2e_stubs "$NOTIFYSTUBS" "$root" --full)"
rc=$?
assert_eq "e2e notify success: exit 0" "0" "$rc"
assert_eq "e2e notify success: notification names the CLI" \
    "hotshot Screenshot captured (CLI: claude)" "$(cat "$NOTIFYLOG")"
ok=1; [ -s "$shot" ] && ok=0
check "e2e notify success: screenshot created and echoed" "$ok"

# Injection warning (no xdotool) -> the notification must not claim plain
# success. Without xdotool the X11 focus step cannot run either, so no CLI is
# detected and the notification names none; the clipboard case below keeps
# xdotool and covers the named-CLI shape.
NOTIFYNOXDO="$TMP/notifynoxdo"
mkdir -p "$NOTIFYNOXDO"
cp "$STUBS/maim" "$STUBS/xclip" "$NOTIFYSTUBS/notify-send" "$NOTIFYNOXDO/"
rm -f "$NOTIFYLOG"
shot="$(run_e2e_stubs "$NOTIFYNOXDO" "$root" --full 2>/dev/null)"
rc=$?
assert_eq "e2e notify injection warning: exit 0" "0" "$rc"
assert_eq "e2e notify injection warning: notification reports the failure" \
    "hotshot Screenshot saved, but typing or the clipboard failed (CLI: unknown); see the hotshot log" "$(cat "$NOTIFYLOG")"

# Clipboard warning (no xclip) -> same.
NOTIFYNOXCLIP="$TMP/notifynoxclip"
mkdir -p "$NOTIFYNOXCLIP"
cp "$STUBS/maim" "$STUBS/xdotool" "$NOTIFYSTUBS/notify-send" "$NOTIFYNOXCLIP/"
rm -f "$NOTIFYLOG"
shot="$(run_e2e_stubs "$NOTIFYNOXCLIP" "$root" --full 2>/dev/null)"
assert_eq "e2e notify clipboard warning: notification reports the failure" \
    "hotshot Screenshot saved, but typing or the clipboard failed (CLI: claude); see the hotshot log" "$(cat "$NOTIFYLOG")"

# Interpreter-wrapped claude (comm is the interpreter, only the cmdline names
# the script, as with `node .../claude`) -> classified claude end to end. The
# notification is the only output that distinguishes claude from unknown.
setsid bash "$TMP/wrapbin/claude" >/dev/null 2>&1 &
wrapped_root=$!
CHILD_PIDS+=("$wrapped_root")
wait_for_tree "interpreter-wrapped claude tree (e2e)" "$wrapped_root" 1 claude
rm -f "$NOTIFYLOG"
shot="$(run_e2e_stubs "$NOTIFYSTUBS" "$wrapped_root" --full)"
rc=$?
assert_eq "e2e interpreter-wrapped claude: exit 0" "0" "$rc"
assert_eq "e2e interpreter-wrapped claude: notification names claude" \
    "hotshot Screenshot captured (CLI: claude)" "$(cat "$NOTIFYLOG")"
assert_eq "e2e interpreter-wrapped claude: typed bracketed path" "[$shot] " "$(cat "$TYPELOG")"

# Multi-tab terminal server: claude and copilot siblings under one focused pid
# -> the escaped bare path, end to end. A fresh tree rather than $mixed_root so
# the case does not depend on how long the earlier sleep has been running.
setsid bash -c "bash -c 'exec -a copilot sleep 300' & bash -c 'exec -a claude sleep 300' & wait" >/dev/null 2>&1 &
mixed_e2e_root=$!
CHILD_PIDS+=("$mixed_e2e_root")
wait_for_tree "claude + copilot sibling tree (e2e)" "$mixed_e2e_root" 3 copilot claude
mkdir -p "$TMP/spaced dir"
rm -f "$NOTIFYLOG"
shot="$(run_e2e_stubs "$NOTIFYSTUBS" "$mixed_e2e_root" --full --dir "$TMP/spaced dir")"
rc=$?
assert_eq "e2e claude + copilot siblings: exit 0" "0" "$rc"
assert_eq "e2e claude + copilot siblings: notification names plain" \
    "hotshot Screenshot captured (CLI: plain)" "$(cat "$NOTIFYLOG")"
assert_eq "e2e claude + copilot siblings: typed escaped bare path, not bracketed" \
    "$(shell_escape "$shot") " "$(cat "$TYPELOG")"

# die() -> the failure reason is also sent as a notification.
printf '#!/usr/bin/env bash\nexit 1\n' >"$NOTIFYSTUBS/maim"
rm -f "$NOTIFYLOG"
run_e2e_stubs "$NOTIFYSTUBS" "$plain_root" >/dev/null 2>&1
rc=$?
assert_eq "e2e notify die: exit 1" "1" "$rc"
assert_eq "e2e notify die: notification carries the die reason" \
    "hotshot capture cancelled or maim failed" "$(cat "$NOTIFYLOG")"
grep -q " run=.* hotshot: capture cancelled or maim failed$" "$HOTSHOT_LOG_FILE"
check "e2e notify die: fatal message mirrored to the local log" $?

# normalize_shot_dir
assert_eq "normalize_shot_dir: absolute unchanged" "/a/b" "$(normalize_shot_dir /a/b)"
assert_eq "normalize_shot_dir: relative anchored to PWD" "$PWD/shots" "$(normalize_shot_dir shots)"
assert_eq "normalize_shot_dir: bare ~ is HOME" "/home/u" "$(HOME=/home/u normalize_shot_dir '~')"
assert_eq "normalize_shot_dir: ~/x is under HOME" "/home/u/x" "$(HOME=/home/u normalize_shot_dir \~/x)"

# A directory named "claude notes" inside one argument is not the claude CLI.
CLAUDE_DIR_ARG="$TMP/home/me/claude notes/tool.js"
setsid bash -c 'exec -a "$0" sleep 300' "$CLAUDE_DIR_ARG" >/dev/null 2>&1 &
arg_root=$!
CHILD_PIDS+=("$arg_root")
wait_for_tree "'claude <x>' argument tree" "$arg_root" 1 sleep
assert_eq "classify_cli: 'claude <x>' path component in an argument -> unknown" \
    "unknown" "$(classify_cli "$arg_root")"

setsid bash -c '"$1" 300 & exec -a "$0" sleep 300' "$CLAUDE_DIR_ARG" "$FAKEBIN/copilot" >/dev/null 2>&1 &
arg_root=$!
CHILD_PIDS+=("$arg_root")
wait_for_tree "copilot sibling of a 'claude <x>' argument tree" "$arg_root" 2 copilot sleep
assert_eq "classify_cli: copilot sibling of a 'claude <x>' argument -> plain" \
    "plain" "$(classify_cli "$arg_root")"

# Kernels without CONFIG_PROC_CHILDREN: the children files are absent, so the
# tree must still be walked via pgrep, then via /proc/*/stat.
setsid bash -c '"$1" 300 & exec -a "$0" sleep 300' "$FAKEBIN/claude" "$FAKEBIN/claude" >/dev/null 2>&1 &
nc_root=$!
CHILD_PIDS+=("$nc_root")
wait_for_tree "no-children-files tree" "$nc_root" 2 claude sleep
# The cat stubs are defined inside a subshell body, so they cannot leak into
# the rest of the suite; at top level, shellcheck <= 0.10 also reports every
# earlier `cat` in this file as SC2218 "function is only defined later".
without_children_files() ( # $@ = command to run
    cat() {
        case "$*" in */children*) return 1 ;; esac
        command cat "$@"
    }
    "$@"
)
without_cat() ( # $@ = command to run
    cat() { return 1; }
    "$@"
)
ok=1; [ "$(without_children_files descendants "$nc_root" 2>/dev/null | wc -l)" -ge 2 ] && ok=0
check "descendants: pgrep fallback without children files walks the tree" "$ok"
assert_eq "classify_cli: no children files -> claude via pgrep fallback" \
    "claude" "$(without_children_files classify_cli "$nc_root" 2>/dev/null)"
have() { [ "$1" != pgrep ] && command -v "$1" >/dev/null 2>&1; }
ok=1; [ "$(without_children_files descendants "$nc_root" 2>/dev/null | wc -l)" -ge 2 ] && ok=0
check "descendants: /proc stat fallback without children files or pgrep" "$ok"
warn="$(without_cat descendants "$nc_root" 2>&1 >/dev/null)"
case "$warn" in *"[WARN] cli.detection_unavailable"*) ok=0 ;; *) ok=1 ;; esac
check "descendants: WARN cli.detection_unavailable when no source is usable" "$ok"
eval "$(extract_fn have)"

# The same three paths end to end: the real script, with a cat stub on PATH
# that fails on the children files the way a missing file does.
NOCHILD="$TMP/nochildstubs"
mkdir -p "$NOCHILD"
cp "$NOTIFYSTUBS"/* "$NOCHILD/"
# the notify-die test above left a failing maim in NOTIFYSTUBS; capture must succeed here
cp "$STUBS/maim" "$NOCHILD/maim"
cat >"$NOCHILD/cat" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in */children) exit 1 ;; esac; done
exec /bin/cat "$@"
EOF
chmod +x "$NOCHILD/cat"
nc_e2e_root="$(spawn_tree claude)"

rm -f "$NOTIFYLOG"
run_e2e_stubs "$NOCHILD" "$nc_e2e_root" --full >/dev/null
rc=$?
assert_eq "e2e no children files (pgrep): exit 0" "0" "$rc"
assert_eq "e2e no children files (pgrep): notification names claude" \
    "hotshot Screenshot captured (CLI: claude)" "$(cat "$NOTIFYLOG")"

printf '#!/usr/bin/env bash\nexit 3\n' >"$NOCHILD/pgrep"
chmod +x "$NOCHILD/pgrep"
rm -f "$NOTIFYLOG"
run_e2e_stubs "$NOCHILD" "$nc_e2e_root" --full >/dev/null
rc=$?
assert_eq "e2e no children files (/proc stat): exit 0" "0" "$rc"
assert_eq "e2e no children files (/proc stat): notification names claude" \
    "hotshot Screenshot captured (CLI: claude)" "$(cat "$NOTIFYLOG")"

# Neither source usable (pgrep broken, /proc/*/stat unreadable) -> one warning.
cat >"$NOCHILD/cat" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in */children | /proc/*/stat) exit 1 ;; esac; done
exec /bin/cat "$@"
EOF
rm -f "$NOTIFYLOG"
err="$(run_e2e_stubs "$NOCHILD" "$nc_e2e_root" --full 2>&1 >/dev/null)"
rc=$?
assert_eq "e2e no process-tree source: exit 0" "0" "$rc"
case "$err" in *"[WARN] cli.detection_unavailable"*) ok=0 ;; *) ok=1 ;; esac
check "e2e no process-tree source: WARN cli.detection_unavailable emitted once" "$ok"
ok=1; [ "$(grep -c "cli.detection_unavailable" <<<"$err")" -eq 1 ] && ok=0
check "e2e no process-tree source: warning not repeated per pid" "$ok"

# ==============================================================================
# version, --check-update, --update (#542)
# ==============================================================================
# Pure helpers first.
eval "$(extract_fn version_cmp)"
eval "$(extract_fn is_release_version)"
eval "$(extract_fn release_version_from_tag)"

assert_eq "version_cmp: older" "<" "$(version_cmp 0.3.1 0.3.2)"
assert_eq "version_cmp: newer" ">" "$(version_cmp 0.3.2 0.3.1)"
assert_eq "version_cmp: equal" "=" "$(version_cmp 0.3.1 0.3.1)"
assert_eq "version_cmp: minor numeric, not lexicographic" ">" "$(version_cmp 0.10.0 0.9.0)"
assert_eq "version_cmp: patch numeric, not lexicographic" "<" "$(version_cmp 0.3.9 0.3.10)"
assert_eq "version_cmp: major decides before minor and patch" "<" "$(version_cmp 0.99.99 1.0.0)"

ok=1; is_release_version 0.3.1 && ok=0
check "is_release_version: X.Y.Z -> yes" "$ok"
ok=0; is_release_version 1.2 && ok=1
check "is_release_version: two fields -> no" "$ok"
ok=0; is_release_version 0.3.1.2 && ok=1
check "is_release_version: four fields -> no" "$ok"
ok=0; is_release_version dev && ok=1
check "is_release_version: dev -> no" "$ok"
ok=0; is_release_version v1.2.3 && ok=1
check "is_release_version: leading v -> no" "$ok"
ok=0; is_release_version 0.4.0-beta.1 && ok=1
check "is_release_version: prerelease suffix -> no" "$ok"
ok=0; is_release_version "" && ok=1
check "is_release_version: empty -> no" "$ok"

# --- the shared release-version contract (#565) --------------------------
# contract/version-fixtures.json pins the tag shape, the bare-version guard
# and the ordering every port's updater enforces — macOS
# Sources/HotshotCore/ReleaseVersion.swift behind UpdateChecker's
# parseLatestRelease, this script and the Windows module
# (HotshotCapture.psm1) — the same way ai-cli-fixtures.json and
# typed-text-fixtures.json pin the CLI contract: a tag one port accepts and
# another rejects splits the fleet (two ports update, the third logs a
# failed check), so this suite replays the file too.
VERSION_FIXTURES="$(cd "$(dirname "$SCRIPT")/.." && pwd)/contract/version-fixtures.json"
version_fixture_count="$(jq '.tags | length' "$VERSION_FIXTURES")"
check "version fixtures: file has tag cases" "$([ "${version_fixture_count:-0}" -gt 0 ] && echo 0 || echo 1)"
# The endpoint is part of the contract: the update commands must ask
# exactly the URL the other ports ask.
fx_endpoint="$(jq -r .endpoint "$VERSION_FIXTURES")"
grep -qF "HOTSHOT_RELEASE_API=\"$fx_endpoint\"" "$SCRIPT"
check "version fixtures: update commands ask the contract's endpoint" $?
for ((i = 0; i < version_fixture_count; i++)); do
    fx_name="$(jq -r ".tags[$i].name" "$VERSION_FIXTURES")"
    fx_tag="$(jq -r ".tags[$i].tag" "$VERSION_FIXTURES")"
    fx_version="$(jq -r ".tags[$i].version // empty" "$VERSION_FIXTURES")"
    assert_eq "version fixture (tag): $fx_name" "$fx_version" "$(release_version_from_tag "$fx_tag")"
done
number_fixture_count="$(jq '.numbers | length' "$VERSION_FIXTURES")"
check "version fixtures: file has number cases" "$([ "${number_fixture_count:-0}" -gt 0 ] && echo 0 || echo 1)"
for ((i = 0; i < number_fixture_count; i++)); do
    fx_name="$(jq -r ".numbers[$i].name" "$VERSION_FIXTURES")"
    fx_number="$(jq -r ".numbers[$i].number" "$VERSION_FIXTURES")"
    fx_accept="$(jq -r ".numbers[$i].accept" "$VERSION_FIXTURES")"
    if is_release_version "$fx_number"; then fx_got="true"; else fx_got="false"; fi
    assert_eq "version fixture (number): $fx_name" "$fx_accept" "$fx_got"
done
compare_fixture_count="$(jq '.compare | length' "$VERSION_FIXTURES")"
check "version fixtures: file has compare cases" "$([ "${compare_fixture_count:-0}" -gt 0 ] && echo 0 || echo 1)"
for ((i = 0; i < compare_fixture_count; i++)); do
    fx_name="$(jq -r ".compare[$i].name" "$VERSION_FIXTURES")"
    fx_left="$(jq -r ".compare[$i].left" "$VERSION_FIXTURES")"
    fx_right="$(jq -r ".compare[$i].right" "$VERSION_FIXTURES")"
    fx_expect="$(jq -r ".compare[$i].expect" "$VERSION_FIXTURES")"
    assert_eq "version fixture (compare): $fx_name" "$fx_expect" "$(version_cmp "$fx_left" "$fx_right")"
done

# --version: a checkout copy has no recorded version, needs no graphical
# session (it exits during argument parsing), and logs nothing.
rm -f "$HOTSHOT_LOG_FILE"
out="$(BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" bash "$SCRIPT" --version 2>&1)"
rc=$?
assert_eq "--version: exit 0" "0" "$rc"
assert_eq "--version: checkout copy prints dev" "hotshot dev" "$out"
ok=1; [ ! -e "$HOTSHOT_LOG_FILE" ] && ok=0
check "--version: writes nothing to the capture log" "$ok"

# --help documents the version commands.
out="$(BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" bash "$SCRIPT" --help 2>&1)"
for flag in --version --check-update --update; do
    case "$out" in
        *"$flag"*) check "--help: documents $flag" 0 ;;
        *) check "--help: documents $flag" 1 ;;
    esac
done

# A copy installed by linux/install.sh carries a recorded version. The copy
# keeps the source's basename so the coverage harness attributes its traced
# lines to hotshot-capture.sh.
INSTALLED="$TMP/installed"
mkdir -p "$INSTALLED"
stamp_version() { # $1 = version, $2 = source, $3 = destination
    sed "s/^HOTSHOT_VERSION=\"dev\"\$/HOTSHOT_VERSION=\"$1\"/" "$2" >"$3"
}
fresh_install() { # $1 = version; rewrites the installed copy under test
    stamp_version "$1" "$SCRIPT" "$INSTALLED/hotshot-capture.sh"
    chmod +x "$INSTALLED/hotshot-capture.sh"
}
fresh_install 0.3.1
out="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" PATH="/usr/bin:/bin" bash "$INSTALLED/hotshot-capture.sh" --version 2>&1)"
assert_eq "--version: installed copy prints its recorded version" "hotshot 0.3.1" "$out"

# --- stubbed network ----------------------------------------------------------
# curl/wget stubs answer from files the tests rewrite (the API JSON and the
# release tarball) and log every invocation, so tests can assert on the
# URLs asked for, the timeout flag, and how many requests were made.
UPSTUBS="$TMP/upstubs"
WGETONLY="$TMP/wgetonly"    # core tools + wget stub, no curl anywhere
NONETTOOLS="$TMP/nonettools" # core tools only: neither curl nor wget
CURLLOG="$TMP/curl.log"
WGETLOG="$TMP/wget.log"
CURL_API_FILE="$TMP/release-api.json"
CURL_TARBALL_FILE="$TMP/release.tar.gz"
mkdir -p "$UPSTUBS"

net_stub() { # $1 = stub file, $2 = log file, $3 = failure exit code
    cat >"$1" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$2"
for a in "\$@"; do
    case "\$a" in
        https://api.github.com/*)
            [ "\${NET_FAIL:-}" = 1 ] && exit $3
            cat "$CURL_API_FILE" && exit 0
            exit $3 ;;
        https://github.com/hivecommons/hotshot/archive/*)
            [ "\${NET_FAIL:-}" = 1 ] && exit $3
            cat "$CURL_TARBALL_FILE" && exit 0
            exit $3 ;;
    esac
done
exit $3
EOF
    chmod +x "$1"
}
net_stub "$UPSTUBS/curl" "$CURLLOG" 22

# A minimal tool set for the update commands that excludes /usr/bin, so the
# wget-only and no-network runs cannot find the host's real curl.
mk_nettools() { # $1 = dir
    mkdir -p "$1"
    for t in bash date mktemp sed tar install cp rm cat head tr grep dirname basename; do
        ln -sf "$(command -v "$t")" "$1/$t"
    done
}
mk_nettools "$WGETONLY"
mk_nettools "$NONETTOOLS"
net_stub "$WGETONLY/wget" "$WGETLOG" 4

# Stubs that make the `install` step of --update fail (exit 1) or succeed
# while writing garbage, for the two "old copy survives" branches.
INSTALLFAIL="$TMP/installfail"
INSTALLGARBAGE="$TMP/installgarbage"
SEDFAIL="$TMP/sedfail"
MVFAIL="$TMP/mvfail"
mkdir -p "$INSTALLFAIL" "$INSTALLGARBAGE" "$SEDFAIL" "$MVFAIL"
printf '#!/usr/bin/env bash\nexit 1\n' >"$INSTALLFAIL/install"
chmod +x "$INSTALLFAIL/install"
cat >"$INSTALLGARBAGE/install" <<'EOF'
#!/usr/bin/env bash
# consume the flags; the destination is the last argument
for a in "$@"; do :; done
printf 'this is not the new script\n' >"$a"
EOF
chmod +x "$INSTALLGARBAGE/install"
# An mv stub that always fails, for the rename step of --update (the staged
# file is written beside the installed one, then moved over it, #554).
printf '#!/usr/bin/env bash\nexit 1\n' >"$MVFAIL/mv"
chmod +x "$MVFAIL/mv"
# A sed stub that fails only on the staging rewrite (its script argument
# names the placeholder), so the parse pipeline before it still works.
cat >"$SEDFAIL/sed" <<'STUBEOF'
#!/usr/bin/env bash
for a in "$@"; do
    case "$a" in
        *HOTSHOT_VERSION*) exit 1 ;;
    esac
done
exec /usr/bin/sed "$@"
STUBEOF
chmod +x "$SEDFAIL/sed"

run_version_cmd() { # $1 = script, $2 = net mode (curl|wget|none|installfail|installgarbage|mvfail)
    local script="$1" mode="$2" path
    shift 2
    case "$mode" in
        curl) path="$UPSTUBS:/usr/bin:/bin" ;;
        wget) path="$WGETONLY" ;;
        none) path="$NONETTOOLS" ;;
        installfail) path="$INSTALLFAIL:$UPSTUBS:/usr/bin:/bin" ;;
        installgarbage) path="$INSTALLGARBAGE:$UPSTUBS:/usr/bin:/bin" ;;
        sedfail) path="$SEDFAIL:$UPSTUBS:/usr/bin:/bin" ;;
        mvfail) path="$MVFAIL:$UPSTUBS:/usr/bin:/bin" ;;
    esac
    env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" \
        PATH="$path" NET_FAIL="${NET_FAIL:-0}" \
        ${HOTSHOT_UPDATE_TIMEOUT:+HOTSHOT_UPDATE_TIMEOUT="$HOTSHOT_UPDATE_TIMEOUT"} \
        bash "$script" "$@"
}

# A release tarball fixture: the real script — placeholder intact, like a
# tarball GitHub serves — under the root directory GitHub names after the
# release. $3 optionally overrides the staged script's contents.
make_release_tarball() { # $1 = version, $2 = output file, $3 = optional script override
    local root="hotshot-$1" dir="$TMP/tarball-src-$1"
    rm -rf "$dir"
    mkdir -p "$dir/$root/linux"
    if [ -n "${3:-}" ]; then
        printf '%s\n' "$3" >"$dir/$root/linux/hotshot-capture.sh"
    else
        cp "$SCRIPT" "$dir/$root/linux/hotshot-capture.sh"
    fi
    tar -czf "$2" -C "$dir" "$root"
}

api_json() { # $1 = tag_name; rewrites the stub's API answer
    printf '{\n  "url": "https://api.github.com/repos/hivecommons/hotshot/releases/123",\n  "html_url": "https://github.com/hivecommons/hotshot/releases/tag/%s",\n  "tag_name": "%s",\n  "name": "%s"\n}\n' \
        "$1" "$1" "$1" >"$CURL_API_FILE"
}

# --- --check-update -----------------------------------------------------------
api_json v0.3.2
make_release_tarball 0.3.2 "$CURL_TARBALL_FILE"
fresh_install 0.3.1
rm -f "$CURLLOG"
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --check-update 2>&1)"
rc=$?
assert_eq "check-update (newer): exit 0" "0" "$rc"
assert_eq "check-update (newer): names both versions and the update command" \
    "hotshot 0.3.1 -> 0.3.2 is available; run 'hotshot-capture --update' to install it" "$out"
grep -q -- "--max-time 5" "$CURLLOG"
check "check-update: request carries the short timeout" $?
grep -qF "https://api.github.com/repos/hivecommons/hotshot/releases/latest" "$CURLLOG"
check "check-update: asks this project's releases endpoint" $?
ok=1; [ "$(grep -c "https://" "$CURLLOG")" -eq 1 ] && ok=0
check "check-update: makes exactly one request (no download)" "$ok"

# Up to date.
fresh_install 0.3.2
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --check-update 2>&1)"
rc=$?
assert_eq "check-update (up to date): exit 0" "0" "$rc"
assert_eq "check-update (up to date): says so" "hotshot 0.3.2 (up to date)" "$out"

# Ahead of the latest release.
fresh_install 0.4.0
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --check-update 2>&1)"
assert_eq "check-update (ahead): says so and does not offer a downgrade" \
    "hotshot 0.4.0 is newer than the latest release (0.3.2) — not updating" "$out"

# A development copy reports itself and the latest release.
out="$(run_version_cmd "$SCRIPT" curl --check-update 2>&1)"
rc=$?
assert_eq "check-update (dev copy): exit 0" "0" "$rc"
assert_eq "check-update (dev copy): names the development copy and the latest release" \
    "hotshot dev (development copy); latest release: 0.3.2" "$out"

# A latest release that is not a plain vX.Y.Z tag cannot be compared.
api_json v0.4.0-beta.1
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --check-update 2>&1)"
rc=$?
assert_eq "check-update (non-release tag): exit 1" "1" "$rc"
case "$out" in *"could not read the latest release"*) check "check-update (non-release tag): message" 0 ;; *) check "check-update (non-release tag): message" 1 ;; esac

# Malformed API answer.
printf '429 Too Many Requests (rate-limited HTML page)\n' >"$CURL_API_FILE"
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --check-update 2>&1)"
rc=$?
assert_eq "check-update (malformed answer): exit 1" "1" "$rc"
case "$out" in *"could not read the latest release"*) check "check-update (malformed answer): message" 0 ;; *) check "check-update (malformed answer): message" 1 ;; esac

# No download tool installed.
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" none --check-update 2>&1)"
rc=$?
assert_eq "check-update (no curl/wget): exit 1" "1" "$rc"
case "$out" in *"install 'curl' or 'wget'"*) check "check-update (no curl/wget): message names the tools" 0 ;; *) check "check-update (no curl/wget): message names the tools" 1 ;; esac
api_json v0.3.2

# The request fails outright.
NET_FAIL=1
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --check-update 2>&1)"
rc=$?
assert_eq "check-update (request failed): exit 1" "1" "$rc"
case "$out" in *"could not read the latest release"*) check "check-update (request failed): message" 0 ;; *) check "check-update (request failed): message" 1 ;; esac
unset NET_FAIL

# wget is used when curl is absent (PATH holds no curl at all).
fresh_install 0.3.1
rm -f "$WGETLOG"
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" wget --check-update 2>&1)"
rc=$?
assert_eq "check-update (wget): exit 0" "0" "$rc"
assert_eq "check-update (wget): same answer via wget" \
    "hotshot 0.3.1 -> 0.3.2 is available; run 'hotshot-capture --update' to install it" "$out"
grep -q -- "-T 5" "$WGETLOG"
check "check-update (wget): request carries the short timeout" $?

# HOTSHOT_UPDATE_TIMEOUT overrides the ceiling.
rm -f "$CURLLOG"
HOTSHOT_UPDATE_TIMEOUT=9
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --check-update 2>&1)"
unset HOTSHOT_UPDATE_TIMEOUT
grep -q -- "--max-time 9" "$CURLLOG"
check "check-update: HOTSHOT_UPDATE_TIMEOUT overrides the timeout" $?

# --- --update -----------------------------------------------------------------
# Newer release: download, verify, replace in place.
fresh_install 0.3.1
rm -f "$CURLLOG"
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --update 2>&1)"
rc=$?
assert_eq "update (newer): exit 0" "0" "$rc"
assert_eq "update (newer): reports the replacement" \
    "Updated: $INSTALLED/hotshot-capture.sh (hotshot 0.3.1 -> 0.3.2)" "$out"
out="$(bash "$INSTALLED/hotshot-capture.sh" --version)"
assert_eq "update (newer): installed copy reports the new version" "hotshot 0.3.2" "$out"
ok=1; [ -x "$INSTALLED/hotshot-capture.sh" ] && ok=0
check "update (newer): installed copy stays executable" "$ok"
stamp_version 0.3.2 "$SCRIPT" "$TMP/expected-0.3.2"
cmp -s "$TMP/expected-0.3.2" "$INSTALLED/hotshot-capture.sh"
check "update (newer): installed copy is the release script stamped with its version" $?
grep -qF "https://github.com/hivecommons/hotshot/archive/refs/tags/v0.3.2.tar.gz" "$CURLLOG"
check "update (newer): downloads the release tarball over HTTPS" $?
ok=1; [ "$(grep -c "https://" "$CURLLOG")" -eq 2 ] && ok=0
check "update (newer): asks the endpoint then downloads once" "$ok"
ok=1; [ -z "$(find "$INSTALLED" -name '.hotshot-capture.new.*' -print -quit)" ] && ok=0
check "update (newer): no staging file left beside the installed copy" "$ok"

# Already up to date: nothing happens.
fresh_install 0.3.2
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --update 2>&1)"
rc=$?
assert_eq "update (up to date): exit 0" "0" "$rc"
assert_eq "update (up to date): says so" "hotshot 0.3.2 — already up to date" "$out"
stamp_version 0.3.2 "$SCRIPT" "$TMP/expected-0.3.2"
cmp -s "$TMP/expected-0.3.2" "$INSTALLED/hotshot-capture.sh"
check "update (up to date): installed copy untouched" $?

# Ahead of the latest release: never moved backwards.
fresh_install 0.4.0
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --update 2>&1)"
rc=$?
assert_eq "update (ahead): exit 0" "0" "$rc"
assert_eq "update (ahead): says so" \
    "hotshot 0.4.0 is newer than the latest release (0.3.2) — not updating" "$out"
stamp_version 0.4.0 "$SCRIPT" "$TMP/expected-0.4.0"
cmp -s "$TMP/expected-0.4.0" "$INSTALLED/hotshot-capture.sh"
check "update (ahead): installed copy untouched" $?

# A development copy is never moved at all.
cp "$SCRIPT" "$TMP/pristine-checkout.sh"
out="$(run_version_cmd "$SCRIPT" curl --update 2>&1)"
rc=$?
assert_eq "update (dev copy): exit 0" "0" "$rc"
assert_eq "update (dev copy): refuses and says how to install a release" \
    "hotshot dev (development copy) — not updating; install a release with linux/install.sh" "$out"
cmp -s "$TMP/pristine-checkout.sh" "$SCRIPT"
check "update (dev copy): checkout copy untouched" $?

# No download tool installed.
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" none --update 2>&1)"
rc=$?
assert_eq "update (no curl/wget): exit 1" "1" "$rc"
case "$out" in *"install 'curl' or 'wget'"*) check "update (no curl/wget): message names the tools" 0 ;; *) check "update (no curl/wget): message names the tools" 1 ;; esac

# The release check itself fails.
fresh_install 0.3.1
NET_FAIL=1
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --update 2>&1)"
rc=$?
assert_eq "update (check failed): exit 1" "1" "$rc"
case "$out" in *"could not read the latest release"*) check "update (check failed): message" 0 ;; *) check "update (check failed): message" 1 ;; esac
unset NET_FAIL
stamp_version 0.3.1 "$SCRIPT" "$TMP/expected-0.3.1"
cmp -s "$TMP/expected-0.3.1" "$INSTALLED/hotshot-capture.sh"
check "update (check failed): installed copy untouched" $?

# The tarball download fails.
rm -f "$CURL_TARBALL_FILE"
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --update 2>&1)"
rc=$?
assert_eq "update (download failed): exit 1" "1" "$rc"
case "$out" in *"could not download v0.3.2"*) check "update (download failed): message names the release" 0 ;; *) check "update (download failed): message names the release" 1 ;; esac
cmp -s "$TMP/expected-0.3.1" "$INSTALLED/hotshot-capture.sh"
check "update (download failed): installed copy untouched" $?

# The tarball is not a tarball.
printf 'this is not a tarball\n' >"$CURL_TARBALL_FILE"
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --update 2>&1)"
rc=$?
assert_eq "update (corrupt tarball): exit 1" "1" "$rc"
case "$out" in *"could not unpack"*) check "update (corrupt tarball): message" 0 ;; *) check "update (corrupt tarball): message" 1 ;; esac
cmp -s "$TMP/expected-0.3.1" "$INSTALLED/hotshot-capture.sh"
check "update (corrupt tarball): installed copy untouched" $?

# The tarball does not contain the capture script.
make_release_tarball 0.3.2 "$CURL_TARBALL_FILE" "placeholder: the release dropped the script"
mkdir -p "$TMP/tarball-src-0.3.2-noscript/hotshot-0.3.2"
rm -rf "$TMP/tarball-src-0.3.2"
tar -czf "$CURL_TARBALL_FILE" -C "$TMP/tarball-src-0.3.2-noscript" hotshot-0.3.2
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --update 2>&1)"
rc=$?
assert_eq "update (tarball without the script): exit 1" "1" "$rc"
case "$out" in *"has no linux/hotshot-capture.sh"*) check "update (tarball without the script): message" 0 ;; *) check "update (tarball without the script): message" 1 ;; esac
cmp -s "$TMP/expected-0.3.1" "$INSTALLED/hotshot-capture.sh"
check "update (tarball without the script): installed copy untouched" $?

# The downloaded script does not parse.
make_release_tarball 0.3.2 "$CURL_TARBALL_FILE" 'if [ broken'
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --update 2>&1)"
rc=$?
assert_eq "update (script does not parse): exit 1" "1" "$rc"
case "$out" in *"does not parse"*) check "update (script does not parse): message" 0 ;; *) check "update (script does not parse): message" 1 ;; esac
cmp -s "$TMP/expected-0.3.1" "$INSTALLED/hotshot-capture.sh"
check "update (script does not parse): installed copy untouched" $?

# The downloaded script does not run.
make_release_tarball 0.3.2 "$CURL_TARBALL_FILE" 'exit 1'
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --update 2>&1)"
rc=$?
assert_eq "update (script does not run): exit 1" "1" "$rc"
case "$out" in *"does not run"*) check "update (script does not run): message" 0 ;; *) check "update (script does not run): message" 1 ;; esac
cmp -s "$TMP/expected-0.3.1" "$INSTALLED/hotshot-capture.sh"
check "update (script does not run): installed copy untouched" $?

# Staging the downloaded script fails (e.g. no space left for the temp
# file): the old copy is untouched.
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" sedfail --update 2>&1)"
rc=$?
assert_eq "update (staging failed): exit 1" "1" "$rc"
case "$out" in *"could not stage the v0.3.2 script in the temporary directory"*) check "update (staging failed): message" 0 ;; *) check "update (staging failed): message" 1 ;; esac
cmp -s "$TMP/expected-0.3.1" "$INSTALLED/hotshot-capture.sh"
check "update (staging failed): installed copy untouched" $?

# The downloaded script is not the release that was asked for.
stamp_version 0.9.9 "$SCRIPT" "$TMP/wrong-release-script"
make_release_tarball 0.3.2 "$CURL_TARBALL_FILE" "$(cat "$TMP/wrong-release-script")"
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --update 2>&1)"
rc=$?
assert_eq "update (wrong release): exit 1" "1" "$rc"
assert_eq "update (wrong release): message names what it actually reported" \
    "hotshot: the downloaded script is not v0.3.2 (it reported 'hotshot 0.9.9')" "$out"
cmp -s "$TMP/expected-0.3.1" "$INSTALLED/hotshot-capture.sh"
check "update (wrong release): installed copy untouched" $?

# The staging of the new copy beside the installed one fails (e.g. no space
# left for a second file): the old copy is still in place, untouched — the
# replacement is a rename, so nothing writes over the installed file before
# it (#554).
make_release_tarball 0.3.2 "$CURL_TARBALL_FILE"
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" installfail --update 2>&1)"
rc=$?
assert_eq "update (install failed): exit 1" "1" "$rc"
case "$out" in *"could not stage the v0.3.2 script beside"*) check "update (install failed): message" 0 ;; *) check "update (install failed): message" 1 ;; esac
cmp -s "$TMP/expected-0.3.1" "$INSTALLED/hotshot-capture.sh"
check "update (install failed): installed copy untouched" $?
ok=1; [ -z "$(find "$INSTALLED" -name '.hotshot-capture.new.*' -print -quit)" ] && ok=0
check "update (install failed): no staging file left beside the installed copy" "$ok"

# The rename over the installed copy fails: the old copy is still in place
# and the staged file beside it is cleaned up (#554).
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" mvfail --update 2>&1)"
rc=$?
assert_eq "update (rename failed): exit 1" "1" "$rc"
case "$out" in *"could not install the v0.3.2 script over"*) check "update (rename failed): message" 0 ;; *) check "update (rename failed): message" 1 ;; esac
cmp -s "$TMP/expected-0.3.1" "$INSTALLED/hotshot-capture.sh"
check "update (rename failed): installed copy untouched" $?
ok=1; [ -z "$(find "$INSTALLED" -name '.hotshot-capture.new.*' -print -quit)" ] && ok=0
check "update (rename failed): no staging file left beside the installed copy" "$ok"

# The installed copy does not verify after the swap: the old copy is put
# back.
out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" installgarbage --update 2>&1)"
rc=$?
assert_eq "update (verify failed): exit 1" "1" "$rc"
case "$out" in *"did not verify — the previous copy was put back"*) check "update (verify failed): message" 0 ;; *) check "update (verify failed): message" 1 ;; esac
cmp -s "$TMP/expected-0.3.1" "$INSTALLED/hotshot-capture.sh"
check "update (verify failed): the old copy was put back" $?
out="$(bash "$INSTALLED/hotshot-capture.sh" --version)"
assert_eq "update (verify failed): put-back copy still answers --version" "hotshot 0.3.1" "$out"

# An unwritable install location is refused, not sudo'd around.
if [ "$(id -u)" -eq 0 ]; then
    check "update (unwritable): exit 1 (skipped as root)" 0
    check "update (unwritable): message (skipped as root)" 0
    check "update (unwritable): installed copy untouched (skipped as root)" 0
else
    fresh_install 0.3.1
    chmod 444 "$INSTALLED/hotshot-capture.sh"
    out="$(run_version_cmd "$INSTALLED/hotshot-capture.sh" curl --update 2>&1)"
    rc=$?
    chmod 755 "$INSTALLED/hotshot-capture.sh"
    assert_eq "update (unwritable): exit 1" "1" "$rc"
    case "$out" in *"never uses sudo"*) check "update (unwritable): message" 0 ;; *) check "update (unwritable): message" 1 ;; esac
    stamp_version 0.3.1 "$SCRIPT" "$TMP/expected-0.3.1-ro"
    cmp -s "$TMP/expected-0.3.1-ro" "$INSTALLED/hotshot-capture.sh"
    check "update (unwritable): installed copy untouched" $?
fi

# --- the capture path never contacts the network ------------------------------
# A plain capture with the network stubs ahead of the real tools: no request
# may be made and nothing may wait on one.
rm -f "$CURLLOG"
mkdir -p "$TMP/netshots"
shot="$(env -i BASH_ENV="${HOTSHOT_COVERAGE_RC:-}" HOME="$HOME" HOTSHOT_LOG_FILE="$HOTSHOT_LOG_FILE" DISPLAY=:99 \
    PATH="$UPSTUBS:$STUBS:/usr/bin:/bin" HOTSHOT_DIR="$TMP/netshots" HOTSHOT_TEST_FOCUS_PID="$plain_root" \
    bash "$SCRIPT" --full 2>"$TMP/netcap.err")"
rc=$?
assert_eq "capture makes no network request: exit 0" "0" "$rc"
ok=1; [ -s "$shot" ] && ok=0
check "capture makes no network request: screenshot still captured" "$ok"
ok=1; [ ! -e "$CURLLOG" ] && ok=0
check "capture makes no network request: no network tool was invoked" "$ok"

# --- static promises of the update design -------------------------------------
ok=1; grep -v '^[[:space:]]*#' "$SCRIPT" | grep -q 'sudo' && ok=0
check "update design: the script never runs sudo" "$ok"
ok=0; grep -q 'http://' "$SCRIPT" && ok=1
check "update design: every URL in the script is HTTPS" "$ok"

# ==============================================================================
echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
