#!/usr/bin/env bash
# The readers of pc/fleet.conf's server list besides fleet itself: pc/trex,
# which makes each server a Rex host, and setup's missing_steps, which
# says what fleet init still lacks. Both on the step-2 fleet.conf (a servers
# line, then floor and role), with ssh, rex and the keychain faked.
# shellcheck disable=SC2034,SC2329 # read by the code under test, and stand-ins
source "$(dirname "$0")/lib.sh"
servers="$(awk '$1 == "servers" { $1 = ""; print }' "$REPO/pc/fleet.conf" | xargs)"

# pc/trex: a copy beside the real fleet.conf, on a Rex home with one server at
# an old endpoint, one gone from fleet.conf and a host of the user's.
mkdir -p "$TMP/pc" "$TMP/bin"
cp "$REPO/pc/trex" "$REPO/pc/fleet.conf" "$TMP/pc/"
cat > "$TMP/bin/rex" << EOF
#!/bin/bash
[ "\$1 \$2" = "hosts list" ] || { echo "\$*" >> "$TMP/rex.calls"; exit; }
echo '{"hosts":[{"host":{"label":"${servers%% *}","endpoints":["http://127.0.0.1:7401"]}},
    {"host":{"label":"gone-1","endpoints":["ssh://mini@gone-1"]}},{"host":{"label":"mine","endpoints":["ssh://me@mine"]}}]}'
EOF
chmod +x "$TMP/bin/rex"
PATH="$TMP/bin:$PATH" sh "$TMP/pc/trex" > /dev/null 2>&1
for s in $servers; do
    if [ "$s" = "${servers%% *}" ]; then echo "hosts edit $s --endpoint ssh://mini@$s"; else echo "hosts add $s ssh://mini@$s --icon macmini"; fi
done > "$TMP/rex.expected"
echo "hosts remove gone-1" >> "$TMP/rex.expected"
check "trex makes each server of fleet.conf's servers line a Rex host over SSH, and removes only the one gone" \
    cmp "$TMP/rex.calls" "$TMP/rex.expected"

# missing_steps: every server has its own tunnel, its password and its Rex
# host, so it asks nothing of fleet init.
eval "$(sed -n '/^missing_steps() {/,/^}/p' "$REPO/shared/setup.sh")"
SHARED_DIR="$TMP/shared"
mkdir -p "$SHARED_DIR"
cp "$REPO/pc/fleet.conf" "$TMP/pc/fleet.conf"
for s in $servers; do echo "$s token"; done > "$TMP/pc/.tunnels"
FLEET_HEALTH_STAMP="$TMP/stamp"
date +%s > "$FLEET_HEALTH_STAMP"
ssh() { echo 'successfully authenticated'; }
ls() { :; }
claude() { echo '{"loggedIn":true}'; }
fdesetup() { return 1; }
sysadminctl() { echo 'Automatic login user'; }
tailscale() { echo '{"BackendState":"Running"}'; }
cf() { echo '{"authenticated":true}'; }
security() { case "$*" in *"dots fleet m"[46]-[12]) return 0 ;; esac; return 1; }
rex() { printf '{"hosts":[%s]}\n' "$(for s in $servers; do printf '{"host":{"label":"%s"}},' "$s"; done | sed 's/,$//')"; }
missing_steps > "$TMP/missing.out" 2>&1
check "setup asks nothing of fleet init when every server of the servers line has what it needs" \
    lacks 'Run fleet init' "$TMP/missing.out"

finish
