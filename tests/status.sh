#!/usr/bin/env bash
# server/status.sh --check: its exits, run on the counts it computes, set here.
# shellcheck disable=SC2016,SC2034,SC2329 # the counts status.sh's check reads, set in its eval; SC2329: stand-ins it calls
source "$(dirname "$0")/lib.sh"
block="$(sed -n '/^if \[ "\$check" -eq 1 \]; then/,/^fi$/p' "$REPO/server/status.sh")"
CRASH_LOG=/dev/null

# The exit of the check with the counts given as NAME=VALUE....
exits() {
    (
        down='' gone=''
        eval "$*"
        check=1
        eval "$block"
        exit 99
    )
    echo $?
}
up='workloads=3 names="prod m4-1" ready=2'

check "serving at the tip: 0" [ "$(exits "$up behind=0")" = 0 ]
check "every tunnel connected, 12 blocks behind: 3" [ "$(exits "$up behind=12")" = 3 ]
check "Bitview not answering: 1" [ "$(exits "$up behind=''")" = 1 ]
check "a tunnel not connected: 1" [ "$(exits 'workloads=3 names="prod m4-1" ready=1 behind=12')" = 1 ]
check "a workload down: 1" [ "$(exits 'workloads=2 names="prod m4-1" ready=2 behind=0 down=" bitviewd"')" = 1 ]
# The line ship status prints, as fleet status relays it ("SERVER ROLE LINE"),
# read by brain's fleet-build/release.sh (not_ready, systems): a pending
# restart says "restart pending", and macOS and Core read as there.
# (Its data dir here: $TMP/bitview.)
line_block="$(sed -n '/^short() {/,/log -1 --format=%h)" "$(kept)"$/p' "$REPO/server/status.sh" | sed "s|/Volumes/External/bitview|$TMP/bitview|g")"
status_line() { # INSTALLED-COMMIT RUNNING-COMMIT
    (
        local installed_commit=$1
        installed_build() { printf 'bitviewd v1.0.0 (https://x/mono?rev=%s#%s):\n' "$installed_commit" "$installed_commit"; }
        sw_vers() { echo 27.2; }
        bitcoind() { echo 'Bitcoin Core daemon version v32.1.0'; }
        rex() { :; }
        df() { :; }
        git() { echo abc1234; }
        RUNNING_DIR="$TMP" SERVER_DIR="$TMP" HOME="$TMP" mode=next workloads=3 names=m4-2 ready=1 behind=0 down='' crashes=''
        printf 'bitviewd v1.0.0 (https://x/mono?rev=%s#%s):\n' "$2" "$2" > "$TMP/bitviewd"
        eval "$line_block"
    )
}
a=$(printf 'a%.0s' {1..40}) b=$(printf 'b%.0s' {1..40})
pending="m4-2   next $(status_line "$b" "$a")"
serving="m4-2   next $(status_line "$a" "$a")"
check "release.sh reads a pending restart" [ "$(awk '/restart pending/ { print $1, "restart pending"; next } $3 == "unreachable" { print $1, "unreachable" }' <<< "$pending")" = "m4-2 restart pending" ]
check "release.sh reads a server serving what is installed as ready" [ -z "$(awk '/restart pending/ { print $1; next } $3 == "unreachable" { print $1 }' <<< "$serving")" ]
check "release.sh reads macOS and Core" [ "$(sed -nE 's/^([^ ]+) .*, macOS ([^ ,(]+).*, Core ([^ ,]+),.*/\1 macOS \2, Core \3/p' <<< "$pending")" = "m4-2 macOS 27.2, Core v32.1.0" ]
# A keep (brain's install-mini.sh): its commit, age and unshared size last, from private-size (faked: 1 GiB), and a
# second copy beside it said.
mkdir -p "$TMP/.config/dots" "$TMP/.cache/dots" "$TMP/bitview/plugins.previous" "$TMP/bitview/plugins.aside"
echo "$b" > "$TMP/.config/dots/previous"
printf '#!/bin/sh\necho 1073741824\n' > "$TMP/.cache/dots/private-size"
chmod +x "$TMP/.cache/dots/private-size"
kept="m4-2   next $(status_line "$a" "$a")"
check "the line ends with the keep's commit, age and unshared size, and a second copy" \
    eval '[ "${kept##*, dots abc1234}" = ", keeps bbbbbbbb 0h 1.0 GiB unshared, second copy plugins.aside" ]'
check "release.sh still reads it: ready, macOS and Core" eval \
    '[ -z "$(awk "/restart pending/ { print \$1 }" <<< "$kept")" ] && [ "$(sed -nE "s/^([^ ]+) .*, macOS ([^ ,(]+).*, Core ([^ ,]+),.*/\1 macOS \2, Core \3/p" <<< "$kept")" = "m4-2 macOS 27.2, Core v32.1.0" ]'
# A build of private-size cut short (cc writing its output, then failing) leaves nothing in its place, so the next
# status builds it again and reads the size.
rm -f "$TMP/.cache/dots/private-size"
touch -t 202601010000 "$TMP/private-size.c"
cc() { local out=''; while [ $# -gt 0 ]; do [ "$1" != -o ] || out=$2; shift; done; echo partial > "$out"; return 1; }
status_line "$a" "$a" > /dev/null
cc() { local out=''; while [ $# -gt 0 ]; do [ "$1" != -o ] || out=$2; shift; done; printf '#!/bin/sh\necho 1073741824\n' > "$out"; chmod +x "$out"; }
kept="m4-2   next $(status_line "$a" "$a")"
check "a private-size build cut short leaves nothing in place: the next status builds it and reads the size" \
    eval '[ "${kept##*, dots abc1234}" = ", keeps bbbbbbbb 0h 1.0 GiB unshared, second copy plugins.aside" ]'
finish
