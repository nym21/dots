#!/usr/bin/env bash
# pc/fleet update against a fetch that never ends: a minute of its own, beside the others.
# shellcheck disable=SC2034,SC2329 # what sim.sh reads, and functions check calls
source "$(dirname "$0")/lib.sh"
source "$REPO/tests/sim.sh"

# A fetch that never ends, though its server answers, is let go at its
# deadline (a minute here, as the fake sleep waits for nothing).
sim_setup P0 N0
touch "$SIM/m/m6-2/fetch_stalls"
sed -i '' 's/^fetch_deadline=.*/fetch_deadline=60/' "$SIM/pc/fleet"
check "a next server whose fetch never ends is left as it is, the run fails, the reason named, prod untouched" eval \
    '! sim_fleet update && grep -qx "  m6-2: its job did not end within 1 minutes; stopped it." "$SIM/out" && [ "$(cat "$SIM/m/m6-2/job")" = 124 ] && grep -qx m6-2 "$SIM/m/m6-2/applied" &&
     grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m6-1/applied" && sim_floors'

finish
