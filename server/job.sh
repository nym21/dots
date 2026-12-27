#!/usr/bin/env bash
set -euo pipefail

# The job fleet runs on this server, one at a time, which finishes here
# whatever happens to the workstation or the connection, as when it sleeps:
# its output in ~/Library/Logs/dots/fleet.log, its status beside it once it
# ends, and meanwhile its process in fleet.pid, with the boot it runs in, so a
# process of a later boot that took its number is never taken for it. The job
# is a process group of its own, which stop ends whole.
#
# JOB=PATH, for another caller (brain's work): a job of its own beside
# fleet's, its files PATH.log, PATH.pid and PATH.status.
#
#   job.sh start COMMAND   run COMMAND, a shell command, as the job; status 3
#                          while an earlier one still runs
#   job.sh status          the job's status once it ended, gone if it ended
#                          without one, as in a restart, nothing while it runs
#   job.sh stop            end the job that runs, with everything it started
#                          but a service, a session or a process group of its
#                          own, and give it status 124, as timeout(1) does;
#                          nothing otherwise

JOB="${JOB:-$HOME/Library/Logs/dots/fleet}"

# This boot, as macOS names it: exact, where the boot time follows the clock.
booted() {
    sysctl -n kern.bootsessionuuid
}

# Whether any process of the group PID leads still runs, whoever's it is.
alive() {
    pgrep -g "$1" > /dev/null
}

# Whether the job's process runs, in this boot.
running() {
    local pid boot
    { read -r pid boot < "$JOB.pid"; } 2>/dev/null || return 1
    [ "$boot" = "$(booted)" ] && kill -0 "$pid" 2>/dev/null
}

case "$#:${1:-}" in
    2:start)
        mkdir -p "$(dirname "$JOB")"
        if [ ! -e "$JOB.status" ] && running; then
            echo "An earlier job ($JOB) still runs here." >&2
            exit 3
        fi
        rm -f "$JOB.status"
        # A subshell keeps an exit in COMMAND from skipping the status, which is
        # written whole, so it is never read half written.
        set -m # the job leads a process group of its own
        nohup bash -c "( $2 ); echo \$? > '$JOB.status.new' && mv '$JOB.status.new' '$JOB.status'" \
            </dev/null >"$JOB.log" 2>&1 &
        echo "$! $(booted)" > "$JOB.pid"
        set +m
        ;;
    1:status)
        # The status, else the process, else the status again: a job that ends
        # between the two has written its status by then, so is never gone.
        if [ -e "$JOB.status" ]; then
            cat "$JOB.status"
        elif running; then
            :
        elif [ -e "$JOB.status" ]; then
            cat "$JOB.status"
        else
            echo gone
        fi
        ;;
    1:stop)
        # A hangup (a dropped connection) must not leave it half done.
        trap '' HUP
        [ ! -e "$JOB.status" ] && running || exit 0
        { read -r pid _ < "$JOB.pid"; } 2>/dev/null
        # Only the job's own process, never one that took its number.
        case "$(ps -o command= -p "$pid" 2>/dev/null)" in
            *"$JOB.status.new"*) ;;
            *) exit 0 ;;
        esac
        kill -TERM -- "-$pid" 2>/dev/null || true
        for _ in $(seq 1 50); do
            alive "$pid" || break
            sleep 0.1
        done
        if alive "$pid"; then
            kill -KILL -- "-$pid" 2>/dev/null || true
            for _ in $(seq 1 50); do
                alive "$pid" || break
                sleep 0.1
            done
        fi
        # (Root's, as a sudo job's, may outlive a user's kill.)
        if alive "$pid"; then
            echo "job.sh: the job's processes still run." >&2
            exit 1
        fi
        # The job's own status, if it ended meanwhile, stays.
        echo 124 > "$JOB.status.stop"
        if ln "$JOB.status.stop" "$JOB.status" 2>/dev/null; then
            echo "job.sh: stopped by its caller." >> "$JOB.log"
        fi
        rm -f "${JOB:?}.status.stop"
        ;;
    *)
        echo "Usage: $0 start COMMAND | status | stop" >&2
        exit 1
        ;;
esac
