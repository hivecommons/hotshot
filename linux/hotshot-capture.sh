#!/usr/bin/env bash
# hotshot for Linux — capture a screenshot, load the clipboard, and type the
# path into the focused terminal in the format its AI CLI understands.
#
# Behavior contract (parity with the macOS app):
#   1. Capture a region (default) or full-screen screenshot to a PNG file.
#   2. Load the clipboard with the PNG image (and, when a multi-format
#      clipboard helper is available, the plain-text path and file URI too).
#   3. Detect which AI CLI is running in the focused terminal by walking its
#      child processes, then type the matching format:
#        claude                     -> "[path] "   (bracketed)
#        copilot / aider / opencode -> escaped bare path + " "
#        gemini                     -> "@" + escaped bare path + " "
#        unknown                    -> "[path] "   (historical default)
#      A tree holding two or more different known CLIs (multi-tab terminal
#      server) -> escaped bare path, which every supported CLI accepts.
#
# Works on X11 (maim/scrot + xclip + xdotool) and Wayland
# (grim/slurp + wl-copy + wtype/ydotool; window focus via sway/hyprland IPC).
#
# Usage: hotshot-capture.sh [--region|--full] [--no-type] [--dir DIR]
#                         [--version] [--check-update] [--update]
#
#   --version      print the installed version ("hotshot dev" for a checkout
#                  copy; install.sh records the release it installs)
#   --check-update ask this project's releases whether a newer one is
#                  published (one short HTTPS request, only when run)
#   --update       replace this script in place with the newest release when
#                  it is newer (linux/README.md, "Version and updates");
#                  the capture hotkey never contacts the network or waits
#                  for an update
set -u

# Bounded local diagnostic sink (issue #414): in the documented primary launch
# mode (a global hotkey) this script has no terminal, so stderr — and with it
# every diagnostic and fatal message — goes nowhere. Each line is mirrored,
# best-effort, into a per-user log that survives the run. Override the location
# with HOTSHOT_LOG_FILE and the cap with HOTSHOT_LOG_MAX_BYTES. Like every
# other diagnostic (#77) this stays local-only: no exporter, no network flow.
HOTSHOT_LOG_FILE="${HOTSHOT_LOG_FILE:-${XDG_STATE_HOME:-${HOME:-}/.local/state}/hotshot/capture.log}"
HOTSHOT_LOG_MAX_BYTES="${HOTSHOT_LOG_MAX_BYTES:-65536}"

# Every hotkey press is a fresh process appending to that one shared log, so
# each mirrored line is stamped "<local time> run=<run id>" (#517): lines group
# by run id even when concurrent captures interleave. The id is the start time
# plus this pid; neither is sensitive (#77).
HOTSHOT_RUN_ID="$(date +%Y%m%d-%H%M%S 2>/dev/null)-$$"

# Installed version (#542), recorded by linux/install.sh when it installs:
# the same git-describe release scripts/build.sh stamps into the macOS
# binary's BuildVersion.swift. The committed placeholder is "dev", so a
# checkout copy — or one installed from a checkout that is not exactly at a
# release tag — reports "dev", and --update never moves such a copy.
HOTSHOT_VERSION="dev"

MODE="region"
DO_TYPE=1

# xdg-user-dirs keeps PICTURES in ~/.config/user-dirs.dirs and does not export
# it, so ask `xdg-user-dir`; an exported XDG_PICTURES_DIR still wins.
# `xdg-user-dir` answers $HOME (or nothing) when PICTURES is not configured,
# which would scatter shots into ~/hotshot, so treat that as unset.
default_pictures_dir() {
    local dir=""
    if [ -n "${XDG_PICTURES_DIR:-}" ]; then
        printf '%s' "$XDG_PICTURES_DIR"
        return
    fi
    if command -v xdg-user-dir >/dev/null 2>&1; then
        dir="$(xdg-user-dir PICTURES 2>/dev/null)"
    fi
    case "$dir" in
        "" | "$HOME" | "$HOME/") printf '%s' "$HOME/Pictures" ;;
        *) printf '%s' "$dir" ;;
    esac
}

# The typed path is read by a terminal whose cwd differs from this launcher's,
# so expand a leading ~ and anchor relative paths (parity with the macOS app).
normalize_shot_dir() {
    case "$1" in
        "~") printf '%s' "$HOME" ;;
        \~/*) printf '%s' "$HOME/${1#\~/}" ;;
        /*) printf '%s' "$1" ;;
        *) printf '%s' "$PWD/$1" ;;
    esac
}

SHOT_DIR="${HOTSHOT_DIR:-$(default_pictures_dir)/hotshot}"

die() {
    local msg="hotshot: $*"
    echo "$msg" >&2
    append_log "$msg"
    command -v notify-send >/dev/null 2>&1 && notify-send "hotshot" "$*"
    exit 1
}

have() { command -v "$1" >/dev/null 2>&1; }

# Stable event-name diagnostic logger (parity with the macOS app / issue
# #77): normal diagnostics never include screenshot directory paths,
# filenames, or clipboard contents. Set HOTSHOT_VERBOSE_LOGGING=1 to include
# them for local debugging; this stays local-only, no remote/telemetry flow.
# Set when a non-fatal injection or clipboard warning was logged, so the
# end-of-run notification does not report plain success (#506).
RUN_WARNED=0
log_event() { # $1 = severity (INFO|WARN|ERROR), $2 = event, $3 = optional detail
    local line
    case "$1:$2" in WARN:injection.* | WARN:clipboard.*) RUN_WARNED=1 ;; esac
    line="hotshot [$1] $2${3:+: $3}"
    echo "$line" >&2
    append_log "$line"
}

# Best-effort mirror of one already-formatted diagnostic line into
# HOTSHOT_LOG_FILE (issue #414): stderr of a hotkey-launched process is
# unreachable, so the run's last event must still be readable after the fact.
# A broken sink never fails the capture. Once the file outgrows
# HOTSHOT_LOG_MAX_BYTES only its newest half is kept, so the log stays bounded.
append_log() { # $1 = pre-formatted diagnostic line
    local file="$HOTSHOT_LOG_FILE" dir size tmp
    dir="${file%/*}"
    if [ "$dir" != "$file" ]; then
        mkdir -p "$dir" 2>/dev/null || return 0
    fi
    printf '%s run=%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z 2>/dev/null)" "$HOTSHOT_RUN_ID" "$1" >>"$file" 2>/dev/null || return 0
    size="$(wc -c <"$file" 2>/dev/null)" || return 0
    if [ "${size:-0}" -gt "$HOTSHOT_LOG_MAX_BYTES" ]; then
        tmp="$file.tmp.$$"
        if tail -c "$((HOTSHOT_LOG_MAX_BYTES / 2))" "$file" >"$tmp" 2>/dev/null; then
            mv -f "$tmp" "$file" 2>/dev/null || rm -f "$tmp"
        fi
    fi
}

# Redact a value that may reveal the screenshot directory/filename unless
# HOTSHOT_VERBOSE_LOGGING=1 was set.
redact() {
    if [ "${HOTSHOT_VERBOSE_LOGGING:-}" = "1" ]; then
        printf '%s' "$1"
    else
        printf '%s' "<redacted>"
    fi
}

# A HOTSHOT_LOG_MAX_BYTES that is not a positive integer would break the size
# comparison in append_log on every appended line and silently disable the
# cap — the raw `[: integer expression expected` error goes to stderr, which
# the hotkey launch mode cannot show (#525). Validate the inherited value
# once at startup, warn through the mirrored diagnostic path, and fall back
# to the default, mirroring the Windows module's guard
# (Add-HotshotDiagnosticLog in windows/HotshotCapture.psm1). Reset the value
# before logging so the warning line itself is appended under a valid cap.
# The guard also normalizes leading zeros away: bash reads a leading-zero
# literal as octal in append_log's `$((cap / 2))` expansion, so an
# un-normalized `08`/`09` would fail with `value too great for base`, skip
# the trim branch, and silently disable the cap again. `008` keeps its
# intended cap of 8, like the Windows module's decimal `[int]` cast; zero,
# however written, is rejected like any non-positive value.
valid_max_bytes=0
if [[ "$HOTSHOT_LOG_MAX_BYTES" =~ ^[0-9]+$ ]]; then
    HOTSHOT_LOG_MAX_BYTES="$((10#$HOTSHOT_LOG_MAX_BYTES))"
    [ "$HOTSHOT_LOG_MAX_BYTES" -gt 0 ] && valid_max_bytes=1
fi
if [ "$valid_max_bytes" -ne 1 ]; then
    invalid_max_bytes="$HOTSHOT_LOG_MAX_BYTES"
    HOTSHOT_LOG_MAX_BYTES=65536
    log_event WARN config.invalid_log_max_bytes \
        "HOTSHOT_LOG_MAX_BYTES='$invalid_max_bytes' is not a positive integer; using 65536"
fi

# --- version and self-update (#542) -------------------------------------------
# These commands run from a terminal on purpose, unlike the documented
# primary launch mode (a hotkey with no terminal), so they print straight to
# stdout/stderr where the user is looking: they use neither die() (whose
# desktop notification and capture-log mirror exist for hotkey launches)
# nor log_event, and the capture path below never calls into them —
# pressing the hotkey contacts no network and waits for no update.
update_fail() { # $@ = message; exits 1
    echo "hotshot: $*" >&2
    exit 1
}

# Compare two release versions (X.Y.Z, the shape is_release_version
# accepts) field by field (#542): echoes "<", "=" or ">" rather than an
# exit code, which cannot carry all three states. Three fields exactly,
# the shape contract/version-fixtures.json pins for every port — the
# macOS app's ReleaseVersion compares the same three.
version_cmp() { # $1, $2 = versions like 0.3.1
    local -a a b
    local i va vb
    IFS=. read -r -a a <<<"$1"
    IFS=. read -r -a b <<<"$2"
    for ((i = 0; i < 3; i++)); do
        va="${a[i]:-0}"
        vb="${b[i]:-0}"
        if [ "$va" -lt "$vb" ]; then
            printf '<'
            return
        fi
        if [ "$va" -gt "$vb" ]; then
            printf '>'
            return
        fi
    done
    printf '='
}

# True when $1 is a plain three-field release version (X.Y.Z), the only
# shape the update commands compare and stamp — the same contract every
# port's updater enforces (contract/version-fixtures.json); "dev",
# two-field and four-field numbers, prerelease suffixes and anything else
# are not.
is_release_version() {
    [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

# The release version (X.Y.Z, no "v") a latest-release tag names, nothing
# when the tag is not exactly vX.Y.Z — the strict shape every port's
# updater accepts (contract/version-fixtures.json), so one odd tag cannot
# update two platforms and fail on the third. A separate function so the
# tag rule is testable without the network.
release_version_from_tag() { # $1 = tag_name from the releases API
    local ver
    case "$1" in
        v*) ver="${1#v}" ;;
        *) return 1 ;;
    esac
    is_release_version "$ver" || return 1
    printf '%s' "$ver"
}

# Endpoints for the version commands (#542): this project's own releases,
# over HTTPS, carrying nothing about the user — an anonymous GET with no
# query string. The archive tarball is the "Source (tar.gz)" asset of the
# release the API names. HOTSHOT_UPDATE_TIMEOUT bounds every request so a
# blocked network cannot hang the terminal.
HOTSHOT_RELEASE_API="https://api.github.com/repos/hivecommons/hotshot/releases/latest"
HOTSHOT_RELEASE_TARBALL="https://github.com/hivecommons/hotshot/archive/refs/tags"
HOTSHOT_UPDATE_TIMEOUT="${HOTSHOT_UPDATE_TIMEOUT:-5}"

# Scratch directory of a running --update; a script-level (not function
# local) variable because the EXIT trap that removes it fires after the
# function has returned.
UPDATE_TMP=""

# Fetch $1 over HTTPS with a short timeout, echoing the body, using whichever
# of curl/wget is installed. Fails when neither is installed or the request
# does not succeed (the callers say which, with their own messages).
fetch_https() { # $1 = url
    if have curl; then
        curl -fsSL --max-time "$HOTSHOT_UPDATE_TIMEOUT" "$1"
    elif have wget; then
        wget -q -t 1 -T "$HOTSHOT_UPDATE_TIMEOUT" -O - "$1"
    fi
}

# Echo the newest published release's version (X.Y.Z, no "v"), nothing on
# failure. The API's JSON is parsed without jq: jq is an optional dependency
# CLI detection already refuses to require.
latest_release_version() {
    local body tag
    body="$(fetch_https "$HOTSHOT_RELEASE_API")" || return 1
    tag="$(printf '%s\n' "$body" | tr -d '\r' | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    [ -n "$tag" ] || return 1
    release_version_from_tag "$tag" || return 1
}

# `hotshot-capture --check-update`: say whether a newer release is published.
# Looks only when run, one short request, sends nothing about the user.
cmd_check_update() {
    local latest
    have curl || have wget || update_fail "cannot check for updates — install 'curl' or 'wget'"
    latest="$(latest_release_version)" ||
        update_fail "could not read the latest release from $HOTSHOT_RELEASE_API"
    if [ "$HOTSHOT_VERSION" = "dev" ]; then
        echo "hotshot dev (development copy); latest release: $latest"
        return 0
    fi
    case "$(version_cmp "$HOTSHOT_VERSION" "$latest")" in
        "<") echo "hotshot $HOTSHOT_VERSION -> $latest is available; run 'hotshot-capture --update' to install it" ;;
        "=") echo "hotshot $HOTSHOT_VERSION (up to date)" ;;
        *) echo "hotshot $HOTSHOT_VERSION is newer than the latest release ($latest) — not updating" ;;
    esac
}

# `hotshot-capture --update`: replace this script in place with the newest
# release when it is newer, and do nothing when it is not. A development
# copy (no recorded version), or one ahead of the latest release, is never
# moved backwards. The download is HTTPS from this project's own releases
# only, the installed path (and so the --prefix install.sh used) is kept,
# and no sudo is ever run: the script only ever writes the file it is.
cmd_update() {
    local self latest tgz new staged got backup beside
    if [ "$HOTSHOT_VERSION" = "dev" ]; then
        echo "hotshot dev (development copy) — not updating; install a release with linux/install.sh"
        return 0
    fi
    have curl || have wget || update_fail "cannot update — install 'curl' or 'wget'"
    latest="$(latest_release_version)" ||
        update_fail "could not read the latest release from $HOTSHOT_RELEASE_API"
    case "$(version_cmp "$HOTSHOT_VERSION" "$latest")" in
        "<") : ;;
        "=") echo "hotshot $HOTSHOT_VERSION — already up to date"; return 0 ;;
        *) echo "hotshot $HOTSHOT_VERSION is newer than the latest release ($latest) — not updating"; return 0 ;;
    esac
    # The copy being updated is the one this process runs from; resolve it to
    # an absolute path so a relative invocation still updates the right file.
    # (A vanished directory leaves an unwritable path, which the next line
    # reports.)
    self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
    [ -w "$self" ] || update_fail "cannot write $self — check its permissions (the updater never uses sudo)"
    UPDATE_TMP="$(mktemp -d)" || update_fail "cannot create a temporary directory"
    trap 'rm -rf "$UPDATE_TMP"' EXIT
    tgz="$UPDATE_TMP/release.tar.gz"
    fetch_https "$HOTSHOT_RELEASE_TARBALL/v$latest.tar.gz" >"$tgz" ||
        update_fail "could not download v$latest from $HOTSHOT_RELEASE_TARBALL/v$latest.tar.gz"
    tar -xzf "$tgz" -C "$UPDATE_TMP" || update_fail "could not unpack the v$latest release tarball"
    # GitHub names the archive root directory after the release; the glob
    # accepts whatever it is. A tarball without the script (or one holding
    # several roots) matches no single file.
    local matches=()
    matches=("$UPDATE_TMP"/*/linux/hotshot-capture.sh)
    if [ "${#matches[@]}" -ne 1 ] || [ ! -f "${matches[0]}" ]; then
        update_fail "the v$latest release tarball has no linux/hotshot-capture.sh"
    fi
    new="${matches[0]}"
    # Stamp the target release into the staged copy — the same placeholder
    # rewrite linux/install.sh performs — and check it before anything
    # touches the installed script: it must parse, run, and report exactly
    # the release that was asked for.
    staged="$UPDATE_TMP/hotshot-capture.new"
    sed "s/^HOTSHOT_VERSION=\"dev\"\$/HOTSHOT_VERSION=\"$latest\"/" "$new" >"$staged" ||
        update_fail "could not stage the v$latest script in the temporary directory"
    bash -n "$staged" || update_fail "the downloaded v$latest script does not parse"
    got="$(bash "$staged" --version)" || update_fail "the downloaded v$latest script does not run"
    [ "$got" = "hotshot $latest" ] || update_fail "the downloaded script is not v$latest (it reported '$got')"
    # The old script stays in place until the new one has been checked, and
    # is put back if the check of the installed copy fails.
    backup="$UPDATE_TMP/hotshot-capture.old"
    cp "$self" "$backup" || update_fail "could not back up $self"
    # Replace by rename, never by writing over the installed file: the new
    # bytes go to a temporary name in the same directory as $self, and mv —
    # a rename within one directory, which the filesystem applies atomically
    # — puts them in place. A kill, power loss or full disk during the
    # replacement therefore leaves either the previous script or the
    # complete new one at the install path, never a partial script; the
    # installed file itself is not touched until the rename, so a failed
    # install needs no restore (#554). The temporary name is removed again
    # on every failure path.
    beside="$(dirname "$self")/.hotshot-capture.new.$$"
    if ! install -m 755 "$staged" "$beside"; then
        rm -f "$beside"
        update_fail "could not stage the v$latest script beside $self — the previous copy is still in place"
    fi
    if ! mv -f "$beside" "$self"; then
        rm -f "$beside"
        update_fail "could not install the v$latest script over $self — the previous copy is still in place"
    fi
    if ! got="$(bash "$self" --version)" || [ "$got" != "hotshot $latest" ]; then
        cp "$backup" "$self"
        update_fail "the installed v$latest script did not verify — the previous copy was put back"
    fi
    echo "Updated: $self (hotshot $HOTSHOT_VERSION -> $latest)"
}

# --- argument parsing (after the helpers so a bad option is mirrored) --------
while [ $# -gt 0 ]; do
    case "$1" in
        --region) MODE="region" ;;
        --full) MODE="full" ;;
        --no-type) DO_TYPE=0 ;;
        --version)
            echo "hotshot $HOTSHOT_VERSION"
            exit 0
            ;;
        --check-update)
            cmd_check_update
            exit 0
            ;;
        --update)
            cmd_update
            exit 0
            ;;
        --dir)
            shift
            SHOT_DIR="${1:?--dir requires a directory argument}"
            ;;
        -h | --help)
            awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"
            exit 0
            ;;
        *)
            # Same shape as die (hotshot: prefix, stderr, mirrored to the
            # local log) but keeps the historical exit code 2.
            msg="hotshot: unknown option '$1' (try --help)"
            echo "$msg" >&2
            append_log "$msg"
            exit 2
            ;;
    esac
    shift
done

# --- session type -----------------------------------------------------------
if [ -n "${WAYLAND_DISPLAY:-}" ] || [ "${XDG_SESSION_TYPE:-}" = "wayland" ]; then
    SESSION="wayland"
elif [ -n "${DISPLAY:-}" ]; then
    SESSION="x11"
else
    die "no graphical session detected (neither WAYLAND_DISPLAY nor DISPLAY is set)"
fi

# --- 0. remember the focused terminal BEFORE the capture overlay ------------
# Wayland has no portable "active window" query; sway and hyprland expose the
# focused window's pid over their IPC. Echoes nothing on other compositors.
wayland_focused_pid() {
    local pid=""
    if [ -n "${SWAYSOCK:-}" ] && have swaymsg && have jq; then
        pid="$(swaymsg -t get_tree 2>/dev/null | jq -r '.. | select(.focused? == true) | .pid' | head -n1)"
    elif [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && have hyprctl && have jq; then
        pid="$(hyprctl activewindow -j 2>/dev/null | jq -r '.pid')"
    fi
    [ "$pid" = "null" ] && pid=""
    printf '%s' "$pid"
}

FOCUS_WIN=""
FOCUS_PID=""
if [ "$SESSION" = "x11" ]; then
    if have xdotool; then
        FOCUS_WIN="$(xdotool getactivewindow 2>/dev/null || true)"
        [ -n "$FOCUS_WIN" ] && FOCUS_PID="$(xdotool getwindowpid "$FOCUS_WIN" 2>/dev/null || true)"
    fi
else
    FOCUS_PID="$(wayland_focused_pid)"
fi

# --- 1. capture --------------------------------------------------------------
# Millisecond timestamp plus a -N suffix when the name is already taken, so two
# captures in the same instant never overwrite each other (parity with the
# macOS app and the Windows port). The name is reserved by atomically creating
# an empty file (noclobber), so concurrent invocations cannot pick the same one.
# The capture tool must therefore overwrite that empty file: maim and grim
# truncate on open, but scrot >= 1.0 refuses to overwrite by default and would
# silently write <name>_000.png instead, so it is always passed -o/--overwrite.
unique_shot_path() { # $1 = directory, $2 = timestamp; echoes a path it just reserved
    local base="$1/hotshot-$2" path n=1
    path="$base.png"
    while ! (set -o noclobber; : >"$path") 2>/dev/null; do
        [ -e "$path" ] || return 1
        path="$base-$n.png"
        n=$((n + 1))
    done
    printf '%s' "$path"
}

# %3N is a GNU date extension. busybox date (Alpine/postmarketOS build it
# without FEATURE_DATE_NANO) plus musl strftime stop at the unknown %N and
# yield "YYYYMMDD-HHMMSS-", so accept the result only when it is complete and
# otherwise add the milliseconds ourselves ("000" when bash has no
# $EPOCHREALTIME, i.e. bash < 5).
shot_timestamp() {
    local ts frac
    ts="$(date +%Y%m%d-%H%M%S-%3N)"
    case "$ts" in
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9])
            printf '%s' "$ts"
            return
            ;;
    esac
    frac="${EPOCHREALTIME-}"
    frac="${frac#*[.,]}"
    case "$frac" in
        [0-9][0-9][0-9]*) frac="${frac:0:3}" ;;
        *) frac=000 ;;
    esac
    printf '%s-%s' "$(date +%Y%m%d-%H%M%S)" "$frac"
}

SHOT_DIR="$(normalize_shot_dir "$SHOT_DIR")"
mkdir -p "$SHOT_DIR" || die "cannot create screenshot directory $(redact "$SHOT_DIR")"
SHOT_PATH="$(unique_shot_path "$SHOT_DIR" "$(shot_timestamp)")" ||
    die "cannot reserve a screenshot file in $(redact "$SHOT_DIR")"
# Drop the empty reservation if the capture fails or is cancelled.
trap '[ -s "$SHOT_PATH" ] || rm -f "$SHOT_PATH"' EXIT

if [ "$SESSION" = "x11" ]; then
    if have maim; then
        if [ "$MODE" = "region" ]; then
            maim -s -u "$SHOT_PATH" || die "capture cancelled or maim failed"
        else
            maim -u "$SHOT_PATH" || die "maim failed"
        fi
    elif have scrot; then
        if [ "$MODE" = "region" ]; then
            scrot -o -s "$SHOT_PATH" || die "capture cancelled or scrot failed"
        else
            scrot -o "$SHOT_PATH" || die "scrot failed"
        fi
    else
        die "no capture tool found — install 'maim' (recommended) or 'scrot'"
    fi
else
    have grim || die "no capture tool found — install 'grim' (and 'slurp' for region select)"
    if [ "$MODE" = "region" ]; then
        have slurp || die "region capture on Wayland needs 'slurp' — install it or use --full"
        GEOM="$(slurp)" || die "capture cancelled"
        grim -g "$GEOM" "$SHOT_PATH" || die "grim failed"
    else
        grim "$SHOT_PATH" || die "grim failed"
    fi
fi
[ -s "$SHOT_PATH" ] || die "screenshot file was not created"

# Encode path bytes rather than locale-dependent characters, preserving only
# URI unreserved characters and path separators. No extra runtime dependency.
file_uri() {
    local LC_ALL=C path="$1" ch i
    printf 'file://'
    for ((i = 0; i < ${#path}; i++)); do
        ch="${path:$i:1}"
        case "$ch" in
            [a-zA-Z0-9/._~-]) printf '%s' "$ch" ;;
            *) printf '%%%02X' "'$ch" ;;
        esac
    done
}

# --- 2. clipboard ------------------------------------------------------------
# X11/Wayland clipboards have a single owner, and xclip/wl-copy serve one
# target each. If copyq is running we can mirror macOS exactly (one clipboard
# entry carrying image/png + text path + file URI); otherwise the image wins
# and the typed injection delivers the path.
if have copyq && copyq size >/dev/null 2>&1; then
    URI="$(file_uri "$SHOT_PATH")"
    if ! copyq copy image/png - text/plain "$SHOT_PATH" text/uri-list "${URI}"$'\r\n' <"$SHOT_PATH" >/dev/null 2>&1; then
        copyq copy image/png - <"$SHOT_PATH" >/dev/null 2>&1 ||
            log_event WARN clipboard.copyq_failed
    fi
elif [ "$SESSION" = "x11" ]; then
    if have xclip; then
        xclip -selection clipboard -t image/png -i "$SHOT_PATH" ||
            log_event WARN clipboard.xclip_failed
    else
        log_event WARN clipboard.tool_missing "install 'xclip' to get the screenshot on the clipboard"
    fi
else
    if have wl-copy; then
        wl-copy --type image/png <"$SHOT_PATH" ||
            log_event WARN clipboard.wl_copy_failed
    else
        log_event WARN clipboard.tool_missing "install 'wl-clipboard' to get the screenshot on the clipboard"
    fi
fi

# --- 3. CLI detection --------------------------------------------------------
# Walk /proc descendants of the focused terminal's PID and classify the AI
# CLI, mirroring the macOS `ps -t <tty>` inspection.
descendants() { # $1 = root pid
    local queue=("$1") pid kids k warned=0
    while [ "${#queue[@]}" -gt 0 ]; do
        pid="${queue[0]}"
        queue=("${queue[@]:1}")
        echo "$pid"
        # The children files exist only with CONFIG_PROC_CHILDREN=y; when they
        # are absent (cat fails, unlike an empty file) use the fallback.
        if ! kids="$(cat "/proc/$pid/task/"*/children 2>/dev/null)"; then
            if ! kids="$(children_fallback "$pid")"; then
                if [ "$warned" = 0 ]; then
                    log_event WARN cli.detection_unavailable "no usable process-tree source; CLI detection may be wrong"
                    warned=1
                fi
                kids=""
            fi
        fi
        for k in $kids; do queue+=("$k"); done
    done
}

# Child pids of $1 without /proc/*/children: pgrep, else one pass over
# /proc/[0-9]*/stat (ppid is field 4, counted after the last ")" in comm).
# Returns non-zero only when neither source is usable.
children_fallback() { # $1 = pid
    local target="$1" rc f stat rest fields ok=1
    if have pgrep; then
        pgrep -P "$target" 2>/dev/null
        rc=$?
        [ "$rc" -lt 2 ] && return 0
    fi
    for f in /proc/[0-9]*/stat; do
        stat="$(cat "$f" 2>/dev/null)" || continue
        ok=0
        rest="${stat##*) }"
        read -r -a fields <<<"$rest"
        [ "${fields[1]:-}" = "$target" ] && { f="${f#/proc/}"; echo "${f%/stat}"; }
    done
    return "$ok"
}

# Contract: contract/ai-cli-targets.json (replayed by the test suite).
# A tree with both claude and a plain-path CLI is a multi-tab terminal server
# whose focused tab is unknown; answer "plain" since every CLI accepts it.
classify_cli() { # $1 = root pid; echoes "claude" | "plain" | "gemini" | "unknown"
    local saw_plain=0 saw_claude=0 saw_gemini=0 pid comm tok leaf base
    while read -r pid; do
        comm="$(cat "/proc/$pid/comm" 2>/dev/null || true)"
        base="${comm##*/}"
        case "$base" in
            claude | claude-code) saw_claude=1 ;;
            copilot | aider | opencode) saw_plain=1 ;;
            gemini) saw_gemini=1 ;;
        esac
        # node/python-wrapped CLIs: compare each argv token's leaf name, so a
        # directory like "claude notes" inside one argument cannot match.
        while IFS= read -r -d '' tok || [ -n "$tok" ]; do
            leaf="${tok##*/}"
            case "$leaf" in
                claude | claude-code) saw_claude=1 ;;
                copilot | aider | opencode) saw_plain=1 ;;
                gemini) saw_gemini=1 ;;
            esac
        done < <(cat "/proc/$pid/cmdline" 2>/dev/null || true)
    done < <(descendants "$1")
    # Two different known CLIs in one tree: the focused tab is unknown, and
    # the plain path is the one form every CLI accepts.
    if [ $((saw_claude + saw_plain + saw_gemini)) -gt 1 ]; then
        echo plain
    elif [ "$saw_claude" = 1 ]; then
        echo claude
    elif [ "$saw_plain" = 1 ]; then
        echo plain
    elif [ "$saw_gemini" = 1 ]; then
        echo gemini
    else
        echo unknown
    fi
}

CLI="unknown"
[ -n "$FOCUS_PID" ] && CLI="$(classify_cli "$FOCUS_PID")"
# Parity with the macOS app's terminal.cli_detected: the detection result
# (and so the path format chosen) leaves a greppable line instead of only a
# transient desktop notification.
log_event INFO terminal.cli_detected "cli=$CLI"

# Backslash-escape the same special characters the macOS app escapes.
shell_escape() {
    local s="$1" out="" ch i
    for ((i = 0; i < ${#s}; i++)); do
        ch="${s:$i:1}"
        case "$ch" in
            ' ' | $'\t' | '!' | '"' | '#' | '$' | '&' | "'" | '(' | ')' | '*' | ',' | ';' | '<' | '>' | '?' | '[' | ']' | '\' | '^' | '`' | '{' | '}' | '|')
                out+='\'
                ;;
        esac
        out+="$ch"
    done
    printf '%s' "$out"
}

# Parity with the macOS app (HotshotCore.containsControlCharacters): typing a
# path containing CR/LF presses Return mid-string in the terminal, so such
# paths must never be injected. Covers C0 controls, DEL, and the Unicode
# line/paragraph separators.
has_control_chars() {
    local ls2028 ps2029
    ls2028="$(printf '\342\200\250')"
    ps2029="$(printf '\342\200\251')"
    case "$1" in
        *[[:cntrl:]]* | *"$ls2028"* | *"$ps2029"*) return 0 ;;
    esac
    return 1
}

# Parity with the macOS app (HotshotCore.containsShellCommandMetacharacters,
# SHELL_COMMAND_METACHARACTERS): the bracketed "[path] " form is typed
# verbatim, so a path containing these characters must not be injected.
has_shell_metachars() {
    case "$1" in
        *['$`;|&<>!']*) return 0 ;;
    esac
    return 1
}

# Parity with the macOS app (HotshotCore.typedScreenshotText) and the Windows
# module (Get-HotshotTypedText): compose the text typed for the shot path for
# the detected CLI kind, echoing nothing when the path must be refused —
# control characters refuse every kind, and the bracketed form types the path
# verbatim, so a shell metacharacter in it must not be injected. All three
# platforms replay contract/typed-text-fixtures.json against their
# implementation of these rules.
typed_text() { # $1 = shot path, $2 = CLI kind; echoes the text, nothing when refused
    if has_control_chars "$1"; then
        return 1
    fi
    case "$2" in
        plain) printf '%s ' "$(shell_escape "$1")" ;;
        gemini) printf '@%s ' "$(shell_escape "$1")" ;;
        *)
            if has_shell_metachars "$1"; then
                return 1
            fi
            printf '[%s] ' "$1" ;;
    esac
}

# --- 3. injection safety checks (control chars before shell metachars) --------
if [ "$DO_TYPE" = 1 ] && has_control_chars "$SHOT_PATH"; then
    log_event WARN injection.control_chars_refused "screenshot saved"
    DO_TYPE=0
fi

TEXT="$(typed_text "$SHOT_PATH" "$CLI")"
if [ -z "$TEXT" ] && [ "$DO_TYPE" = 1 ]; then
    # typed_text refused the path. A control-character refusal was logged
    # above and already cleared DO_TYPE, so reaching here with typing still
    # enabled is the bracketed form's shell-metacharacter refusal.
    log_event WARN injection.shell_metachars_refused "screenshot saved and on the clipboard"
    DO_TYPE=0
fi

# --- 4. typed injection ------------------------------------------------------
# ydotool >= 1.0.4 escape-processes typed command-line strings by default and
# drops BOTH the backslash and the character after it for every escape it does
# not know (only \n, \t, \x.. and \\ survive), so the shell-escaped path typed
# for plain-path CLIs loses its "\<special>" pairs and the CLI receives a path
# that does not exist (#466). `--escape=0` disables the processing, but older
# releases do not take the option: v0.1.8 (boost::program_options) exits 2
# without typing anything, v1.0.0-v1.0.3 only warn. Ask the installed
# ydotool's own help, so the flag is passed only where it exists.
ydotool_supports_escape_flag() { # success when the installed ydotool takes --escape=0
    ydotool type --help 2>/dev/null | grep -q -- '--escape'
}

if [ "$DO_TYPE" = 1 ]; then
    # Parity with the macOS app's injection.ctrl_v: confirms an attempt was
    # made, so a following focus_lost / tool_missing / tool-failed warning is
    # distinguishable from "nothing was attempted".
    log_event INFO injection.typed
    if [ "$SESSION" = "x11" ]; then
        if have xdotool; then
            # Never type into whatever window happens to be focused when the
            # saved terminal cannot be brought back (closed, WM refused, focus
            # stolen); the screenshot is already saved and on the clipboard.
            if [ -n "$FOCUS_WIN" ] && { ! xdotool windowactivate --sync "$FOCUS_WIN" 2>/dev/null ||
                [ "$(xdotool getactivewindow 2>/dev/null)" != "$FOCUS_WIN" ]; }; then
                log_event WARN injection.focus_lost "screenshot saved and on the clipboard"
            else
                xdotool type --delay 15 -- "$TEXT" ||
                    log_event WARN injection.xdotool_failed
            fi
        else
            log_event WARN injection.tool_missing "install 'xdotool' for typed injection; path=$(redact "$SHOT_PATH")"
        fi
    else
        # The compositor normally returns focus to the previously focused
        # window when the slurp overlay closes. Where the IPC exists
        # (sway/hyprland) confirm that before typing: never type into a window
        # that took focus during the selection. Without IPC there is nothing
        # to compare against, so type into whatever is focused now.
        if [ -n "$FOCUS_PID" ] && [ "$(wayland_focused_pid)" != "$FOCUS_PID" ]; then
            log_event WARN injection.focus_lost "screenshot saved and on the clipboard"
        elif have wtype; then
            wtype -d 15 -- "$TEXT" ||
                log_event WARN injection.wtype_failed
        elif have ydotool; then
            ydoargs=(type --key-delay 15)
            ydotool_supports_escape_flag && ydoargs+=(--escape=0)
            ydotool "${ydoargs[@]}" -- "$TEXT" ||
                log_event WARN injection.ydotool_failed "is ydotoold running?"
        else
            log_event WARN injection.tool_missing "install 'wtype' (or 'ydotool') for typed injection; path=$(redact "$SHOT_PATH")"
        fi
    fi
fi

if [ "$RUN_WARNED" = 1 ]; then
    have notify-send && notify-send "hotshot" "Screenshot saved, but typing or the clipboard failed (CLI: $CLI); see the hotshot log"
else
    have notify-send && notify-send "hotshot" "Screenshot captured (CLI: $CLI)"
fi
echo "$SHOT_PATH"
