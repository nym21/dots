#!/usr/bin/env bash
# pc/fleet's functions, taken from it, with ssh, the keychain, and the servers
# faked: what they record of their calls in $calls says what they did.
# shellcheck disable=SC2034,SC2088,SC2218,SC2329 # pc/fleet's globals and functions, taken by eval, and stand-ins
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

# A fetch that never ends, though its server answers, is let go at its
# deadline (a minute here, as the fake sleep waits for nothing).
sim_setup P0 N0
touch "$SIM/m/m6-2/fetch_stalls"
sed -i '' 's/^fetch_deadline=.*/fetch_deadline=60/' "$SIM/pc/fleet"
check "a next server whose fetch never ends is left as it is, the run fails, the reason named, prod untouched" eval \
    '! sim_fleet update && grep -qx "  m6-2: its job did not end within 1 minutes; stopped it." "$SIM/out" && [ "$(cat "$SIM/m/m6-2/job")" = 124 ] && grep -qx m6-2 "$SIM/m/m6-2/applied" &&
     grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m6-1/applied" && sim_floors'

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


# Step 2: all four serve prod, each out only for timed work, back by join.
sim_four P0
check "four serve, a hold's leave on m6-2: out at once, its own tunnel kept, 0" eval \
    'sim_fleet leave m6-2 && sim_final "m4-1 m6-1 m4-2" P0 && sim_floors'
sim_hold m6-2 bench
check "three serve, a second leave (m4-2): out, 0" eval 'sim_fleet leave m4-2 && sim_final "m4-1 m6-1" P0 && sim_floors'
sim_hold m4-2 seat
check "two serve, a third leave (m6-1): 75, nothing changed, said" eval \
    'status_is 75 sim_fleet leave m6-1 && sim_final "m4-1 m6-1" P0 && grep -q "below its floor of 2" "$SIM/out"'
check "a leave of a server out of prod: 0, nothing changed" eval 'sim_fleet leave m4-2 && sim_final "m4-1 m6-1" P0'
check "fleet role names those out next" eval \
    'sim_fleet role && [ "$(awk "{ print \$1, \$2 }" "$SIM/out" | sort | xargs)" = "m4-1 prod m4-2 next m6-1 prod m6-2 next" ]'
: > "$EVENTS"
sim_hold m4-2
check "a join puts back the one whose hold ended, not one held" eval 'sim_fleet join && sim_final "m4-1 m6-1 m4-2" P0 && sim_floors'
sim_hold m4-2
sim_hold m6-2
sim_fleet tunnels > /dev/null
sim_fleet leave m6-2 > /dev/null
echo N9 > "$SIM/m/m6-2/installed"
echo N9 > "$SIM/m/m6-2/running"
check "nor one on another commit" eval 'sim_fleet join && ! grep -qx prod "$SIM/m/m6-2/applied"'

# Back as soon as it's done: fleet health's hourly join, gains only.
dots_state="$SIM/home/Library/Application Support/dots"
sim_four P0
sim_fleet leave m6-2 > /dev/null
check "a server left out after its hold ends, no join run: back in prod by fleet health's hourly join" eval \
    'sim_fleet health && sim_final "m4-1 m6-1 m4-2 m6-2" P0 && sim_floors'
sim_four P0
sim_fleet leave m4-2 > /dev/null
sim_fleet leave m6-2 > /dev/null
sim_install C1 m4-2 m6-2
for server in m4-2 m6-2; do echo C1 > "$SIM/m/$server/running"; done
echo C1 > "$SIM/pin.prod"
: > "$EVENTS"
check "fleet join takes nobody out and makes no flip that is due: prod stays on P0, never mixed" eval \
    'sim_fleet join && grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m6-1/applied" &&
     ! grep -qx prod "$SIM/m/m4-2/applied" && sim_one_version'
sim_four P0
sim_fleet leave m6-2 > /dev/null
mkdir -p "$SIM/home/Developer/brain/bin"
printf '#!/bin/bash\n[ "$1" != status ] || printf "free\\nin line: seat\\n"\n' > "$SIM/home/Developer/brain/bin/m6-2-lock"
chmod +x "$SIM/home/Developer/brain/bin/m6-2-lock"
check "a server someone waits for stays out" eval 'sim_fleet join && ! grep -qx prod "$SIM/m/m6-2/applied"'

# A holder that stopped Bitview (its clean step) leaves the server down when it lets go: the join starts it, then gains.
sim_four P0
sim_fleet leave m6-2 > /dev/null
echo -1 > "$SIM/m/m6-2/down"
check "a join starts the Bitview a free server's holder stopped, and says to ask again (3)" eval 'status_is 3 sim_fleet join && [ "$(cat "$SIM/m/m6-2/down")" -ge 0 ]'
echo 0 > "$SIM/m/m6-2/down"
check "and the next, once it serves, puts it back in prod" eval \
    'sim_fleet join && sim_final "m4-1 m6-1 m4-2 m6-2" P0 && sim_floors'
stopped_stays() {
    sim_fleet join && [ "$(cat "$SIM/m/m6-2/down")" = -1 ]
}
sim_four P0
sim_fleet leave m6-2 > /dev/null
echo -1 > "$SIM/m/m6-2/down"
sim_hold m6-2 bench
check "a join starts nothing on a server another holds" stopped_stays
printf '#!/bin/bash\n[ "$1" != status ] || printf "free\\nin line: seat\\n"\n' > "$SIM/home/Developer/brain/bin/m6-2-lock"
check "nor on one someone waits for" stopped_stays
rm "$SIM/home/Developer/brain/bin/m6-2-lock"
echo > "$SIM/m/m6-2/job"
check "nor on one with a job of fleet's running" stopped_stays
echo 0 > "$SIM/m/m6-2/job"
echo N9 > "$SIM/m/m6-2/running"
check "nor on one at another commit" stopped_stays
sim_four P0
sim_fleet leave m6-2 > /dev/null
echo -1 > "$SIM/m/m6-2/down"
touch "$SIM/m/m6-2/crashed"
check "nor on one whose workload crashed, which stays down to be looked at" stopped_stays

# brain's server-lock, ending a hold, joins in the background: the caller's process group killed right after (a tool's
# exit) must not end the join, which asks again until the Bitview that holder stopped serves.
sim_four P0
sim_fleet leave m6-2 > /dev/null
echo -1 > "$SIM/m/m6-2/down"
mkdir -p "$TMP/bin" "$TMP/locks"
cp "${BRAIN:-$HOME/Developer/brain}/bin/server-lock" "$TMP/bin/m6-2-lock"
printf '#!/bin/sh\n' > "$TMP/bin/lock"
chmod +x "$TMP/bin/lock"
release_then_kill() {
    local pid
    set -m
    env PATH="$FAKES:$PATH" HOME="$SIM/home" LOCK="$TMP/bin/lock" LOCK_DIR="$TMP/locks" FLEET="$SIM/pc/fleet" \
        "$TMP/bin/m6-2-lock" release seat > /dev/null 2>&1 &
    pid=$!
    wait "$pid"
    kill -9 -- "-$pid" 2> /dev/null || :
    set +m
    # (The join runs on if it can: wait for it, a rerun is none of this row's.)
    for _ in $(seq 150); do
        [ ! -e "$dots_state/fleet.lock" ] && sim_final "m4-1 m6-1 m4-2 m6-2" P0 && return 0
        /bin/sleep 0.2
    done
    return 1
}
check "a server's release, its caller's process group killed right after, still starts its stopped Bitview and has it join prod" release_then_kill
sim_four P0
sim_fleet leave m6-2 > /dev/null
mkdir -p "$dots_state/fleet.lock"
echo $$ > "$dots_state/fleet.lock/pid"
# (Even out, it is read under the lock: the run holding it may be a join putting it back.)
check "a leave of a server out of prod while another fleet run holds fleet's lock: 3, busy" status_is 3 sim_fleet leave m6-2
rm -rf "${dots_state:?}/fleet.lock"
check "and once that run ends: 0, said" eval 'sim_fleet leave m6-2 && grep -q "m6-2 is out of prod" "$SIM/out"' 

in_prod() { [ "$(tail -n 1 "$EVENTS" | sed 's/.*prod: //')" = "$1" ] && sim_floors "${2:-}"; }
# fleet serve: prod to exactly those named, whatever prod's branch names (a release's moves).
sim_four P0
sim_hold m4-2 release-mjs-1
check "fleet serve: the two it doesn't name leave, two serving throughout" eval 'sim_fleet serve m4-1 m6-1 && in_prod "m4-1@P0 m6-1@P0"'
sim_install P1 m4-2 m6-2
for server in m4-2 m6-2; do echo P1 > "$SIM/m/$server/running"; done
: > "$SIM/purges"
check "then a flip, before prod's branch moves: purged once, after the old ones left" eval \
    'sim_fleet serve m4-2 m6-2 && in_prod "m4-2@P1 m6-2@P1" && [ "$(grep -cx prod "$SIM/purges")" = 1 ] && [ ! -e "$SIM/premature-purges" ]'
check "and the hourly join changes nothing meanwhile" eval 'sim_fleet join && in_prod "m4-2@P1 m6-2@P1"'
sim_hold m6-2 bench
check "one in prod stays, though held" eval 'sim_fleet serve m4-2 m6-2 && in_prod "m4-2@P1 m6-2@P1"'
sim_hold m6-1 bench
check "one out of prod that someone else holds is not given it: 75, nothing changed" eval 'status_is 75 sim_fleet serve m4-2 m6-1 && in_prod "m4-2@P1 m6-2@P1"'
sim_hold m6-1
sim_hold m6-2
echo 9 > "$SIM/m/m6-1/down"
check "and so is one that does not serve" eval '! sim_fleet serve m4-2 m6-1 && in_prod "m4-2@P1 m6-2@P1"'

# One off: the two commits serve together, as a release named them.
sim_four P0
: > "$SIM/m/m4-1/unreachable"
echo 1 > "$SIM/m/m4-1/down"
sim_fleet serve m6-1 m4-2 > /dev/null
sim_install P1 m6-2
echo P1 > "$SIM/m/m6-2/running"
check "one off: fleet serve has both commits serve together" eval 'sim_fleet serve m6-1 m4-2 m6-2 && in_prod "m4-2@P0 m6-1@P0 m6-2@P1"'
echo P1 > "$SIM/pin.prod"
check "and nothing else moves meanwhile: no leave (75), join or flip" eval \
    'status_is 75 sim_fleet leave m4-2 && sim_fleet join && sim_fleet tunnels && in_prod "m4-2@P0 m6-1@P0 m6-2@P1"'

# A release: two out, then on C (installed); a prod server dies; the flip.
sim_four P0
sim_fleet leave m4-2 > /dev/null
sim_fleet leave m6-2 > /dev/null
sim_install C1 m4-2 m6-2
for server in m4-2 m6-2; do echo C1 > "$SIM/m/$server/running"; done
: > "$EVENTS"
touch "$SIM/m/m6-1/unreachable"
check "a prod server dies mid-release (one serving): said loudly, nothing else moves" eval \
    '! sim_fleet tunnels && grep -q "held ready by 1 server(s) at prod.s commit, under its floor of 2" "$SIM/out" &&
     ! grep -qx prod "$SIM/m/m4-2/applied"'
echo C1 > "$SIM/pin.prod"
check "the flip brings it back to two: the pair takes prod, m4-1 leaves" eval \
    '! sim_fleet tunnels && grep -qx prod "$SIM/m/m4-2/applied" && grep -qx prod "$SIM/m/m6-2/applied" &&
     ! grep -qx prod "$SIM/m/m4-1/applied"'
sim_four P0
sim_fleet leave m4-2 > /dev/null
sim_install C1 m4-2
echo C1 > "$SIM/m/m4-2/running"
echo C1 > "$SIM/pin.prod"
: > "$EVENTS"
check "prod moved to a commit one server runs: nothing moves, never two versions behind prod, said" eval \
    'status_is 5 sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && ! grep -qx prod "$SIM/m/m4-2/applied" &&
     sim_one_version && grep -q "which 1 server(s) run" "$SIM/out"'

# The lock's grant takes a taker's servers out of prod together (fleet leave SERVER...): all or none.
sim_four P0
check "a leave of two, four serving: both out, 0" eval 'sim_fleet leave m4-2 m6-2 && sim_final "m4-1 m6-1" P0 && sim_floors'
sim_four P0
sim_fleet leave m6-1 > /dev/null
check "a leave of two, three serving: 75, neither leaves" eval \
    'status_is 75 sim_fleet leave m4-2 m6-2 && sim_final "m4-1 m4-2 m6-2" P0 && grep -q "below its floor of 2" "$SIM/out"'
# A taker of several servers the lock says is not yet (it can't have them all) leaves its server serving prod.
sim_four P0
sim_fleet leave m6-2 > /dev/null
mkdir -p "$SIM/home/Developer/brain/bin"
printf '#!/bin/bash\n[ "$1" != status ] || printf "free\\nin line: release-1\\nnot yet: release-1 (waits for m4-2)\\n"\n' \
    > "$SIM/home/Developer/brain/bin/m6-2-lock"
chmod +x "$SIM/home/Developer/brain/bin/m6-2-lock"
check "a server whose waiter is not yet: fleet join puts it back in prod" eval \
    'sim_fleet join && grep -qx prod "$SIM/m/m6-2/applied"'
rm "$SIM/home/Developer/brain/bin/m6-2-lock"

# With a server dead, two out would leave prod on one, under its floor.
sim_four P0
touch "$SIM/m/m6-1/unreachable"
sim_fleet leave m4-2 > /dev/null
check "one dead, one out: a second leave waits (75), the floor of 2" status_is 75 sim_fleet leave m6-2

# Any count. Outside a release's round prod keeps its floor of 2; in one (fleet serve, a release holding the others)
# one may serve while the others install (the owner's rule of 12-17, for releases alone). State x event, two servers:
#   both serve:                a leave or borrow of either waits (75), an update keeps both in prod; one crashed:
#                              health fails prod, 1 of 2
#   round 1 (m4-2 held):       the release's serve of m4-1; the hourly join keeps m4-2 out; health is fine; a leave of
#                              m4-1 waits; m4-1 crashed: health fails prod, 0 of 1
#   swapped (m4-1 free, P0):   a fleet tunnels or join keeps prod on m4-2 at P1, never back to P0
#   round 2 (m4-1 held, P1):   health is fine; the join keeps m4-1 out; both serve once both run P1
failed() { rm -rf "${dots_state:?}/failing"; sim_fleet health > /dev/null; [ "$(cut -f 2 "$dots_state/failing/prod.prod" 2>/dev/null | cut -d '(' -f 1)" = "$1" ]; }
sim_servers P0 m4-1:a m4-2:a
check "both serving at one site: a leave waits (75), the floor of 2" eval 'status_is 75 sim_fleet leave m4-2 && grep -qx prod "$SIM/m/m4-2/applied"'
check "nor is either lent" status_is 75 sim_fleet borrow
check "an update readies it in prod, never out" eval 'sim_fleet update m4-2 && grep -qx prod "$SIM/m/m4-2/applied" && grep -qx prod "$SIM/m/m4-1/applied"'
sim_servers P0 m4-1:a m4-2:b
check "a bench never empties a site: a leave of either waits (75)" eval \
    'status_is 75 sim_fleet leave m4-2 && status_is 75 sim_fleet leave m4-1 && grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m4-2/applied"'
touch "$SIM/m/m4-2/unreachable"
check "one crashed, no release: health fails prod, 1 of its 2" failed "prod has 1 of its 2 servers serving "
rm "$SIM/m/m4-2/unreachable"
sim_hold m4-2 release-mjs-1
check "round 1: the release's serve of one, the other out for its install, its site said loudly" eval \
    'sim_fleet serve m4-1 && in_prod "m4-1@P0" 1 && grep -q "prod leaves the only server of site b, for a release" "$SIM/out"'
check "the hourly join keeps the held one out" eval 'sim_fleet join && in_prod "m4-1@P0" 1'
check "health: no failure" failed ""
check "a leave of the one serving waits (75)" eval 'status_is 75 sim_fleet leave m4-1 && in_prod "m4-1@P0" 1'
touch "$SIM/m/m4-1/unreachable"
check "the one serving crashed: health fails prod, 0 of 1" failed "prod has 0 of its 1 servers serving "
rm "$SIM/m/m4-1/unreachable"
sim_install P1 m4-2
echo P1 > "$SIM/m/m4-2/running"
check "the swap: the new one takes prod, the old one leaves" eval 'sim_fleet serve m4-2 && in_prod "m4-2@P1" 1'
sim_hold m4-2
check "swapped, prod's branch not yet moved: a fleet tunnels keeps the new one, never back to the old" eval \
    'sim_fleet tunnels; in_prod "m4-2@P1" 1'
check "nor does the hourly join" eval 'sim_fleet join && in_prod "m4-2@P1" 1'
echo P1 > "$SIM/pin.prod"
sim_hold m4-1 release-mjs-1
check "round 2: health, no failure" failed ""
check "the hourly join keeps the held one out" eval 'sim_fleet join && in_prod "m4-2@P1" 1'
check "and both serve once both run it" eval \
    'sim_install P1 m4-1 && echo P1 > "$SIM/m/m4-1/running" && sim_fleet serve m4-1 m4-2 && in_prod "m4-1@P1 m4-2@P1" 1'
sim_hold m4-1
sim_servers P0 m4-1:a m6-1:b m4-2:a
check "a release's serve of one at a site, the others leaving, one of them the last at its site" eval \
    'sim_fleet serve m4-1 && in_prod "m4-1@P0" 1'
sim_servers P0 m4-1:a m6-1:b m4-2:c
check "three at three sites: a release's serve of one takes two sites' only servers at once" eval \
    'sim_fleet serve m4-1 && in_prod "m4-1@P0" 1 && grep -q "only server of site b c, for a release" "$SIM/out"'
sim_servers P0 m4-1:a m6-1:a m4-2:a m6-2:a
check "four at one site: a release's serve of one, the three others leaving for their install" eval \
    'sim_fleet serve m4-1 && in_prod "m4-1@P0" 1'
sim_servers P0 m4-1:a m6-1:b m4-2:a m6-2:b
check "a serve that empties a site of two is refused" eval \
    '! sim_fleet serve m4-1 m4-2 && grep -q "may stay there" "$SIM/out" && grep -qx prod "$SIM/m/m6-1/applied"'
sim_servers P0 m4-1:a
check "one server never leaves" eval 'status_is 75 sim_fleet leave m4-1 && grep -qx prod "$SIM/m/m4-1/applied"'

# Prod with no server serving is texted at the first health run; below its floor, or any other failure, keeps the persist.
# (brain's ping, faked, records its texts.)
texts() {
    rm -rf "${dots_state:?}/failing" "$SIM/texts"
    mkdir -p "$SIM/home/Developer/brain/tools"
    printf '#!/bin/bash\necho "$2" >> "$SIM/texts"\n' > "$SIM/home/Developer/brain/tools/ping"
    chmod +x "$SIM/home/Developer/brain/tools/ping"
    sim_fleet health > /dev/null
    [ -s "$SIM/texts" ] || return 1
}
sim_servers P0 m4-1:a m4-2:b
touch "$SIM/m/m4-1/unreachable"
echo 9 > "$SIM/m/m4-2/down"
check "two down, no release: prod texted at the first health run" texts
echo 0 > "$SIM/m/m4-2/down"
check "one down, no release: below its floor, kept for the persist, no text" fails texts
rm "$SIM/m/m4-1/unreachable"
touch "$SIM/m/m4-2/unreachable"
sim_hold m4-2 release-mjs-1
check "a release's round, the other serving: silent" fails texts
rm "$SIM/m/m4-2/unreachable"
touch "$SIM/m/m4-1/unreachable" "$SIM/m/m4-2/unreachable"
check "a release's round, the one serving down: texted at the first run" texts
rm "$SIM/m/m4-1/unreachable" "$SIM/m/m4-2/unreachable"
sim_hold m4-2
check "prod fine again: the text of its recovery, the streak ended" eval \
    'sim_fleet health > /dev/null && grep -q "fine again" "$SIM/texts" && [ -z "$(ls "$dots_state/failing")" ]'

# A server out of prod on another commit, free (a release killed before it put it back): health's alarm.
sim_four P0
sim_fleet leave m6-2 > /dev/null
echo N9 | tee "$SIM/m/m6-2/installed" > "$SIM/m/m6-2/running"
sim_fleet health > /dev/null
check "a free server serving another commit, out of prod: failing out.m6-2, naming its commit" \
    grep -q "m6-2 serves N9, free, yet out of prod" "$dots_state/failing/out.m6-2"

# fleet.conf is the fleet (owner 12-17): in or out is one command, and no Mac out of it holds a tunnel it names.
# Whether SERVER holds exactly TUNNEL..., and fleet.conf's servers are SERVERS.
holds() {
    local server="$1"
    shift
    [ "$(sort "$SIM/m/$server/applied" | xargs)" = "$(printf '%s\n' "$@" | sort | xargs)" ]
}
members() {
    [ "$(sed -n 's/^servers  //p' "$SIM/pc/fleet.conf")" = "$1" ]
}
# A Mac taken out by hand, still holding prod; another out holding only its own.
sim_servers P0 m4-1:a m4-2:b
sim_mini m6-1 next P0 prod
sim_mini m6-2 next P0
: > "$EVENTS"
sim_fleet health > /dev/null
check "health takes prod off a tailnet Mac out of fleet.conf, which keeps its own tunnel" holds m6-1 m6-1
check "and touches none that holds only its own" eval 'holds m6-2 m6-2 && ! grep -q "^m6-2: set" "$EVENTS"'
check "the servers keep prod" eval 'holds m4-1 prod m4-1 && holds m4-2 prod m4-2'
sim_mini m6-2 next P0 prod
touch "$SIM/m/m6-2/unreachable"
check "one that does not answer is skipped, no failure kept" eval \
    'sim_fleet health > /dev/null && holds m6-2 prod m6-2 && [ ! -e "$dots_state/failing/outsider.m6-2" ]'
# fleet remove: its prod tunnels first, kept at the floor, then its line, then trex.
sim_four P0
rm -f "$SIM/trex"
check "fleet remove, four serving: it leaves prod first, keeping its own tunnel, the floor kept" eval \
    'sim_fleet remove m6-2 && holds m6-2 m6-2 && sim_floors'
check "its fleet.conf line goes, then trex runs" eval 'members "m4-1 m6-1 m4-2" && [ "$(cat "$SIM/trex")" = run ]'
check "and the hourly join keeps it out" eval 'sim_fleet join && holds m6-2 m6-2'
sim_servers P0 m4-1:a m4-2:b
rm -f "$SIM/trex"
check "fleet remove of one of two serving: 75, nothing changed" eval \
    'status_is 75 sim_fleet remove m4-2 && holds m4-2 prod m4-2 && members "m4-1 m4-2" && [ ! -e "$SIM/trex" ]'
# fleet add: what fleet needs for it, its line, trex; then it joins like any server.
sim_mini m6-1 next P0
check "fleet add (named twice): its line once, then trex" eval \
    'script -q /dev/null env PATH="$FAKES:$PATH" HOME="$SIM/home" "$SIM/pc/fleet" add m6-1 m6-1 < /dev/null > "$SIM/out" 2>&1 &&
        members "m4-1 m4-2 m6-1" && [ "$(cat "$SIM/trex")" = run ] && holds m6-1 m6-1'
check "then it joins prod like any server" eval 'sim_fleet join && holds m6-1 prod m6-1'

finish
