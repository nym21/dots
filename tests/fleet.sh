#!/usr/bin/env bash
# pc/fleet's functions, taken from it, with ssh, the keychain, and the servers
# faked: what they record of their calls in $calls says what they did.
# shellcheck disable=SC2016,SC2031,SC2034,SC2088,SC2218,SC2329 # pc/fleet's globals and functions, taken by eval, and stand-ins
source "$(dirname "$0")/lib.sh"
fleet="$REPO/pc/fleet"
eval "$(sed -n '/^check_password() {/,/^}/p; /^detach() {/,/^}/p;
    /^follow_job() {/,/^}/p; /^kept_password() {/,/^}/p; /^check_passwords() {/,/^}/p; /^macos_note() {/,/^}/p;
    /^update_macos() {/,/^}/p; /^update_tailscaled() {/,/^}/p' "$fleet")"
work="$TMP/work" STATE_DIR="$TMP/state"
mkdir -p "$work"
server_user=mini ready_timeout=43200 fetch_deadline=3600 incomplete='' command=update
SHIP=ship JOB=job TAILSCALE_SH=tailscale.sh MACOS_UPDATE=macos-update.sh PASSWORD='~/pw'
calls="$TMP/calls"
# (The hold gate, which detach passes, has its own rows below.)
hold() { :; }
record() {
    echo "$*" >> "$calls"
}
reset() {
    : > "$calls"
    incomplete=''
}
called() {
    grep -q -- "$1" "$calls"
}
sleep() {
    SECONDS=$((SECONDS + ${1%.*} + 1))
}

# check_password: what the server's answer means.
for pair in 0:0 9:1 255:2 1:2; do
    ssh_to() { cat > /dev/null; return "${pair%%:*}"; }
    check "a password check answered ${pair%%:*} means ${pair##*:}" status_is "${pair##*:}" check_password m4-1 pw
done

# detach: one job at a time.
tries=0
on() { tries=$((tries + 1)); [ "$tries" -ge 3 ] && return 0 || return 3; }
check "a job waits for an earlier one, then starts" eval 'detach m4-1 "ship apply" > /dev/null'
on() { return 3; }
SECONDS=0
check "and gives up after 12 hours" fails eval 'detach m4-1 "ship apply" > /dev/null 2>&1'
SECONDS=0
detach m4-1 "ship fetch" "$fetch_deadline" > /dev/null 2>&1
check "a fetch waits only an hour for an earlier job" [ "$SECONDS" -ge 3600 ] && [ "$SECONDS" -lt 3700 ]

# follow_job: how long a server may go unanswered.
on() { return 255; }
SECONDS=0
follow_job m4-1 "$fetch_deadline" 2> /dev/null
check "while readying, a server unanswered for an hour is let go" [ "$SECONDS" -ge 3600 ] && [ "$SECONDS" -lt 7200 ]
SECONDS=0
follow_job m4-1 2> /dev/null
check "otherwise after 12 hours" [ "$SECONDS" -ge 43200 ]
# And a job that still answers but never ends is let go at its deadline, the
# reason named, and stopped on the server. (The stand-in clock gives up on its
# own after 10 hours.)
on() {
    case "$2" in
        *fleet.log) echo "brew: still downloading" ;;
        "$JOB stop") echo "stopped" >> "$TMP/stops" ;;
    esac
}
sleep() {
    SECONDS=$((SECONDS + ${1%.*} + 1))
    [ "$SECONDS" -lt 36000 ] || exit 99
}
SECONDS=0
let_go="$(follow_job m4-1 "$fetch_deadline" "$fetch_deadline" 2>&1 >/dev/null; echo "status $? at $SECONDS")"
check "while readying, a job that answers but runs for an hour is let go" grep -qE '^status 124 at 3[67][0-9]{2}$' <<< "$let_go"
check "with the reason named" grep -qx 'm4-1: its job did not end within 60 minutes; stopped it.' <<< "$let_go"
check "and its job stopped there" [ "$(wc -l < "$TMP/stops")" -eq 1 ]
on() { [ "$2" != "$JOB stop" ] || return 255; case "$2" in *fleet.log) echo "brew: still downloading" ;; esac; }
SECONDS=0
let_go="$(follow_job m4-1 "$fetch_deadline" "$fetch_deadline" 2>&1 >/dev/null; echo "status $? at $SECONDS")"
check "a stop that fails is said" grep -qx 'm4-1: its job did not end within 60 minutes; could not stop it.' <<< "$let_go"
unset -f sleep

# check_passwords: a refused password is not tried again until it changes.
keychain_password() { echo dummy; }
keychain_changed() { echo "$CHANGED"; }
check_password() { record "checked $1"; return "$ANSWER"; }
on() { return 0; }
reset; CHANGED=0xA ANSWER=1 check_passwords m4-1 2> /dev/null
check "a refused password is tried once" called "checked m4-1"
reset; CHANGED=0xA ANSWER=1 check_passwords m4-1 2> /dev/null
check "and not again while the keychain keeps it" fails called "checked m4-1"
check "the run still ends failing" [ -n "$incomplete" ]
reset; CHANGED=0xB ANSWER=0 check_passwords m4-1 2> /dev/null
check "once fleet init keeps another, it is tried" called "checked m4-1"
check "and works" grep -qx m4-1 "$work/checked"
reset; keychain_password() { :; }; CHANGED='' ANSWER=0 check_passwords m4-1 2> /dev/null
check "no password kept makes no attempt" fails called "checked m4-1"

# update_macos: installs what fetch downloaded, as a job.
echo 'macOS 27.0.1 and its other software are up to date.' > "$work/fetch.m4-1"
printf '%s\n' 'Could not download macOS 27.2 without the password, which fleet update lends.' \
    'macOS 27.2 is downloaded.' > "$work/fetch.m4-2"
printf 'm4-1\nm4-2\n' > "$work/checked"
lend_password() { record "lent $1"; }
detach() { record "job on $1: $2"; }
follow_job() { return 1; }
wait_serving() { record "waited for $1"; }
on() {
    case "$2" in
        sw_vers*) echo 27.0.1 ;;
    esac
}
reset; update_macos m4-2 > /dev/null 2>&1
check "a downloaded update is installed, as a job" called "job on m4-2: macos-update.sh"

# update_tailscaled: only when the daemon is not on root's copy.
for code in 0 255; do
    on() { return "$code"; }
    reset; update_tailscaled m4-1 > /dev/null
    check "--check answering $code moves nothing" fails called "job on"
done
on() { return 1; }
follow_job() { return 0; }
reset; update_tailscaled m4-1 > /dev/null
check "--check answering 1 moves the daemon, as a job" called "job on m4-1: tailscale.sh --update"
follow_job() { return 1; }
check "and a move that fails stops the run" fails eval '(update_tailscaled m4-1) > /dev/null 2>&1'

# The model of the four minis, pc/fleet run against it (sim.sh).
source "$(dirname "$0")/sim.sh"

# fleet update installs no Bitview: the pair out of prod keeps its version.
sim_setup P0 N0
echo cf2 > "$SIM/cf_version"
check "fleet update leaves Bitview as installed, updating the rest (cloudflared)" eval \
    'sim_fleet update && sim_final "m4-1 m6-1" N0 && [ "$(cat "$SIM/m/m4-2/cf_running")" = cf2 ] && [ "$(cat "$SIM/m/m4-1/cf_running")" = cf1 ]'
check "ship fetch is asked for no mode or version" eval \
    '[ "$(grep -cE "^m[46]-2 .*nice -n 10 [^ ]*/ship fetch.\$" "$SIM/fetched")" = 2 ] && [ "$(($(wc -l < "$SIM/fetched")))" = 2 ]'

# A version a release installed on the pair out of prod starts there, prod untouched.
sim_setup P0 N0
sim_install N1 m4-2 m6-2
check "a version a release installed starts on the pair out of prod" eval 'sim_fleet update && sim_final "m4-1 m6-1" N1'
check "with the floors kept throughout" sim_floors
check "the prod pair untouched and serving prod throughout" eval \
    'sim_a_untouched && ! grep -q "prod:[^|]*m[46]-2@" "$EVENTS"'
check "each server's Bitview gets its own address, the pair's here" \
    diff <(printf 'https://%s.bitview.space\n' m4-2 m6-2) <(cat "$SIM"/m/m4-2/public-url "$SIM"/m/m6-2/public-url)
check "each mini keeping its own tunnel except while it restarts" [ ! -e "$SIM/own_lost" ]

# A promotion of what next runs: a flip, nothing built. Fleet has run before,
# so it holds each tunnel's purge record.
sim_setup P0 N1
sim_fleet tunnels
: > "$SIM/purges"
: > "$EVENTS"
echo N1 > "$SIM/pin.prod"
check "prod's branch moved to what the pair out of prod runs flips" eval 'sim_fleet update && sim_final "m4-2 m6-2" P0'
check "the pair that left prod keeping its version, the way back" eval '[ "$(cat "$SIM/m/m4-1/running")" = P0 ]'
check "and the floors kept throughout" sim_floors
check "prod's cache purged once, after the flip" eval \
    '[ "$(grep -cx prod "$SIM/purges")" = 1 ] && [ ! -e "$SIM/premature-purges" ]'
check "fleet floor prints fleet.conf's floor" eval 'sim_fleet floor && [ "$(cat "$SIM/out")" = 2 ]'
check "fleet role names the new roles" eval \
    'sim_fleet role && [ "$(awk "{ print \$1, \$2 }" "$SIM/out" | sort | xargs)" = "m4-1 next m4-2 prod m6-1 next m6-2 prod" ]'
echo P0 > "$SIM/pin.prod"
check "prod pushed back to what the pair that left runs flips back at once" eval \
    'sim_fleet update && sim_final "m4-1 m6-1" N1 && sim_floors'

# prod's branch at a commit no server runs: nothing moves, the run says so.
sim_setup P0 N0
echo C1 > "$SIM/pin.prod"
check "prod moved to a commit no server runs: prod stays, nothing installed, the run ends incomplete, saying so" eval \
    'status_is 5 sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m6-1/applied" &&
     [ "$(cat "$SIM/m/m4-2/running")" = N0 ] && grep -q "which 0 server(s) run, under its floor of 2" "$SIM/out" && sim_floors'
check "fleet status says so too, and names the holders prod still" eval \
    'sim_fleet status; grep -q "which 0 server(s) run" "$SIM/out" && grep -q "^m4-1 *prod " "$SIM/out" && grep -q "^m4-2 *next " "$SIM/out"'

# A promotion of what the pair out of prod runs, after its install: IndexNow told
# once, and killed after any change, a rerun ends the same.
sim_install_promoted() {
    sim_setup P0 N0
    sim_install N1 m4-2 m6-2
    sim_fleet update > /dev/null
    rm -rf "${SIM:?}/changes"
    : > "$EVENTS"
    echo N1 > "$SIM/pin.prod"
}
sim_install_promoted
mkdir -p "$SIM/home/Developer/mono/scripts" "$SIM/home/Library/Application Support/dots"
printf '#!/bin/bash\necho "$1 $2" >> "$SIM/announced"\n' > "$SIM/home/Developer/mono/scripts/indexnow.sh"
chmod +x "$SIM/home/Developer/mono/scripts/indexnow.sh"
echo P0 > "$SIM/home/Library/Application Support/dots/indexnow-prod"
check "prod moved to what the pair out of prod was given: it takes prod" eval 'sim_fleet update && sim_final "m4-2 m6-2" P0 && sim_floors'
check "IndexNow told once, of the old prod commit to the new, after the flip" \
    [ "$(cat "$SIM/announced")" = "P0 N1" ]
changes=("$SIM"/changes/*)
total="${#changes[@]}"
for at in $(seq 1 "$total"); do
    (
        SIM="$TMP/sim.$at"
        sim_install_promoted
        KILL_AT="$at" sim_fleet update
        rm -rf "${SIM:?}/changes"
        sim_fleet update && sim_floors && sim_final "m4-2 m6-2" P0 &&
            [ "$(grep -cx prod "$SIM/purges")" -ge 1 ] && [ ! -e "$SIM/premature-purges" ] || echo "$at" >> "$TMP/broken"
    ) > /dev/null 2>&1 &
    [ $((at % 8)) -ne 0 ] || wait
done
wait
check "killed after any of its $total changes (mid-flip), a rerun ends the same, floors kept, prod purged" \
    eval '[ "$total" -gt 3 ] && [ ! -e "$TMP/broken" ]'

# A run cut short once prod's tunnels began to move.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
{ KILL_WHEN='m[46]-2: set [^|]*prod [|]' sim_fleet update; } 2> /dev/null
check "(cut short with prod half moved)" eval '! sim_final "m4-2 m6-2" P0 && grep -q "prod:[^|]*m[46]-2@" "$EVENTS"'
check "a rerun after prod's tunnels began to move finishes the flip" eval \
    'sim_fleet update && sim_final "m4-2 m6-2" P0 && sim_floors'

# A fetch that fails leaves that server as it is, and prod where it is.
sim_setup P0 N0
touch "$SIM/m/m6-2/fetch_fails"
check "a next server whose fetch fails is left as it is, the run fails, prod untouched" eval \
    '! sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m6-1/applied" &&
     ! grep -qx prod "$SIM/m/m4-2/applied" && grep -qx m6-2 "$SIM/m/m6-2/applied" && sim_floors'

# A prod server gone: the servers out of prod on prod's commit join it; on
# another commit they can't, as nothing builds it there.
sim_setup P0 P0
touch "$SIM/m/m6-1/unreachable"
check "a prod server that does not answer has the servers on prod's commit join prod" eval \
    '! sim_fleet update && grep -qx prod "$SIM/m/m4-2/applied" && grep -qx prod "$SIM/m/m6-2/applied" &&
     grep -qx prod "$SIM/m/m4-1/applied"'
sim_setup P0 N0
touch "$SIM/m/m6-1/unreachable"
check "and servers on another commit stay out, nothing built, the run failing, prod on one said loudly" eval \
    '! sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && ! grep -qx prod "$SIM/m/m4-2/applied" &&
     [ "$(cat "$SIM/m/m4-2/running")" = N0 ] && grep -q "held ready by 1 server(s) at prod.s commit, under its floor of 2" "$SIM/out"'

# A next server gone: no flip, prod untouched, the run fails.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
touch "$SIM/m/m6-2/unreachable"
check "a next server that does not answer keeps its pair off prod, and the run fails" eval \
    '! sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m6-1/applied" &&
     ! grep -qx prod "$SIM/m/m4-2/applied" && sim_floors'
# fleet status exits 0 with a server unreachable, each given server on its own line as
# "SERVER ROLE LINE", the one that does not answer with "unreachable" third.
check "fleet status of next exits 0, a line each, the unreachable one said third" eval \
    'sim_fleet status m4-2 m6-2 && [ "$(awk "\$1 ~ /^m[46]-2$/ { print \$1, \$2, \$3 }" "$SIM/out" | grep unreachable)" = "m6-2 next unreachable" ] &&
     grep -q "^m4-2 *next next " "$SIM/out"'

# A job of fleet's still running on a next server (an earlier run's build).
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
echo > "$SIM/m/m4-2/job"
check "a next server with a job running takes no prod" eval \
    'sim_fleet tunnels && grep -qx prod "$SIM/m/m4-1/applied" && ! grep -qx prod "$SIM/m/m4-2/applied"'
echo 0 > "$SIM/m/m4-2/job"
check "and once it ends, fleet tunnels flips" eval 'sim_fleet tunnels && sim_final "m4-2 m6-2" P0 && sim_floors'

# A hold for timed work on a next server.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
mkdir -p "$SIM/home/Developer/brain/bin"
printf '#!/bin/bash\ncase "$1" in status) echo "held: bench since 2026-11-23T09:08:14Z (9 min)" ;; take) echo "$2" >> "$SIM/takes"; exit 75 ;; esac\n' \
    > "$SIM/home/Developer/brain/bin/m6-2-lock"
chmod +x "$SIM/home/Developer/brain/bin/m6-2-lock"
check "a held next server keeps its pair off prod, untouched" eval \
    'sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && ! fetched_on m6-2 && sim_floors'
echo P0 > "$SIM/pin.prod"
check "fleet update leaves it alone, taking no hold, saying so" eval \
    'sim_fleet update && [ ! -e "$SIM/takes" ] && ! fetched_on m6-2 && grep -q "m6-2 is held for timed work: left alone" "$SIM/out"'
check "while the holder's own run, with --force, updates it" eval \
    'sim_fleet update --force m6-2 && fetched_on m6-2 && [ ! -e "$SIM/takes" ]'

# The pair out of prod restarts at once, each let go once it serves: m6-2 re-indexes
# three times as long, and the locks log their takes and releases as events.
# (sleep does nothing here: m4-2's polls outlast the start of m6-2's job.)
sim_locks() {
    sim_setup P0 N0
    sim_install N1 m4-2 m6-2
    echo 4 > "$SIM/m/m4-2/recompute"
    echo 12 > "$SIM/m/m6-2/recompute"
    mkdir -p "$SIM/home/Developer/brain/bin"
    for server in m4-2 m6-2; do
        printf '#!/bin/bash
    f="$SIM/lock-%s"
    case "$1" in
    status) if [ -s "$f" ]; then echo "held: $(cat "$f") since x"; else echo free; fi ;;
    take) echo "$2" > "$f" ;;
    release) [ "$(cat "$f" 2>/dev/null)" = "$2" ] || exit 1; : > "$f"; echo "%s: hold of $2 ends" >> "$SIM/events" ;;
    esac
    ' \
            "$server" "$server" > "$SIM/home/Developer/brain/bin/$server-lock"
        chmod +x "$SIM/home/Developer/brain/bin/$server-lock"
    done
}
sim_locks
line() { grep -n "$1" "$EVENTS" | head -1 | cut -d : -f 1; }
check "both next servers restart before either serves again" eval \
    'sim_fleet update && sim_final "m4-1 m6-1" N1 && sim_floors &&
     [ "$(line "^m6-2: restart")" -lt "$(line "^m4-2: serving again")" ] && [ "$(line "^m4-2: restart")" -lt "$(line "^m6-2: serving again")" ]'
check "m4-2, serving first, is let go before m6-2 serves; both let go once" eval \
    '[ "$(line "^m4-2: hold of fleet-auto ends")" -lt "$(line "^m6-2: serving again")" ] &&
     [ "$(grep -c "hold of fleet-auto ends" "$EVENTS")" = 2 ] && [ ! -s "$SIM/lock-m4-2" ] && [ ! -s "$SIM/lock-m6-2" ]'
rm -f "$SIM/home/Developer/brain/bin/"m[46]-2-lock

# Prod never restarts.
sim_setup P0 N0
check "a prod server is never restarted: its tunnels would fall below their floor" eval \
    '! sim_fleet restart m4-1 && grep -q "below its floor of 2" "$SIM/out" && [ ! -s "$EVENTS" ]'
check "a next server restarts" eval \
    'sim_fleet restart m4-2 && sim_floors && sim_final "m4-1 m6-1" N0'

sim_setup P0 N0
first=m4-1
touch "$SIM/m/$first/unreachable"
check "an unobserved holder blocks only its tunnels from purging" eval \
    'status_is 1 sim_fleet tunnels && grep -q "Skipping the cache purge of prod" "$SIM/out" &&
     ! grep -qx prod "$SIM/purges" && grep -qx m4-2 "$SIM/purges"'

broken=''
for at in 1 2 3 4 5 6; do
    sim_setup P0 N0
    sim_install N1 m4-2 m6-2
    echo "$at" > "$SIM/m/m6-2/fail_state"
    sim_fleet update
    sim_floors && sim_fleet update && sim_final "m4-1 m6-1" N1 || broken="$broken $at"
done
check "a mini that does not answer a probe keeps its tunnels, and a rerun ends right" [ -z "$broken" ]

sim_setup P0 N0
rm "$SIM/m/m6-2/tokens" "$SIM/m/m6-2/applied"
touch "$SIM/m/m6-2/applied"
check "a new mini gets its tunnels and its own" eval 'sim_fleet update && sim_final "m4-1 m6-1" N0'

sim_setup P0 N0
for server in m4-2 m6-2; do touch "$SIM/m/$server/old"; done
sim_fleet update
check "the pair's workloads from before tunnels.sh's state restart in turn, within two runs" eval \
    'sim_floors && { sim_final "m4-1 m6-1" N0 || { sim_fleet update && sim_floors && sim_final "m4-1 m6-1" N0; }; }'

# A next mini whose fetch failed takes its tunnel back.
sim_setup P0 N0
touch "$SIM/m/m4-2/fetch_fails"
sim_fleet update
rm "$SIM/m/m4-2/fetch_fails"
check "a mini whose fetch failed, restarted, takes its tunnel back" eval \
    'sim_fleet restart m4-2 && sim_floors && grep -qx m4-2 "$SIM/m/m4-2/applied"'

# A cache-affecting change on the pair out of prod purges its own hosts alone, at the same build.
sim_setup P0 N0
sim_fleet update
: > "$SIM/purges"
for server in m4-2 m6-2; do echo changed > "$SIM/m/$server/cache_installed"; done
check "a flag change on the pair out of prod restarts it and purges its own hosts alone" eval \
    'sim_fleet update && [ "$(sort -u "$SIM/purges" | xargs)" = "m4-2 m6-2" ] && [ ! -e "$SIM/premature-purges" ]'

# fleet clear makes up for a clearing that failed, was skipped or was cut short.
open_dir="$TMP/sim/home/Library/Application Support/dots/open-clearing"
purged() { grep -cx prod "$SIM/purges"; }
told() { cat "$SIM/desk" 2>/dev/null | grep -c . ; }
current() { grep -q "rev=$(cat "$SIM/pin.prod")#\|=$(cat "$SIM/pin.prod")" "$SIM/home/Library/Application Support/dots/purged/prod"; }
# Fleet has run before, so it holds each tunnel's record.
cleared_once() {
    sim_setup P0 "$1"
    sim_fleet tunnels
    : > "$SIM/purges"
    : > "$SIM/launchctl"
}

cleared_once N0
check "with nothing open, fleet clear clears nothing and takes no lock" eval \
    'sim_fleet clear && [ ! -s "$SIM/purges" ] && [ ! -s "$SIM/launchctl" ] && [ ! -e "$SIM/home/Library/Application Support/dots/fleet.lock" ]'

cleared_once N1
echo N1 > "$SIM/pin.prod"
touch "$SIM/fail-purge.prod"
sim_fleet tunnels
rm "$SIM/fail-purge.prod"
: > "$SIM/purges"
: > "$SIM/launchctl"
check "a clearing that failed is made up for by fleet clear" eval \
    'sim_fleet clear && [ "$(purged)" = 1 ] && current && [ ! -e "$SIM/premature-purges" ]'
check "one round of cache-watch right after it" grep -q "kickstart -k gui/.*/com.local.cache-watch" "$SIM/launchctl"
check "and not cleared again" eval 'sim_fleet clear && [ "$(purged)" = 1 ]'

cleared_once N0
touch "$SIM/m/m4-1/unreachable"
for server in m6-1 m4-2 m6-2; do echo changed > "$SIM/m/$server/cache_running"; done
sim_fleet tunnels
: > "$SIM/purges"
check "a server that's silent, still connected: not cleared, nothing told yet" eval \
    'sim_fleet clear && [ "$(purged)" = 0 ] && [ "$(told)" = 0 ]'
check "open for 15 minutes: the Desk is told, once" eval \
    'echo $(($(date +%s) - 901)) > "$open_dir/prod" && sim_fleet clear && sim_fleet clear && [ "$(grep -c "cache of prod" "$SIM/desk")" = 1 ]'
rm "$SIM/m/m4-1/unreachable"
echo changed > "$SIM/m/m4-1/cache_running"
check "it comes back: cleared, and nothing left open" eval \
    'sim_fleet clear && [ "$(purged)" = 1 ] && [ ! -e "$open_dir/prod" ] && [ ! -e "$open_dir/prod.told" ]'

cleared_once N0
echo changed > "$SIM/m/m6-1/cache_running"
echo changed > "$SIM/m/m4-1/cache_running"
echo -1 > "$SIM/m/m4-1/down"
touch "$SIM/m/m4-1/unreachable"
check "a server that stays off, its connector gone, holds nothing up" eval \
    'sim_fleet clear && [ "$(purged)" = 1 ]'

cleared_once N0
for server in m4-1 m6-1; do echo changed > "$SIM/m/$server/cache_running"; done
touch "$SIM/desk-down" "$SIM/fail-purge.prod"
sim_fleet clear
echo $(($(date +%s) - 901)) > "$open_dir/prod"
sim_fleet clear
check "a Desk that can't be told is told at the next run" eval \
    '[ "$(told)" = 0 ] && rm "$SIM/desk-down" && sim_fleet clear && [ "$(told)" = 1 ]'

# Killed at its last change to the tunnels, so before the clearing.
cleared_once N1
echo N1 > "$SIM/pin.prod"
rm -rf "${SIM:?}/changes"
sim_fleet tunnels
changes=("$SIM"/changes/*)
total="${#changes[@]}"
cleared_once N1
echo N1 > "$SIM/pin.prod"
rm -rf "${SIM:?}/changes"
{ KILL_AT="$total" sim_fleet tunnels; } 2> /dev/null
check "(killed with the tunnels moved and nothing cleared)" eval '[ "$(purged)" = 0 ] && sim_final "m4-2 m6-2" P0'
check "a run killed in the middle is made up for by fleet clear" eval \
    'sim_fleet clear && [ "$(purged)" = 1 ] && current && [ ! -e "$SIM/premature-purges" ]'

finish
