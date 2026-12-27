#!/usr/bin/env bash
# server/job.sh: one job at a time, its status, and one from an earlier boot.
source "$(dirname "$0")/lib.sh"
export HOME="$TMP"
job="$REPO/server/job.sh"
logs="$HOME/Library/Logs/dots"

"$job" start 'sleep 1; exit 7'
check "a job starts" [ -e "$logs/fleet.pid" ]
check "and has no status while it runs" [ -z "$("$job" status)" ]
check "a second waits for it, status 3" status_is 3 "$job" start true
sleep 1.5
check "its status once it ended" [ "$("$job" status)" = 7 ]
check "its output in the log" [ -e "$logs/fleet.log" ]

# Read in a tight loop as they end, so a read lands between its checks.
gone=0
for _ in $(seq 1 30); do
    "$job" start 'sleep 0.1' 2> /dev/null || continue
    while :; do
        status="$("$job" status)"
        [ -z "$status" ] || break
    done
    [ "$status" != gone ] || gone=$((gone + 1))
done
check "a job read as it ends is never taken for gone" [ "$gone" -eq 0 ]

rm -f "$logs/fleet.status"
echo "$$ 1000000" > "$logs/fleet.pid"
check "one from an earlier boot is gone, though a process took its number" [ "$("$job" status)" = gone ]
check "and does not hold the next" "$job" start true
until [ -e "$logs/fleet.status" ]; do
    sleep 0.05
done

rm -f "$logs/fleet.status"
echo "$$" > "$logs/fleet.pid"
check "a pid file of the old form counts as gone" [ "$("$job" status)" = gone ]

# stop. States (no job, running, ended, stopped, one that ignores TERM, one with
# a child in a session of its own) by events (stop, stop twice, stop as the job
# ends, the connection dropping during it, a start straight after).
# Whether a process of the jobs' sleeps runs: each has this run's pid in its time.
left() {
    pgrep -f "sleep 300[1-9]\\.$$" > /dev/null
}
rm -f "$logs/fleet.status" "$logs/fleet.pid"
check "stop with no job does nothing" status_is 0 "$job" stop
check "and leaves no status" [ ! -e "$logs/fleet.status" ]

"$job" start "sh -c 'sleep 3001.$$ & sleep 3002.$$'"
sleep 0.3
check "a job that stalls holds the next, status 3" status_is 3 "$job" start true
"$job" stop
check "stop gives it status 124" [ "$("$job" status)" = 124 ]
check "ends everything it started, children too" fails left
check "so the next starts at once" status_is 0 "$job" start 'exit 4'
until [ -n "$("$job" status)" ]; do sleep 0.05; done
check "with its own status" [ "$("$job" status)" = 4 ]
"$job" stop
check "stop after the job ended leaves its status" [ "$("$job" status)" = 4 ]

"$job" start "sleep 3003.$$"
"$job" stop
"$job" stop
check "stop twice changes nothing" [ "$("$job" status)" = 124 ]
check "and the log says why" grep -q 'stopped by its caller' "$logs/fleet.log"

# A job ending as stop runs: its own status or 124, never gone, nothing left.
bad=0
for _ in $(seq 1 20); do
    "$job" start 'sleep 0.05; exit 7' || bad=$((bad + 1))
    sleep 0.04
    "$job" stop
    while :; do
        status="$("$job" status)"
        [ -z "$status" ] || break
    done
    case "$status" in 7 | 124) ;; *) bad=$((bad + 1)) ;; esac
done
check "a job that ends as it is stopped keeps a status of its own or 124" [ "$bad" -eq 0 ]

# A job that ignores TERM is killed after 5 s, though the connection drops.
"$job" start "trap '' TERM; sleep 3004.$$ & sleep 3005.$$"
sleep 0.3
"$job" stop &
stopper=$!
sleep 1
kill -HUP "$stopper"
wait "$stopper" || true
check "stop survives a hangup and kills a job that ignores TERM" [ "$("$job" status)" = 124 ] && ! left
check "and the next starts at once" status_is 0 "$job" start true

# A child that leaves for a session of its own is no part of the job: it stays.
until [ -n "$("$job" status)" ]; do sleep 0.05; done
"$job" start "perl -e 'use POSIX; setsid(); exec q(sleep), q(3006.$$)' & sleep 3007.$$"
sleep 0.5
"$job" stop
check "a child that started a session of its own is left" left
kill "$(pgrep -f "sleep 3006\\.$$")"
check "(and nothing else of the job)" fails left
finish
