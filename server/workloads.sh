#!/usr/bin/env bash

set -euo pipefail

# Start or stop Bitcoin Core, Bitview, and this mini's Cloudflare tunnels.
# Each runs in its own block of the Rex session "server", under the Rex server, whose Full Disk Access reaches the external volume and
# survives Rex updates. A workload that fails is logged, with the end of its
# output, and stays down to be looked at. Meanwhile the tunnels are down, so
# the other servers serve and the hourly fleet health says so (Cloudflare
# alerts only on prod's tunnel, down and healthy again). Only the tunnels start again, 10 seconds later, as each of their
# cloudflareds does on its own. The workloads start again at boot,
# after rex.sh restarts the Rex server, and on ship start. Before bitcoind or
# bitviewd stops, stop takes the tunnels down, their last requests done, and
# the moment one ends, its supervisor tells them (tunnels.sh down). Each stop
# and start is logged in tunnels.log with who asked and why, ship's caller
# (SHIP_WHY), and each exit no stop asked for with its status.
#
#   workloads.sh start            start what is not running, in order
#   workloads.sh stop [NAME...]   stop all, or the NAMEs, cleanly and in order
#   workloads.sh boot             wait for the Rex server and the external
#                                 volume, then run start in its own block
#   workloads.sh pid NAME         the pid of NAME as this script runs it, the
#                                 one definition of "running": exit 0 when it
#                                 runs, 1 when its loop will start it again (the
#                                 tunnels' 10 seconds), 2 when nothing runs it
#   workloads.sh stale NAME       exit 0 when NAME runs a script older than
#                                 its file, as after a pull
#
# NAMEs are bitcoind, bitviewd, and tunnels.

SERVER_DIR="$(cd "$(dirname "$0")" && pwd)"
SESSION=server
export PATH="$HOME/.cargo/bin:$HOME/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

source "$SERVER_DIR/crate.sh"

usage() {
    echo "Usage: $0 start | stop [bitcoind | bitviewd | tunnels]... | boot | pid NAME | stale NAME" >&2
    exit 1
}

rex() {
    command rex --autostart=false "$@"
}

script() {
    case "$1" in
        bitcoind) echo bitcoin.sh ;;
        bitviewd) echo bitview.sh ;;
        tunnels) echo tunnels.sh ;;
        *) usage ;;
    esac
}

# Workload NAME is the child of its loop, which holds an exclusive flock on
# RUNNING_DIR/NAME.loop for as long as it lives (the kernel frees it when the
# loop dies, kill -9 and reboots included) and writes there "LOOP CHILD", its
# own pid and its child's, rewritten in place, as the lock goes with the file.
# A process of the same name that something else started, as a seat's own
# bitviewd on a next mini, is none of its business.
loop_file() {
    echo "$RUNNING_DIR/$1.loop"
}

# Whether NAME's loop lives, holding its lock: a shared one can't be had beside it.
# Shared, so two tests never see each other as the loop; the loop's own take
# waits out a test's instant.
looping() {
    perl -MFcntl=:flock -e 'open(my $f, "<", $ARGV[0]) or exit 1; exit(flock($f, LOCK_SH | LOCK_NB) ? 1 : 0)' \
        "$(loop_file "$1")"
}

# Print NAME's pid, the child of its live loop (0); 1 while its loop lives
# without one, as between a tunnels crash and their restart; 2 when no loop
# runs it.
pid_of() {
    local loop='' child=''
    looping "$1" || return 2
    read -r loop child < "$(loop_file "$1")" || true
    [ -n "$child" ] && [ "$(ps -o ppid= -p "$child" 2>/dev/null | tr -d ' ')" = "$loop" ] || return 1
    echo "$child"
}

# Log in tunnels.log, with what ship's caller said (SHIP_WHY): NAME stop|start:
# WHO AND WHY.
note() {
    "$SERVER_DIR/tunnels.sh" note "$1" "$2:" "${SHIP_WHY:-not through ship: $(ps -o command= -p "$PPID")}" ||
        echo "$1: could not log its $2 in tunnels.log." >&2
}

# Take the tunnels down for server workload $1, run as PID $2, which stops or
# ended: once its tunnels are down, while it still runs. Never for the tunnels
# themselves. Run by stop, not the workload's supervisor, so one started with
# an older workloads.sh is covered too.
tunnels_down() {
    [ "$1" != tunnels ] && [ -n "$2" ] || return 0
    "$SERVER_DIR/tunnels.sh" down "$2" || echo "$1: its tunnels did not confirm they are down; it goes on." >&2
}

# Exit STATUS as words: the signal that ended it, if one did.
exit_text() {
    if [ "$1" -gt 128 ] && [ "$1" -lt 160 ]; then
        echo "signal $(kill -l $(($1 - 128))) (status $1)"
    else
        echo "status $1"
    fi
}

# Log that workload $1 exited with status $2, and keep the end of its output.
crashed() {
    local stamp own
    stamp="$(date +%Y-%m-%dT%H:%M:%S)"
    mkdir -p "$(dirname "$CRASH_LOG")"
    echo "$stamp $1 exited with status $2" >> "$CRASH_LOG"
    own="$(own_log "$1")"
    {
        rex capture -s "$SESSION" -b "$1" 2>/dev/null | tail -n 200 || true
        if [ -n "$own" ] && [ -f "$own" ]; then
            echo "--- The end of $own:"
            tail -n 200 "$own"
        fi
    } > "${CRASH_LOG%.log}-$1-$stamp.log"
}

# The log workload $1 writes itself rather than to its window, if any:
# Bitview's of the day, or Bitcoin Core's debug.log.
own_log() {
    case "$1" in
        bitviewd) find /Volumes/External/bitview/logs -name '????-??-??.txt' 2>/dev/null | sort | tail -1 ;;
        bitcoind) echo /Volumes/External/bitcoin/debug.log ;;
    esac
}

# Keep workload $1's window small, checked every ten minutes while its loop,
# this process's parent, lives: once it holds over half a megabyte, clear it
# and print its last 1000 lines back, colors and all, its output being the
# window's. The Rex app loads a window's whole scrollback, and Rex keeps no
# limit of its own yet. A capture fails past a megabyte, and then all of it
# goes. The workload keeps running. The clear runs in a subshell: called from
# this process itself, it ends it.
trim() {
    local window
    while sleep 600 && kill -0 "$PPID" 2>/dev/null; do
        if window="$(rex capture -s "$SESSION" -b "$1" --format=vt 2>/dev/null)"; then
            [ "${#window}" -gt 524288 ] || continue
            (rex block call -s "$SESSION" -b "$1" clear) </dev/null >/dev/null 2>&1 || continue
            tail -n 1000 <<< "$window" || true
        else
            (rex block call -s "$SESSION" -b "$1" clear) </dev/null >/dev/null 2>&1 || true
        fi
    done
}

# Run workload $1 until it exits, logging a failing exit; only the tunnels
# start again, 10 seconds later. TERM, which stop sends, passes on to the
# workload and ends the loop once it has exited, whatever its status. Each
# start of Bitview records the mode and build it runs in RUNNING_DIR.
# Meanwhile its window is kept small. The lock is fd 9 (bash 3.2, the minis'
# own, has no named fds), which no child keeps; a write that fails, as on a
# full disk, ends nothing: the workload runs on, read as restarting.
supervise() {
    local name="$1" command pid='' status stopping=0 trimmer file
    command="$SERVER_DIR/$(script "$name")"
    file="$(loop_file "$name")"
    mkdir -p "$RUNNING_DIR"
    exec 9>>"$file"
    lockf -s -t 5 9 || { echo "$name: another loop runs it." >&2; exit 1; }
    echo "$$" > "$file" || true
    "$SERVER_DIR/workloads.sh" trim "$name" 9>&- &
    trimmer=$!
    trap 'kill "$trimmer" 2>/dev/null || true' EXIT
    trap 'stopping=1; kill -TERM "$pid" 2>/dev/null || true' TERM INT HUP
    while :; do
        if [ "$name" = bitviewd ]; then
            build_record bitviewd > "$RUNNING_DIR/bitviewd" || true
        fi
        "$command" 9>&- &
        pid=$!
        # A stop before the line above had no pid to pass on.
        [ "$stopping" -eq 0 ] || kill -TERM "$pid" 2>/dev/null || true
        echo "$$ $pid" > "$file" || echo "$name: could not record its pid in $file." >&2
        status=0
        wait "$pid" || status=$?
        # A trapped signal returns wait early; wait for the exit itself.
        while kill -0 "$pid" 2>/dev/null; do
            status=0
            wait "$pid" || status=$?
        done
        # The tunnels go down at once, not at their next look, so none routes
        # to a server that has ended.
        echo "$$" > "$file" || true
        tunnels_down "$name" "$pid"
        if [ "$stopping" -eq 0 ]; then
            "$SERVER_DIR/tunnels.sh" note "$name" exited: "$(exit_text "$status")" || true
        fi
        if [ "$stopping" -eq 1 ] || [ "$status" -eq 0 ]; then
            exit "$status"
        fi
        # A crash that cannot be logged, as on a full disk, still restarts the
        # tunnels: they come back once there is room again.
        crashed "$name" "$status" || echo "$name: its exit could not be logged; see above." >&2
        if [ "$name" != tunnels ]; then
            echo "$name exited with status $status, logged in $CRASH_LOG; it stays down until ship start."
            exit "$status"
        fi
        echo "$name exited with status $status; restarting in 10 seconds."
        sleep 10 &
        wait $! || true
        [ "$stopping" -eq 0 ] || exit 0
    done
}

session_exists() {
    rex ls --json | jq -e --arg session "$SESSION" \
        '.sessions[] | select(.label == $session)' >/dev/null
}

# Run COMMAND in the block LABEL, in a window named LABEL too, which the Rex
# app lists, replacing every one a previous run left with its last output, by
# ID: closing by label fails once two share it, and each run would add one.
run_block() {
    local label="$1" block window
    shift
    if session_exists; then
        for block in $(rex block ls -s "$SESSION" --json |
            jq -r --arg label "$label" '.blocks[] | select(.label == $label) | .block_id'); do
            rex block close -s "$SESSION" "$block" >/dev/null 2>&1 || true
        done
        window="$(rex run -s "$SESSION" --label "$label" --keep-open --focus=false -c "$HOME" --json \
            -- "$@" 8>&- | jq -r .window_id)"
        rex window rename -s "$SESSION" "$window" "$label" >/dev/null
    else
        block="$(rex new "$SESSION" --window "$label" --keep-open -c "$HOME" --json \
            -- "$@" 8>&- | jq -r '.initial_windows[0].block_ids[0]')"
        rex block rename -s "$SESSION" "$block" "$label" >/dev/null
    fi
}

# Start workload $1 in its block. Unless $2 is "no-check", fail if it exits at
# once.
start_one() {
    local name="$1"
    if looping "$name"; then
        echo "$name: already running"
        return 0
    fi
    echo "$name: starting"
    note "$name" start
    run_block "$name" "$SERVER_DIR/workloads.sh" supervise "$name"
    if [ "${2:-}" != no-check ]; then
        sleep 3
        if ! looping "$name"; then
            echo "$name exited; its block in the Rex session $SESSION shows why." >&2
            exit 1
        fi
    fi
}

# One start at a time: after a Rex restart, its boot starts the workloads while
# ship apply would too, and a second start would replace the first's blocks. A
# later start waits, seconds as none waits on a workload, then finds them
# running. An flock on fd 8, which the kernel frees as its start ends, and
# which no block keeps (run_block). A minute without it fails, loudly.
start() {
    mkdir -p "$RUNNING_DIR"
    exec 8>>"$RUNNING_DIR/start.lock"
    lockf -s -t 60 8 || { echo "Another start has held $RUNNING_DIR/start.lock for a minute." >&2; exit 1; }
    source "$SERVER_DIR/external.sh"
    start_one bitcoind
    # Bitview waits in its block for Bitcoin Core's RPC (bitview.sh), and the
    # tunnels in theirs until Bitview reaches the tip, or report that none runs
    # on this mini, so start returns at once, whenever Core loads.
    start_one bitviewd
    start_one tunnels no-check
}

# Stop workload $1 with TERM, which its loop passes on once, and wait for it to
# shut down cleanly, which can take Bitcoin Core minutes. A timeout fails and
# leaves the mini as it is: the loop ends once the workload has, and nothing
# starts it again but ship start, an update or a reboot.
stop_one() {
    local name="$1" waited=0 loop='' child
    looping "$name" || return 0
    read -r loop _ < "$(loop_file "$name")" || true
    [ -n "$loop" ] || { echo "$name: no loop pid in $(loop_file "$name") to stop." >&2; return 1; }
    echo "$name: stopping"
    note "$name" stop
    # The tunnels go down first, while the server still answers. A stop that
    # ends before its TERM (Ctrl-C while they drain) gives them back.
    child="$(pid_of "$name" || true)"
    # shellcheck disable=SC2064 # child as it is now, a local
    trap "\"\$SERVER_DIR/tunnels.sh\" up '$child'" EXIT
    trap 'exit 130' INT HUP TERM
    tunnels_down "$name" "$child"
    kill -TERM "$loop" 2>/dev/null || true
    trap - EXIT INT HUP TERM
    while looping "$name"; do
        sleep 1
        waited=$((waited + 1))
        if [ "$waited" -ge 1800 ]; then
            echo "$name still runs after 30 minutes; stopping here." >&2
            return 1
        fi
        if [ $((waited % 30)) -eq 0 ]; then
            echo "  still stopping after ${waited}s"
        fi
    done
    echo "  stopped after ${waited}s"
}

# Whether workload $1 started before its script last changed, as a pull does:
# bash keeps running the script it started with.
stale() {
    local pid
    pid="$(pid_of "$1")" || return 1
    [ "$(stat -f %m "$SERVER_DIR/$(script "$1")")" -gt \
        "$(LC_ALL=C date -j -f '%a %b %d %T %Y' "$(LC_ALL=C ps -o lstart= -p "$pid" | xargs)" +%s)" ]
}

stop() {
    local names="${*:-bitcoind bitviewd tunnels}" name
    for name in $names; do
        script "$name" >/dev/null
    done
    # A server's stop takes along tunnels running an older tunnels.sh, which
    # may not take down (tunnels_down) and would serve on in front of it; the
    # next start starts them, as it does the server.
    case " $names " in
        *" tunnels "*) ;;
        *) ! stale tunnels || names="$names tunnels" ;;
    esac
    # The tunnels first, so no traffic reaches a stopping server, Bitcoin Core
    # last.
    for name in tunnels bitviewd bitcoind; do
        case " $names " in
            *" $name "*) stop_one "$name" || exit 1 ;;
        esac
    done
}

# Run by the com.local.workloads daemon at boot and by rex.sh after it
# restarts the Rex server. start runs in a block, under the Rex server, since
# reaching Bitcoin Core needs its access to the external volume.
boot() {
    local waited=0
    # A password fleet lent a job the restart ended before it read it.
    rm -f "$HOME/.config/dots/password"
    until rex ls >/dev/null 2>&1 && (source "$SERVER_DIR/external.sh") 2>/dev/null; do
        if [ "$waited" -ge 600 ]; then
            echo "The Rex server or the external volume is still missing after 10 minutes." >&2
            exit 1
        fi
        sleep 5
        waited=$((waited + 5))
    done
    run_block start env "SHIP_WHY=${SHIP_WHY:-boot}" "$SERVER_DIR/workloads.sh" start
    echo "Started workloads.sh start in the Rex session $SESSION."
}

case "${1:-}" in
    start)
        [ "$#" -eq 1 ] || usage
        start
        ;;
    boot)
        [ "$#" -eq 1 ] || usage
        boot
        ;;
    pid)
        [ "$#" -eq 2 ] || usage
        script "$2" >/dev/null
        pid_of "$2"
        ;;
    stale)
        [ "$#" -eq 2 ] || usage
        script "$2" >/dev/null
        stale "$2"
        ;;
    trim)
        [ "$#" -eq 2 ] || usage
        script "$2" >/dev/null
        trim "$2"
        ;;
    supervise)
        [ "$#" -eq 2 ] || usage
        script "$2" >/dev/null
        supervise "$2"
        ;;
    stop)
        shift
        stop "$@"
        ;;
    *)
        usage
        ;;
esac
