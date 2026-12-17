#!/usr/bin/env bash
# The readers of pc/fleet.conf's server list besides fleet itself: pc/trex,
# which keeps a Rex forward to each server, and setup's missing_steps, which
# says what fleet init still lacks. Both on the step-2 fleet.conf (a servers
# line, then floor and role), with launchctl, ssh, nc, rex and the keychain
# faked, and HOME in the scratch directory.
# shellcheck disable=SC2034,SC2329 # read by the code under test, and stand-ins
source "$(dirname "$0")/lib.sh"
servers="$(awk '$1 == "servers" { $1 = ""; print }' "$REPO/pc/fleet.conf" | xargs)"

# pc/trex: a copy beside the real fleet.conf, each server's forward running
# with settings of its own and one to a server gone from fleet.conf.
mkdir -p "$TMP/pc" "$TMP/bin" "$TMP/home/Library/LaunchAgents" "$TMP/home/Library/Application Support/trex"
cp "$REPO/pc/trex" "$REPO/pc/fleet.conf" "$TMP/pc/"
port=7401
for server in $servers gone-1; do
    echo "<plist>old $server</plist>" > "$TMP/home/Library/LaunchAgents/com.local.trex.$server.plist"
    echo "$server $port" >> "$TMP/home/Library/Application Support/trex/ports"
    port=$((port + 1))
done
# (launchctl bootstrap brings a forward's port up, which nc then finds.)
cat > "$TMP/bin/launchctl" << EOF
#!/bin/bash
case "\$1" in
    bootout) echo "\$2" >> "$TMP/booted-out" ;;
    bootstrap) port="\$(sed -n 's/.*127\.0\.0\.1:\([0-9]*\):.*/\1/p' "\$3" | head -n 1)"; touch "$TMP/up.\$port" ;;
    print) exit 1 ;;
esac
EOF
printf '#!/bin/bash\nfor a; do :; done\n[ -e "%s/up.$a" ]\n' "$TMP" > "$TMP/bin/nc"
printf '#!/bin/bash\nexit 0\n' > "$TMP/bin/ssh"
printf '#!/bin/bash\n[ "$1 $2" != "hosts list" ] || echo "{\\"hosts\\":[]}"\n' > "$TMP/bin/rex"
printf '#!/bin/bash\n' > "$TMP/bin/sleep"
chmod +x "$TMP/bin/"*
HOME="$TMP/home" PATH="$TMP/bin:$PATH" sh "$TMP/pc/trex" > "$TMP/trex.out" 2>&1
check "trex keeps a forward to each server of fleet.conf's servers line, and stops only the one to a server gone" eval \
    'grep -qx "gone-1: stopped" "$TMP/trex.out" && ! grep -q "^m[46]-[12]: stopped" "$TMP/trex.out" &&
     for s in $servers; do [ -e "$TMP/home/Library/LaunchAgents/com.local.trex.$s.plist" ] || exit 1; done'

# missing_steps: every server has its own tunnel, its password and its Rex
# forward, so it asks nothing of fleet init.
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
