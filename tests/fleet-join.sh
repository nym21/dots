#!/usr/bin/env bash
# pc/fleet on four servers in prod: a hold's leave, and the join that puts a server back.
# shellcheck disable=SC2034,SC2329 # what sim.sh reads, and functions check calls
source "$(dirname "$0")/lib.sh"
source "$REPO/tests/sim.sh"
dots_state="$SIM/home/Library/Application Support/dots"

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

finish
