#!/usr/bin/env bash
# pc/fleet on four servers in prod: serve, health and its texts, and fleet.conf's servers added and removed.
# shellcheck disable=SC2034,SC2329 # what sim.sh reads, and functions check calls
source "$(dirname "$0")/lib.sh"
source "$REPO/tests/sim.sh"
dots_state="$SIM/home/Library/Application Support/dots"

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

# An M6 is lent before an M4, even one already out of prod.
sim_four P0
sim_fleet leave m4-2 > /dev/null
check "borrow names an M6, with an M4 out of prod" eval 'sim_fleet borrow && grep -qx "m6-[12]" "$SIM/out"'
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
