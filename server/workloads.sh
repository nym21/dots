#!/usr/bin/env bash

set -euo pipefail

# Start or stop Bitcoin Core, Bitview, and this mini's Cloudflare tunnels.
# Bitcoin Core and Bitview each run in their own block of the Rex session
# "server", under the Rex server, whose Full Disk Access reaches the external
# volume and survives Rex updates; the tunnels run beside Bitview, in its loop
# and its block, and serve only while it does (tunnels.sh). A stop of Bitview
# takes its tunnels down first, their last requests done, and its end takes
# them down at once. A workload that fails is logged, with the end of its
# output, and stays down to be looked at. Meanwhile the tunnels are down, so
# the other servers serve and the hourly fleet health says so (Cloudflare
# alerts only on prod's tunnel, down and healthy again). Only the tunnels
# start again, 10 seconds later, as each of their cloudflareds does on its
# own. The workloads start again at boot, after rex.sh restarts the Rex
# server, and on ship start. Each stop and start is logged in tunnels.log with
# who asked and why, ship's caller (SHIP_WHY), and each exit no stop asked for
# with its status.
#
#   workloads.sh start            start what is not running, in order
#   workloads.sh stop [NAME...]   stop all, or the NAMEs, cleanly and in order;
#                                 the tunnels stay down until start
#   workloads.sh boot             wait for the Rex server and the external
#                                 volume, then run start in its own block
#   workloads.sh pid NAME         the pid of NAME as this script runs it, the
#                                 one definition of "running": exit 0 when it
#                                 runs, 1 when its loop will start it again (the
#                                 tunnels' 10 seconds), 2 when nothing will
#
# NAMEs are bitcoind, bitviewd, and tunnels.

SERVER_DIR="$(cd "$(dirname "$0")" && pwd)"
SESSION=server
export PATH="$HOME/.cargo/bin:$HOME/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

source "$SERVER_DIR/crate.sh"

usage() {
    echo "Usage: $0 start | stop [bitcoind | bitviewd | tunnels]... | boot | pid NAME" >&2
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
# own pid and its child's, and Bitview's "LOOP CHILD TUNNELS", rewritten in
# place, as the lock goes with the file. A process of the same name that
# something else started, as a seat's own bitviewd on a next mini, is none of
# its business.
loop_file() {
    echo "$RUNNING_DIR/$1.loop"
}

# Present while the tunnels were stopped (stop tunnels): Bitview's loop starts
# them again only once start removes it.
TUNNELS_OFF="$RUNNING_DIR/tunnels.off"

# Whether NAME's loop lives, holding its lock: a shared one can't be had beside it.
# Shared, so two tests never see each other as the loop; the loop's own take
# waits out a test's instant.
looping() {
    perl -MFcntl=:flock -e 'open(my $f, "<", $ARGV[0]) or exit 1; exit(flock($f, LOCK_SH | LOCK_NB) ? 1 : 0)' \
        "$(loop_file "$1")"
}

# Print NAME's pid, the child of its live loop (0); 1 while its loop lives
# without one, as between a tunnels crash and their restart; 2 when nothing
# will run it.
pid_of() {
    local loop='' child=''
    if [ "$1" = tunnels ]; then
        looping bitviewd || return 2
        read -r loop _ child < "$(loop_file bitviewd)" || true
    else
        looping "$1" || return 2
        read -r loop child _ < "$(loop_file "$1")" || true
    fi
    if [ -n "$child" ] && [ "$(ps -o ppid= -p "$child" 2>/dev/null | tr -d ' ')" = "$loop" ]; then
        echo "$child"
        return 0
    fi
    [ "$1" != tunnels ] || [ ! -e "$TUNNELS_OFF" ] || return 2
    return 1
}

# Log in tunnels.log, with what ship's caller said (SHIP_WHY): NAME stop|start:
# WHO AND WHY.
note() {
    "$SERVER_DIR/tunnels.sh" note "$1" "$2:" "${SHIP_WHY:-not through ship: $(ps -o command= -p "$PPID")}" ||
        echo "$1: could not log its $2 in tunnels.log." >&2
}

# Exit STATUS as words: the signal that ended it, if one did.
exit_text() {
    if [ "$1" -gt 128 ] && [ "$1" -lt 160 ]; then
        echo "signal $(kill -l $(($1 - 128))) (status $1)"
    else
        echo "status $1"
    fi
}

# Log that workload $1 exited with status $2, and keep the end of its output,
# in its block, or block $3.
crashed() {
    local stamp own
    stamp="$(date +%Y-%m-%dT%H:%M:%S)"
    mkdir -p "$(dirname "$CRASH_LOG")"
    echo "$stamp $1 exited with status $2" >> "$CRASH_LOG"
    own="$(own_log "$1")"
    {
        rex capture -s "$SESSION" -b "${3:-$1}" 2>/dev/null | tail -n 200 || true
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

# Run workload $1 until it exits, logging a failing exit, and Bitview's
# tunnels beside Bitview. TERM, which stop sends, or INT or HUP, ends the loop
# once the workload has exited, whatever its status: Bitview's tunnels end
# first, their last requests done, then it gets TERM. Its end takes them down
# at once. Each start of Bitview records the mode and build it runs in
# RUNNING_DIR. Meanwhile its window is kept small. The loop looks each second,
# cut short by a stop. The lock is fd 9 (bash 3.2, the minis' own, has no
# named fds), which no child keeps; a write that fails, as on a full disk,
# ends nothing: the workload runs on, read as restarting.
supervise() {
    local name="$1" command pid='' status=0 stopping='' trimmer file tunnels='' tunnels_at=0
    command="$SERVER_DIR/$(script "$name")"
    file="$(loop_file "$name")"
    mkdir -p "$RUNNING_DIR"
    exec 9>>"$file"
    lockf -s -t 5 9 || { echo "$name: another loop runs it." >&2; exit 1; }
    echo "$$" > "$file" || true
    "$SERVER_DIR/workloads.sh" trim "$name" 9>&- &
    trimmer=$!
    trap 'kill "$trimmer" 2>/dev/null || true' EXIT
    trap '[ -n "$stopping" ] || stopping=1' TERM INT HUP
    if [ "$name" = bitviewd ]; then
        build_record bitviewd > "$RUNNING_DIR/bitviewd" || true
    fi
    "$command" 9>&- &
    pid=$!
    echo "$$ $pid" > "$file" || echo "$name: could not record its pid in $file." >&2
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$stopping" = 1 ]; then
            stopping=2
            end_tunnels
            kill -TERM "$pid" 2>/dev/null || true
        elif [ -z "$stopping" ] && [ "$name" = bitviewd ]; then
            keep_tunnels
        fi
        sleep 1 9>&- &
        wait $! || true
    done
    wait "$pid" || status=$?
    end_tunnels
    if [ -z "$stopping" ]; then
        "$SERVER_DIR/tunnels.sh" note "$name" exited: "$(exit_text "$status")" || true
    fi
    if [ -n "$stopping" ] || [ "$status" -eq 0 ]; then
        exit "$status"
    fi
    crashed "$name" "$status" || echo "$name: its exit could not be logged; see above." >&2
    echo "$name exited with status $status, logged in $CRASH_LOG; it stays down until ship start."
    exit "$status"
}

# Run Bitview's tunnels while they are not stopped (TUNNELS_OFF), started
# again 10 seconds after they end unasked. Called each second by its loop,
# whose locals it shares.
keep_tunnels() {
    local status=0
    if [ -n "$tunnels" ]; then
        ! kill -0 "$tunnels" 2>/dev/null || return 0
        wait "$tunnels" || status=$?
        tunnels=''
        echo "$$ $pid" > "$file" || true
        if [ ! -e "$TUNNELS_OFF" ]; then
            # Killed, as by kill -9, it left its cloudflareds serving with
            # nothing watching: they end now, after their last requests
            # (only tunnels.sh runs cloudflared on a mini).
            pkill -x cloudflared || true
            "$SERVER_DIR/tunnels.sh" note tunnels exited: "$(exit_text "$status")" || true
            [ "$status" -eq 0 ] || crashed tunnels "$status" bitviewd || true
            echo "The tunnels exited with status $status; they start again in 10 seconds."
            tunnels_at=$((SECONDS + 10))
        fi
    fi
    [ ! -e "$TUNNELS_OFF" ] && [ "$SECONDS" -ge "$tunnels_at" ] || return 0
    "$SERVER_DIR/tunnels.sh" 9>&- &
    tunnels=$!
    echo "$$ $pid $tunnels" > "$file" || echo "tunnels: could not record their pid in $file." >&2
}

# End Bitview's tunnels, if they run, and wait for it: each tunnel's last
# requests. A trapped signal returns wait early, so it waits again.
end_tunnels() {
    [ -n "$tunnels" ] || return 0
    kill -TERM "$tunnels" 2>/dev/null || true
    while kill -0 "$tunnels" 2>/dev/null; do
        wait "$tunnels" || true
    done
    tunnels=''
    echo "$$ $pid" > "$file" || true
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

# Start workload $1 in its block, failing if it exits at once.
start_one() {
    local name="$1"
    if looping "$name"; then
        echo "$name: already running"
        return 0
    fi
    echo "$name: starting"
    note "$name" start
    run_block "$name" "$SERVER_DIR/workloads.sh" supervise "$name"
    sleep 3
    if ! looping "$name"; then
        echo "$name exited; its block in the Rex session $SESSION shows why." >&2
        exit 1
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
    # Stopped tunnels start again: at once beside a Bitview that runs.
    rm -f "$TUNNELS_OFF"
    start_one bitcoind
    # Bitview waits in its block for Bitcoin Core's RPC (bitview.sh), and its
    # tunnels until it reaches the tip, so start returns at once, whenever
    # Core loads.
    start_one bitviewd
}

# Stop workload $1 with TERM to its loop, which ends the workload, its
# tunnels first for Bitview, and wait for it to shut down cleanly, which can
# take Bitcoin Core minutes. The tunnels alone: TERM to them, kept down until
# start. Once sent, the stop runs to its end, even if this one is
# interrupted. A timeout fails and leaves the mini as it is: the loop ends
# once the workload has, and nothing starts it again but ship start, an
# update or a reboot.
stop_one() {
    local name="$1" waited=0 target=''
    if [ "$name" = tunnels ]; then
        mkdir -p "$RUNNING_DIR"
        touch "$TUNNELS_OFF"
        target="$(pid_of tunnels)" || return 0
    else
        looping "$name" || return 0
        read -r target _ < "$(loop_file "$name")" || true
        [ -n "$target" ] || { echo "$name: no loop pid in $(loop_file "$name") to stop." >&2; return 1; }
    fi
    echo "$name: stopping"
    note "$name" stop
    kill -TERM "$target" 2>/dev/null || true
    while kill -0 "$target" 2>/dev/null; do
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

stop() {
    local names="${*:-bitviewd bitcoind}" name
    for name in $names; do
        script "$name" >/dev/null
    done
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
