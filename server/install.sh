#!/usr/bin/env bash

set -euo pipefail

# Run this mini in MODE, or in the mode it has: install Bitview in it, restart
# a workload whose build installed differs from the one it runs, and start
# whatever is not running. A run with nothing new leaves a running mini alone.
# Given VERSION, it pins it; without, it takes the newest, or the mode's pin.
# By hand only (a new mini's setup): a release installs the binary it built
# for the mini's CPU instead, as no mini builds beside a serving Bitview. The
# first run asks for sudo, to have them start at boot.
# The tunnels restart too when they run an older cloudflared than the one
# installed, or tunnels.sh as it was before it changed, and the whole node when Bitcoin Core runs an older binary than the
# one Homebrew installed, so its upgrades take effect in fleet's order rather
# than at the next reboot.
#
# With --restart, it only restarts and starts, as ship apply does after an
# update or a release's install of a new binary; with --pending, it only
# prints what --restart would restart, which fleet reads to know whether the
# mini's tunnels go down.

SERVER_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    echo "Usage: $0 [release | prod | next | BRANCH | local [VERSION]]" >&2
    echo "       $0 --restart | --pending" >&2
    exit 1
}

step=all
case "${1:-}" in
    --restart | --pending)
        step="${1#--}"
        shift
        ;;
esac
[ "$#" -le 2 ] || usage
[ "$step" = all ] || [ "$#" -eq 0 ] || usage

source "$SERVER_DIR/crate.sh"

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

# Whether the tunnels workload started before tunnels.sh last changed, as a
# pull does: bash keeps running the script it started with.
script_stale() {
    local pid
    pid="$("$SERVER_DIR/workloads.sh" pid tunnels)" || return 1
    [ "$(stat -f %m "$SERVER_DIR/tunnels.sh")" -gt \
        "$(LC_ALL=C date -j -f '%a %b %d %T %Y' "$(LC_ALL=C ps -o lstart= -p "$pid" | xargs)" +%s)" ]
}

# The tunnels stop before a server restarts, so no traffic reaches it
# meanwhile.
restart=''
if stale bitviewd; then
    restart="$restart tunnels bitviewd"
fi
# Only the tunnels workload runs cloudflared on a mini.
# shellcheck disable=SC2046
if "$SERVER_DIR/workloads.sh" pid tunnels >/dev/null && { binary_stale cloudflared $(pgrep -x cloudflared) || script_stale; }; then
    restart="$restart tunnels"
fi
# Everything else needs Bitcoin Core, so it all stops with it.
if bitcoind="$("$SERVER_DIR/workloads.sh" pid bitcoind)" && binary_stale bitcoind "$bitcoind"; then
    restart="$restart tunnels bitviewd bitcoind"
fi
# TEMPORARY, for the rollout of workloads.sh's locked loop (2026-11-29), with
# its old_loop: a workload run by a loop from before, which never wrote its
# NAME.loop, restarts into one, with what needs it.
for name in tunnels bitviewd bitcoind; do
    if [ ! -e "$RUNNING_DIR/$name.loop" ] && pgrep -qf "server/workloads\.sh supervise $name\$"; then
        case "$name" in
            tunnels) restart="$restart tunnels" ;;
            bitviewd) restart="$restart tunnels bitviewd" ;;
            bitcoind) restart="$restart tunnels bitviewd bitcoind" ;;
        esac
    fi
done
if [ "$step" = pending ]; then
    # shellcheck disable=SC2086 # one line, the names apart
    echo $restart
    exit 0
fi

# Bitview listens on this mini alone; the tailnet reaches it too, as a follower
# copies the recorder's block audits there (fleet's name_recorder). tailscaled
# keeps this across restarts.
/opt/homebrew/bin/tailscale serve --bg --tcp=3110 tcp://127.0.0.1:3110 >/dev/null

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
</dict>
</plist>
PLIST
plutil -lint "$plist" >/dev/null
if ! cmp -s "$plist" "$BOOT_PLIST"; then
    echo "Installing com.local.workloads, which starts the workloads at boot..."
    sudo install -o root -g wheel -m 644 "$plist" "$BOOT_PLIST"
    sudo launchctl enable system/com.local.workloads
fi

if [ -n "$restart" ]; then
    # shellcheck disable=SC2086
    "$SERVER_DIR/workloads.sh" stop $restart
fi

# TEMPORARY, for the rollout of the MCP server into bitviewd (2026-11): delete
# once no mini has ~/.cargo/bin/bitview_mcp. The mcp workload from before is
# stopped through its own supervisor, which then logs no crash, and the binary
# is uninstalled. After the stops above, so no running tunnels.sh, which waits
# for bitview_mcp, takes the tunnels down; a mini running one by hand gets it
# stopped direct.
if [ -e "$HOME/.cargo/bin/bitview_mcp" ]; then
    pkill -TERM -f 'server/workloads\.sh supervise mcp$' || pkill -x bitview_mcp || true
    cargo uninstall bitview_mcp
    rm -f "$RUNNING_DIR/bitview_mcp"
fi

"$SERVER_DIR/workloads.sh" start
