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
server_user=mini ready_timeout=43200 fetch_timeout=3600 incomplete=''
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

# follow_job: how long a server may go unanswered.
on() { return 255; }
SECONDS=0
follow_job m4-1 "$fetch_timeout" 2> /dev/null
check "while readying, a server unanswered for an hour is let go" [ "$SECONDS" -ge 3600 ] && [ "$SECONDS" -lt 7200 ]
SECONDS=0
follow_job m4-1 2> /dev/null
check "otherwise after 12 hours" [ "$SECONDS" -ge 43200 ]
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
    '[ "$(grep -cE "^m[46]-2 .nice -n 10 [^ ]*/ship fetch.\$" "$SIM/fetched")" = 2 ] && [ "$(($(wc -l < "$SIM/fetched")))" = 2 ]'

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
check "fleet records prod's commit and its previous at the flip" \
    eval '[ "$(cat "$SIM/home/Library/Application Support/dots/prod")" = "N1 P0" ]'
check "the pair that left prod keeping its version, the way back" eval '[ "$(cat "$SIM/m/m4-1/running")" = P0 ]'
check "and the floors kept throughout" sim_floors
check "prod's cache purged once, after the flip" eval \
    '[ "$(grep -cx prod "$SIM/purges")" = 1 ] && [ ! -e "$SIM/premature-purges" ]'
check "fleet floor prints fleet.conf's floor" eval 'sim_fleet floor && [ "$(cat "$SIM/out")" = 2 ]'
check "fleet role names the new roles" eval \
    'sim_fleet role && [ "$(sort "$SIM/out" | xargs)" = "m4-1 next m4-2 prod m6-1 next m6-2 prod" ]'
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
# What brain's fleet-build/release.sh reads of fleet status (status_now, not_ready):
# it exits 0 with a server unreachable, each given server on its own line as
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

# A release's own hold on a next server, named in FLEET_HOLDER.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
mkdir -p "$SIM/home/Developer/brain/bin"
printf '#!/bin/bash\ncase "$1" in status) echo "held: release-1 since 2026-11-23T09:08:14Z (9 min)" ;; take) echo "$2" >> "$SIM/takes"; exit 75 ;; esac\n' \
    > "$SIM/home/Developer/brain/bin/m6-2-lock"
chmod +x "$SIM/home/Developer/brain/bin/m6-2-lock"
check "a hold named in FLEET_HOLDER is fleet's own: its pair takes prod, the lock not taken" eval \
    'FLEET_HOLDER=release-1 sim_fleet update && grep -qx prod "$SIM/m/m6-2/applied" && [ ! -e "$SIM/takes" ] && sim_final "m4-2 m6-2" P0 && sim_floors'

# The pair out of prod restarts at once, each let go once it serves: m6-2 re-indexes
# three times as long, and the locks log their takes and releases as events.
# (sleep does nothing here: m4-2's polls outlast the start of m6-2's job.)
# (HOLDER: a hold each lock starts with.)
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
    [ -z "${1:-}" ] || for server in m4-2 m6-2; do echo "$1" > "$SIM/lock-$server"; done
}
sim_locks
line() { grep -n "$1" "$EVENTS" | head -1 | cut -d : -f 1; }
check "both next servers restart before either serves again" eval \
    'sim_fleet update && sim_final "m4-1 m6-1" N1 && sim_floors &&
     [ "$(line "^m6-2: restart")" -lt "$(line "^m4-2: serving again")" ] && [ "$(line "^m4-2: restart")" -lt "$(line "^m6-2: serving again")" ]'
check "m4-2, serving first, is let go before m6-2 serves; both let go once" eval \
    '[ "$(line "^m4-2: hold of fleet-auto ends")" -lt "$(line "^m6-2: serving again")" ] &&
     [ "$(grep -c "hold of fleet-auto ends" "$EVENTS")" = 2 ] && [ ! -s "$SIM/lock-m4-2" ] && [ ! -s "$SIM/lock-m6-2" ]'
sim_locks release-1
check "a release's holds stay through its restarts" eval \
    'FLEET_HOLDER=release-1 sim_fleet update && sim_final "m4-1 m6-1" N1 && ! grep -q "hold of" "$EVENTS" &&
     [ "$(cat "$SIM/lock-m4-2")" = release-1 ] && [ "$(cat "$SIM/lock-m6-2")" = release-1 ]'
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
    'sim_fleet role && [ "$(sort "$SIM/out" | xargs)" = "m4-1 prod m4-2 next m6-1 prod m6-2 next" ]'
: > "$EVENTS"
check "a join after a bench, under the bench's hold: in prod" eval \
    'FLEET_HOLDER=bench sim_fleet join m6-2 && sim_final "m4-1 m6-1 m6-2" P0 && sim_floors'
sim_hold m6-2
check "and one under another's: in prod" eval 'FLEET_HOLDER=seat sim_fleet join m4-2 && sim_final "m4-1 m6-1 m4-2 m6-2" P0'
check "a join of a server held by another: refused (1), said" eval \
    'sim_fleet leave m6-2 && sim_hold m6-2 bench && status_is 1 sim_fleet join m6-2 && grep -q "held (bench)" "$SIM/out"'
sim_hold m4-2
sim_hold m6-2
sim_fleet tunnels > /dev/null
sim_fleet leave m6-2 > /dev/null
echo N9 > "$SIM/m/m6-2/installed"
echo N9 > "$SIM/m/m6-2/running"
check "a join of a server on another commit: refused (1), said" eval \
    'status_is 1 sim_fleet join m6-2 && grep -q "not prod.s" "$SIM/out" && ! grep -qx prod "$SIM/m/m6-2/applied"'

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
check "fleet join with none named takes nobody out and makes no flip that is due: prod stays on P0, never mixed" eval \
    'sim_fleet join && grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m6-1/applied" &&
     ! grep -qx prod "$SIM/m/m4-2/applied" && sim_one_version'
sim_four P0
sim_fleet leave m6-2 > /dev/null
mkdir -p "$SIM/home/Developer/brain/bin"
printf '#!/bin/bash\n[ "$1" != status ] || printf "free\\nin line: seat\\n"\n' > "$SIM/home/Developer/brain/bin/m6-2-lock"
chmod +x "$SIM/home/Developer/brain/bin/m6-2-lock"
check "a server someone waits for stays out: fleet join m6-2 says who, 0; the hourly join leaves it too" eval \
    'sim_fleet join m6-2 && grep -q "seat waits for it" "$SIM/out" && ! grep -qx prod "$SIM/m/m6-2/applied" &&
     sim_fleet join && ! grep -qx prod "$SIM/m/m6-2/applied"'
sim_four P0
sim_fleet leave m6-2 > /dev/null
mkdir -p "$dots_state/fleet.lock"
echo $$ > "$dots_state/fleet.lock/pid"
# (Even out, it is read under the lock: the run holding it may be a join putting it back.)
check "a leave of a server out of prod while another fleet run holds fleet's lock: 3, busy" status_is 3 sim_fleet leave m6-2
rm -rf "${dots_state:?}/fleet.lock"
check "and once that run ends: 0, said" eval 'sim_fleet leave m6-2 && grep -q "m6-2 is out of prod" "$SIM/out"' 

# One off, a release one server at a time: the two commits serve together while FLEET_BESIDE names them.
sim_four P0
: > "$SIM/m/m4-1/unreachable"
echo 1 > "$SIM/m/m4-1/down"
on_new() { # SERVER FLEET_COMMAND...: out of prod, installed, back
    local server="$1"
    shift
    sim_fleet leave "$server" && sim_install P1 "$server" && echo P1 > "$SIM/m/$server/running" && echo P1 > "$SIM/pin.prod" && sim_fleet "$@"
}
in_prod() { [ "$(tail -n 1 "$EVENTS" | sed 's/.*prod: //')" = "$1" ] && sim_floors; }
export FLEET_BESIDE='P0 P1'
check "one off: the first on the new commit joins the two on the old" eval 'on_new m6-2 tunnels && in_prod "m4-2@P0 m6-1@P0 m6-2@P1"'
unset FLEET_BESIDE
check "without FLEET_BESIDE nothing moves: no leave (75), join or flip" eval \
    'status_is 75 sim_fleet leave m4-2 && sim_fleet join && sim_fleet tunnels && in_prod "m4-2@P0 m6-1@P0 m6-2@P1"'
export FLEET_BESIDE='P0 P1'
check "with it the second goes the same way, two serving throughout" eval 'on_new m4-2 tunnels && in_prod "m4-2@P1 m6-1@P0 m6-2@P1"'
unset FLEET_BESIDE
: > "$SIM/purges"
check "then the last, without it; prod's cache is purged as the old commit leaves" eval \
    'sim_fleet leave m6-1 && [ -s "$SIM/purges" ] && on_new m6-1 join m6-1 && in_prod "m4-2@P1 m6-1@P1 m6-2@P1"'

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
check "fewer than the floor is refused, nothing changed" eval '! sim_fleet serve m4-2 && in_prod "m4-2@P1 m6-2@P1"'
echo 9 > "$SIM/m/m6-1/down"
check "and so is one that does not serve" eval '! sim_fleet serve m4-2 m6-1 && in_prod "m4-2@P1 m6-2@P1"'

# Each server's keep, as its ship status line ends (brain's install-mini.sh), judged by fleet status and health against
# prod's previous, recorded at the flip, and a quarter of the volume's free space.
sim_four P0
echo "P0 PP" > "$dots_state/prod"
for server in m4-1 m6-1 m4-2 m6-2; do echo ", keeps PP 0h 1.0 GiB unshared" > "$SIM/m/$server/keep"; done
echo ", keeps C9 0h 1.0 GiB unshared" > "$SIM/m/m6-1/keep"
echo ", keeps PP 0h 1.0 GiB unshared, second copy plugins.aside" > "$SIM/m/m4-2/keep"
echo ", keeps PP 2d 120.5 GiB unshared" > "$SIM/m/m6-2/keep"
echo 400Gi > "$SIM/m/m6-2/free"
sim_fleet status
check "fleet status says each keep: its commit, age and unshared size" grep -q "^m4-1 .*, keeps PP 0h 1.0 GiB unshared$" "$SIM/out"
check "loudly a server at prod's commit keeping another than prod's previous" \
    grep -q "!! m6-1 runs prod's P0 but keeps C9, not prod's previous PP" "$SIM/out"
check "loudly a second copy of the data beside the keep" grep -q "!! m4-2 holds a second copy of its data beside its keep: plugins.aside" "$SIM/out"
check "loudly a keep over a quarter of its volume's free space" \
    grep -q "!! m6-2's keep holds 120.5 GiB of its own, over a quarter of the 400.0 GiB free on its volume" "$SIM/out"
sim_fleet health > /dev/null
check "and health keeps the three failing, the good keep fine" eval \
    '[ -e "$dots_state/failing/keep.m6-1" ] && [ -e "$dots_state/failing/keep.m4-2" ] && [ -e "$dots_state/failing/keep.m6-2" ] &&
     [ ! -e "$dots_state/failing/keep.m4-1" ]'
echo 1.2Ti > "$SIM/m/m6-2/free"
sim_fleet status
check "a keep that grew for 2.8 days (120.5 GiB at 1.8 an hour) with 1.2 TiB free: fine" \
    eval '! grep -q "!! m6-2" "$SIM/out"'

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

# A server out of prod on another commit, free (a release killed before it put it back): health's alarm.
sim_four P0
sim_fleet leave m6-2 > /dev/null
echo N9 | tee "$SIM/m/m6-2/installed" > "$SIM/m/m6-2/running"
sim_fleet health > /dev/null
check "a free server serving another commit, out of prod: failing out.m6-2, naming its commit" \
    grep -q "m6-2 serves N9, free, yet out of prod" "$dots_state/failing/out.m6-2"

finish
