#!/usr/bin/env bash
set -euo pipefail

# ship status: one line for this mini, its mode and the build Bitview runs
# (and the one installed, when a restart is pending), workloads, tunnels,
# sync, and disk. With --check, print nothing and exit 0 only when it
# serves: every workload runs, every tunnel is connected, and Bitview is at
# Bitcoin Core's tip. fleet update waits for that, as long as Bitview takes,
# but not for a workload that crashed since this Mac started, with nothing to
# start it again: that exits 2. Every workload running and every tunnel
# connected, but Bitview some blocks short of the tip, as while it catches up
# or recomputes, exits 3: its tunnels serve, if not yet the newest blocks.

SERVER_DIR="$(cd "$(dirname "$0")" && pwd)"
export PATH="$HOME/.cargo/bin:$HOME/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

case "$#:${1:-}" in
    0:) check=0 ;;
    1:--check) check=1 ;;
    *)
        echo "Usage: $0 [--check]" >&2
        exit 1
        ;;
esac

source "$SERVER_DIR/crate.sh"

# Each workload as workloads.sh runs it; gone, those no loop will start again.
workloads=0
down=''
gone=''
for name in bitcoind bitviewd tunnels; do
    status=0
    "$SERVER_DIR/workloads.sh" pid "$name" >/dev/null || status=$?
    case "$status" in
        0) workloads=$((workloads + 1)) ;;
        2)
            down="$down $name"
            # (The tunnels start again after a crash: they stay down only
            # with Bitview's loop, whose own crash says so.)
            [ "$name" = tunnels ] || gone="$gone $name"
            ;;
        *) down="$down $name" ;;
    esac
done

# The tunnels fleet gave this mini, and how many of them are ready.
state="$("$SERVER_DIR/tunnels.sh" state)"
names="$(sed -n 's/^tokens //p' <<< "$state")"
ready="$(grep -c ' ready$' <<< "$state" || true)"

behind="$(curl -s -m 5 http://127.0.0.1:3110/api/server/sync | jq -r '.blocks_behind // empty' 2>/dev/null || true)"

# The last week's failing exits, and the last one.
crashes="$(awk -v since="$(date -v-7d +%Y-%m-%dT%H:%M:%S)" '$1 >= since' "$CRASH_LOG" 2>/dev/null || true)"

if [ "$check" -eq 1 ]; then
    if [ "$workloads" -eq 3 ] && [ "$ready" -eq "$(wc -w <<< "$names")" ]; then
        [ "${behind:-1}" != 0 ] || exit 0
        # A count of blocks, not a Bitview that does not answer, whose tunnels
        # would only serve errors.
        if [ "$behind" -gt 0 ] 2>/dev/null; then
            exit 3
        fi
    fi
    # A crashed workload's supervisor ends, and it stays down until ship start.
    booted="$(date -r "$(sysctl -n kern.boottime | sed -E 's/^[{] sec = ([0-9]+),.*/\1/')" +%Y-%m-%dT%H:%M:%S)"
    for name in $gone; do
        if awk -v since="$booted" -v name="$name" '$1 >= since && $2 == name { found = 1 } END { exit !found }' \
            "$CRASH_LOG" 2>/dev/null; then
            exit 2
        fi
    done
    exit 1
fi

mode="$(built_mode)"
mode="${mode:-$(bitview_mode)}"
# Bitview's build: while it runs, the one its start recorded, which fleet's
# roles and swaps read too, and the one installed when that differs, as from
# ship fetch until ship apply restarts it.
short() {
    awk '$1 == "bitviewd" { sub(/:$/, ""); v = $2; if ($3 ~ /#/) { c = $3; sub(/.*#/, "", c); sub(/\).*/, "", c); v = v "#" substr(c, 1, 8) } print v; exit }'
}
installed="$(installed_build bitviewd | short || true)"
running=''
case " $down " in *" bitviewd "*) ;; *) running="$(short 2>/dev/null < "$RUNNING_DIR/bitviewd" || true)" ;; esac
version="${running:-$installed}"
if [ -n "$running" ] && [ "$running" != "$installed" ]; then
    version="running $running, installed ${installed:-none} (restart pending)"
fi
crashed=''
if [ -n "$crashes" ]; then
    crashed="$(awk 'END { sub(/T/, " ", $1); print NR " this week, last " $2 " at " substr($1, 6, 11) ", status " $NF }' <<< "$crashes")"
fi
# A macOS update ship fetch downloaded, which fleet update installs.
macos="$(sw_vers -productVersion)"
waiting="$(cat "$HOME/.config/dots/macos-downloaded" 2>/dev/null || true)"
[ "$waiting" != "$macos" ] || waiting=''
# Bitcoin Core's installed version, as `bitcoind --version` names it: v32.1.0.
core="$(bitcoind --version 2>/dev/null | awk 'NR == 1 { for (i = 1; i <= NF; i++) if ($i ~ /^v[0-9]/) { print $i; exit } }')"
printf '%s %s, workloads %s/3%s%s, tunnels %s %s/%s ready, %s behind, %s free, macOS %s%s, Core %s, Rex %s, dots %s\n' \
    "${mode:-no mode}" "${version:-}" "$workloads" "${down:+ (down:$down)}" "${crashed:+, crashes $crashed}" \
    "${names:-none}" "$ready" "$(wc -w <<< "$names" | tr -d ' ')" \
    "${behind:-?}" "$(df -h /Volumes/External 2>/dev/null | awk 'NR == 2 { print $4 }')" \
    "$macos" "${waiting:+ ($waiting downloaded)}" "${core:-none}" \
    "$(rex --autostart=false server status 2>/dev/null | awk '$1 == "version:" { print $2; exit }')" \
    "$(git -C "$SERVER_DIR/.." log -1 --format=%h)"
