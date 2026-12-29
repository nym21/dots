#!/usr/bin/env bash
# pc/t3-alive, each row of its table, with fakes for curl (which answers as the test
# says), launchctl, ps, pgrep, stat, T3's command line and the brain's ping: the real T3 is
# never asked nor restarted.
source "$(dirname "$0")/lib.sh"
calls="$TMP/calls"
mkdir -p "$TMP/bin"
fake() { cat > "$TMP/bin/$1"; chmod +x "$TMP/bin/$1"; } # NAME, its script from stdin
# (Port 1 is T3: no answer the first $SILENT times. Ports 2 and 3, the others: those in $STUCK no answer in time.)
fake curl <<EOF
#!/bin/bash
case "\$*" in
    *:1/) echo x >> "$TMP/asked"; [ "\$(grep -c '' "$TMP/asked")" -gt "\$SILENT" ] || exit 28 ;;
    *:[23]/) for port in \${STUCK:-}; do [[ "\$*" != *":\$port/" ]] || exit 28; done; exit 7 ;;
esac
EOF
fake launchctl <<EOF
#!/bin/bash
echo "launchctl \$*" >> "$calls"
[ -z "\${REFUSED:-}" ]
EOF
fake t3 <<EOF
#!/bin/bash
echo "t3 \$*" >> "$calls"
[ -z "\${REFUSED:-}" ]
EOF
fake bun <<EOF
#!/bin/bash
echo "ping \$*" >> "$calls"
EOF
fake stat <<'EOF'
#!/bin/bash
echo "${CONSOLE:-$(id -un)}"
EOF
fake pgrep <<'EOF'
#!/bin/bash
case "$*" in *serve*) [ -n "${GONE:-}" ] || echo 4242 ;; *release*) [ -n "${BUSY:-}" ] ;; esac
EOF
fake ps <<'EOF'
#!/bin/bash
case "$*" in *etime=*) echo "  ${AGE:-05:12:44}" ;; *state=,*) echo "R  99.8 1048576" ;; esac
EOF
fake lsof <<< '#!/bin/bash'

# run STATE...: from a clean home with these state files (NAME, or NAME@MINUTES ago), SILENT and the rest from the environment.
run() {
    local home="$TMP/home" file
    rm -rf "${TMP:?}/home" "$TMP/asked" "$calls"
    mkdir -p "$home/.t3/userdata/logs" "$home/.config/t3-alive" "$home/Library/Caches/t3-alive" "$home/Library/LaunchAgents"
    echo '{"time":"2026-12-28T15:08:33.793Z","delayMaxMs":2193,"utilization":0.81}' > "$home/.t3/userdata/logs/event-loop-stalls.ndjson"
    touch "$home/.t3/userdata/logs/server.trace.ndjson" "$home/.t3/userdata/logs/boot-service.log" "$calls"
    echo the-thread > "$home/.config/t3-alive/thread"
    for file; do
        [ "$file" != second ] || { echo "The one before" > "$home/Library/Caches/t3-alive/second"; continue; }
        touch -t "$(date -v-"${file#*@}"M +%Y%m%d%H%M.%S)" "$home/Library/Caches/t3-alive/${file%%@*}"
    done
    HOME="$home" PATH="$TMP/bin:$PATH" T3_ALIVE_PORT=1 T3_ALIVE_OTHERS='2 3' T3_ALIVE_PAUSE=0 "$REPO/pc/t3-alive" > "$TMP/out" 2>&1
}
restarted() { grep -q "launchctl kickstart -k gui/$(id -u)/com.t3tools.t3code.service" "$calls"; }
quiet() { [ ! -s "$calls" ]; }
said() { grep -q "$1" "$calls"; }
logged() { grep -q "$1" "$TMP/out"; }

SILENT=0 run
check "answers: nothing" quiet
SILENT=4 run
check "no answer four times: nothing" quiet
SILENT=99 run
check "no answer five times: restarted" restarted
check "  asked five times, no more" [ "$(grep -c '' "$TMP/asked")" = 5 ]
check "  what hung is in the log" logged 'state R, 99.8% of a core, 1024 MB; its event loop.*2026-12-28T15:08:33.793Z, 2193 ms'
check "  and kept" [ -s "$(echo "$TMP"/home/Library/Logs/t3-alive/*/mac.txt)" ]
check "  the first in a day: no thread told later" [ ! -e "$TMP/home/Library/Caches/t3-alive/second" ]
SILENT=99 run restarted@300
check "a second in a day: restarted" restarted
check "  and a thread told later" grep -q 'The one before' "$TMP/home/Library/Caches/t3-alive/second"
SILENT=99 run restarted@1500
check "a second after a day: no thread told later" [ ! -e "$TMP/home/Library/Caches/t3-alive/second" ]
CONSOLE=root SILENT=20 run
check "nobody logged in: nothing" quiet
AGE=09:59 SILENT=20 run
check "started under ten minutes ago: nothing" quiet
AGE=10:00 SILENT=20 run
check "started ten minutes ago: restarted" restarted
STUCK='2 3' SILENT=21 run
check "nor do the others: nothing" quiet
STUCK=2 SILENT=20 run
check "one of the others hangs too: restarted" restarted
GONE=1 SILENT=34 run
check "it isn't there, half an hour: nothing" quiet
GONE=1 SILENT=99 run
check "it isn't there, longer: started" restarted
REFUSED=1 SILENT=99 run
check "launchd refuses: loaded again, and nobody told of a restart" [ ! -e "$TMP/home/Library/Caches/t3-alive/tell" ]
check "  nor tried again within the hour" [ -e "$TMP/home/Library/Caches/t3-alive/restarted" ]
BUSY=1 SILENT=34 run
check "an update or a release, half an hour: nothing" quiet
BUSY=1 SILENT=99 run
check "an update or a release, longer: restarted" restarted
SILENT=20 run restarted@40
check "restarted 40 minutes ago: the owner told once, no restart" [ "$(grep -c '' "$calls")" = 1 ]
check "  that it didn't help" said 'ping.*T3 is not answering, though'
SILENT=20 run restarted@5 tell@5
check "restarted 5 minutes ago: nothing yet" fails said 'launchctl\|not answering, though'
SILENT=20 run restarted@200 tell@200 said@190
check "never answered since: no second restart, no second text" fails said 'launchctl\|not answering, though'
SILENT=0 run restarted@2 tell@2
check "answers after a restart: the owner told" said 'ping.*It answers since'
check "  no thread" fails said 't3 thread'
check "  once" [ ! -e "$TMP/home/Library/Caches/t3-alive/tell" ]
SILENT=0 run restarted@2 tell@2 second
check "after the second in a day: the thread told" said 't3 thread send the-thread t3-alive: T3 hung for the second time.*The one before'
REFUSED=1 SILENT=0 run restarted@2 second
check "  which waits when it can't be" [ -s "$TMP/home/Library/Caches/t3-alive/second" ]
finish
