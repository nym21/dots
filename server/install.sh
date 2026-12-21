#!/usr/bin/env bash

set -euo pipefail

# Run this mini in MODE, or in the mode it has: install Bitview in it, restart
# a workload whose build installed differs from the one it runs, and start
# whatever is not running. A run with nothing new leaves a running mini alone.
# Given VERSION, it pins it; without, it takes the newest, or the mode's pin.
# By hand only (a new mini's setup): a release, which takes the mini out of
# prod first, as no mini builds beside a serving Bitview, uses --build or
# --binary instead. The first run asks for sudo, to have them start at boot.
# The tunnels restart too when they run an older cloudflared than the one
# installed, or tunnels.sh as it was before it changed, and the whole node when Bitcoin Core runs an older binary than the
# one Homebrew installed, so its upgrades take effect in fleet's order rather
# than at the next reboot.
#
# With --build REV PROFILE TOOLCHAIN, it only builds bitviewd here from commit
# REV and installs it (crate.sh's build_binary); with --binary FILE REV, it only
# installs FILE, built from commit REV on an identical mini (install_binary).
# With --restart, it only restarts and starts, as ship apply does after an
# update or a release's install of a new binary; with --pending, it only
# prints what --restart would restart, which fleet reads to know whether the
# mini's tunnels go down.

SERVER_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    echo "Usage: $0 [release | prod | next | BRANCH | local [VERSION]]" >&2
    echo "       $0 --build REV PROFILE TOOLCHAIN | --binary FILE REV | --restart | --pending" >&2
    exit 1
}

source "$SERVER_DIR/crate.sh"
# with_lent (shared/lent.sh) passes a lent password on standard input, after a last --stdinpass.
stdinpass=''
if [ "$#" -gt 0 ] && [ "${!#}" = --stdinpass ]; then
    stdinpass=--stdinpass
    set -- "${@:1:$#-1}"
fi
# shellcheck source=shared/lent.sh
source "$SERVER_DIR/../shared/lent.sh" ${stdinpass:+"$stdinpass"}

step=all
case "${1:-}" in
    --build)
        [ "$#" -eq 4 ] || usage
        build_binary "$2" "$3" "$4"
        exit
        ;;
    --binary)
        [ "$#" -eq 3 ] || usage
        install_binary "$2" "$3"
        exit
        ;;
    --restart | --pending)
        step="${1#--}"
        shift
        ;;
esac
[ "$#" -le 2 ] || usage
[ "$step" = all ] || [ "$#" -eq 0 ] || usage

if [ "$step" = all ]; then
    if [ "$#" -gt 0 ]; then
        mode="$1" pin="${2:-}"
    elif [ -r "$MODE_FILE" ]; then
        read -r mode pin _ < "$MODE_FILE" || true
    else
        mode="$(bitview_mode)" pin=''
    fi
    if [ -z "${mode:-}" ]; then
        echo "This mini has no mode yet; give one: release, prod, next, a branch, or local." >&2
        exit 1
    fi

    rustup update
    [ "$mode" = "$(built_mode)" ] || rm -f "$MODE_FILE"
    install_crate bitviewd "$mode" "$pin"
    mkdir -p "$(dirname "$MODE_FILE")"
    echo "$mode${pin:+ $pin}" > "$MODE_FILE"
    # Bitview runs without it, so a mini's first install gets it here, not stopped by it.
    "$SERVER_DIR/cardbrowser.sh" || true
fi

# Whether CRATE's binary runs, but not the build installed, or in another
# mode: another version, or commit of a branch, which a rebuild of the same one
# keeps; or one unrecorded, started before records were.
stale() {
    "$SERVER_DIR/workloads.sh" pid "$1" >/dev/null && [ "$(build_record "$1")" != "$(cat "$RUNNING_DIR/$1" 2>/dev/null)" ]
}

# Whether NAME, run as PID..., runs from another binary than the one
# installed, as after Homebrew upgraded it: a running process keeps the binary
# it started from.
binary_stale() {
    local name="$1" pid current
    shift
    current="$(readlink -f "$(command -v "$name")")"
    for pid; do
        [ "$(lsof -a -p "$pid" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)" = "$current" ] || return 0
    done
    return 1
}

# Whether PID started before FILE last changed, as a pull does: bash keeps
# running the script it started with.
started_before() {
    [ "$(stat -f %m "$1")" -gt \
        "$(LC_ALL=C date -j -f '%a %b %d %T %Y' "$(LC_ALL=C ps -o lstart= -p "$2" | xargs)" +%s)" ]
}

# Bitview's stop takes its tunnels down first, and they come back once it
# answers again (tunnels.sh).
restart=''
if stale bitviewd; then
    restart="$restart bitviewd"
fi
# Only the tunnels run cloudflared on a mini.
# shellcheck disable=SC2046
if tunnels="$("$SERVER_DIR/workloads.sh" pid tunnels)" &&
    { binary_stale cloudflared $(pgrep -x cloudflared) || started_before "$SERVER_DIR/tunnels.sh" "$tunnels"; }; then
    restart="$restart tunnels"
fi
# Everything else needs Bitcoin Core, so it all stops with it.
if bitcoind="$("$SERVER_DIR/workloads.sh" pid bitcoind)" && binary_stale bitcoind "$bitcoind"; then
    restart="$restart bitviewd bitcoind"
fi
if [ "$step" = pending ]; then
    # shellcheck disable=SC2086 # one line, the names apart
    echo $restart
    exit 0
fi

# The Rex server comes back at boot on its own, the workloads with this daemon.
# It is only installed, for the next boot: loading it now would start them
# twice at once. Done before any restart, so nothing is stopped while sudo asks.
BOOT_PLIST=/Library/LaunchDaemons/com.local.workloads.plist
plist="$(mktemp)"
trap 'rm -f "$plist"' EXIT
cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.local.workloads</string>

    <key>UserName</key>
    <string>$(id -un)</string>

    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$HOME</string>
    </dict>

    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$SERVER_DIR/workloads.sh</string>
        <string>boot</string>
    </array>

    <key>StandardOutPath</key>
    <string>$HOME/Library/Logs/workloads-boot.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/workloads-boot.log</string>

    <key>RunAtLoad</key>
    <true/>

    <!-- What it starts at boot runs without resource limits, as under Rex's
         daemon (server/rex.sh says why). -->
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
PLIST
plutil -lint "$plist" >/dev/null
if ! cmp -s "$plist" "$BOOT_PLIST"; then
    echo "Installing com.local.workloads, which starts the workloads at boot..."
    as_root install -o root -g wheel -m 644 "$plist" "$BOOT_PLIST"
    as_root launchctl enable system/com.local.workloads
fi

if [ -n "$restart" ]; then
    # shellcheck disable=SC2086
    "$SERVER_DIR/workloads.sh" stop $restart
fi

"$SERVER_DIR/workloads.sh" start
