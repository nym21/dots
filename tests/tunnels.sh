#!/usr/bin/env bash
# server/tunnels.sh, alone and as Bitview's loop (workloads.sh) runs it. Alone:
# taking its token file, set's leave and join, while serving and while
# waiting, one tunnel's crash, a stray cloudflared reaped, bitcoind ending and
# a hung Bitview, a start after a crash, a hangup, and the transition log. In
# the loop: a stop, interrupted midway, sends Bitview TERM only once every
# tunnel has ended; Bitview killed, its loop killed or the tunnels' own
# process killed takes them down within seconds; stop tunnels keeps them down
# until start, which has them serve at once, and a stop while they wait to
# start again starts none. With a stand-in cloudflared that only waits, and
# once told to stop, ends half a second later, as one finishing its last
# requests, a stand-in Bitview answering 200 to each request, both writing
# their starts and ends in $TMP/events in order, and fakes for what else they
# ask of the mini. Every script runs on
# /bin/bash, macOS's own 3.2, the minis' only one. Only the test's own
# processes are ended, by their pids.
# shellcheck disable=SC2016,SC2034,SC2086 # ON_EXIT, expanded when it runs; the list counted by its words
source "$(dirname "$0")/lib.sh"
if ! command -v cc >/dev/null; then
    echo "  skipped: no C compiler for the stand-in cloudflared"
    exit 0
fi
mkdir -p "$TMP/bin" "$TMP/server" "$TMP/home"
cp "$REPO/server/tunnels.sh" "$TMP/server/"
events="$TMP/events"
cat > "$TMP/cloudflared.c" <<'EOF'
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <unistd.h>
// TERM caught, the rest at their default, as cloudflared's Go runtime has
// them: a hangup ends it. (In sigwait, macOS ended it on no hangup.)
static volatile sig_atomic_t stop;
static void term(int signal) {
    stop = 1;
}
int main(void) {
    char pid[16];
    sigset_t term_only, none;
    int events = open(EVENTS, O_WRONLY | O_APPEND | O_CREAT, 0600);
    int pids = open(PIDS, O_WRONLY | O_APPEND | O_CREAT, 0600);
    sigemptyset(&none);
    sigemptyset(&term_only);
    sigaddset(&term_only, SIGTERM);
    sigprocmask(SIG_BLOCK, &term_only, 0);
    signal(SIGTERM, term);
    write(pids, pid, snprintf(pid, sizeof pid, "%d\n", getpid()));
    write(events, "cf-start\n", 9);
    while (!stop) sigsuspend(&none);
    usleep(access(SLOW, F_OK) == 0 ? 5000000 : 500000);
    write(events, "cf-end\n", 7);
    return 0;
}
EOF
cc -DSLOW="\"$TMP/slow\"" -DEVENTS="\"$events\"" -DPIDS="\"$TMP/cloudflared.pids\"" -o "$TMP/bin/cloudflared" "$TMP/cloudflared.c"
# Listens on the port given, or one of its choosing, which it prints.
cat > "$TMP/bitviewd.c" <<'EOF'
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>
static int events;
static void term(int signal) {
    write(events, "bitviewd-term\n", 14);
    _exit(0);
}
int main(int argc, char **argv) {
    struct sockaddr_in address = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    socklen_t length = sizeof address;
    char request[1024];
    int listener = socket(AF_INET, SOCK_STREAM, 0), connection, on = 1;
    events = open(EVENTS, O_WRONLY | O_APPEND | O_CREAT, 0600);
    signal(SIGTERM, term);
    setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
    address.sin_port = htons(argc > 1 ? atoi(argv[1]) : 0);
    if (bind(listener, (struct sockaddr *)&address, length) != 0) return 2;
    listen(listener, 16);
    getsockname(listener, (struct sockaddr *)&address, &length);
    printf("%d\n", ntohs(address.sin_port));
    fflush(stdout);
    while ((connection = accept(listener, 0, 0)) >= 0) {
        read(connection, request, sizeof request);
        write(connection, "HTTP/1.0 200 OK\r\n\r\n", 19);
        close(connection);
    }
    return 1;
}
EOF
cc -DEVENTS="\"$events\"" -o "$TMP/bitviewd" "$TMP/bitviewd.c"
"$TMP/bitviewd" > "$TMP/port" &
bitviewd=$!
for _ in $(seq 1 100); do [ -s "$TMP/port" ] && break; sleep 0.1; done
[ -s "$TMP/port" ] || { echo "FAIL the test's bitviewd did not start (cc build above)"; exit 1; }
BITVIEW_PORT="$(cat "$TMP/port")"
export BITVIEW_PORT
# Bitview's own requests reach the stand-in; cloudflared's /ready says
# connected.
cat > "$TMP/bin/curl" <<'EOF'
#!/bin/bash
case "${*: -1}" in
    */api/server/sync) printf '{"blocks_behind":0}\n200' ;;
    */ready) printf '{"status":200,"readyConnections":1}' ;;
    *) exec /usr/bin/curl "$@" ;;
esac
EOF
cat > "$TMP/bin/lsof" <<'EOF'
#!/bin/bash
pid=''
while [ $# -gt 0 ]; do [ "$1" != -p ] || pid="$2"; shift; done
printf 'p%s\nf3\nn127.0.0.1:%s\n' "$pid" $((20000 + pid % 1000))
EOF
# A stand-in bitcoind, its pid in $TMP/bitcoind.
sleep 600 &
bitcoind=$!
echo "$bitcoind" > "$TMP/bitcoind"
# workloads.sh pid, while tunnels.sh runs alone: the tunnels, and Bitcoin Core
# while its stand-in lives.
cat > "$TMP/server/workloads.sh" <<EOF
#!/bin/bash
case "\$2" in
    tunnels) exec /usr/bin/pgrep -f "$TMP/server/tunnels\\.sh\$" ;;
    bitcoind) kill -0 "\$(cat "$TMP/bitcoind")" 2>/dev/null || exit 2; cat "$TMP/bitcoind" ;;
esac
EOF
# The stand-in cloudflareds that run, by the pids they recorded, each checked
# to be one still (its arguments name $TMP), and pkill ending them alone: this
# Mac's own are not the test's.
touch "$TMP/cloudflared.pids"
cat > "$TMP/bin/stand-ins" <<EOF
#!/bin/bash
while read -r pid; do
    case "\$(ps -o command= -p "\$pid")" in *"$TMP/"*) echo "\$pid" ;; esac
done < "$TMP/cloudflared.pids"
EOF
printf '#!/bin/bash\npids="$(%s)"\n[ -n "$pids" ] && kill $pids\n' "$TMP/bin/stand-ins" > "$TMP/bin/pkill"
ln -s /bin/bash "$TMP/bin/bash"
printf '#!/bin/bash\necho >> %s/asked\necho %s\n' "$TMP" "'{\"Self\":{\"DNSName\":\"m4-1.tail.ts.net.\"}}'" > "$TMP/bin/tailscale"
chmod +x "$TMP"/bin/* "$TMP"/server/*.sh
export HOME="$TMP/home" PATH="$TMP/bin:$PATH"
script="$TMP/server/tunnels.sh"
log="$HOME/Library/Logs/dots/tunnels.log"
# PID and every process under it.
tree() {
    local child
    echo "$1"
    for child in $(/usr/bin/pgrep -P "$1"); do tree "$child"; done
}
# What a failing check may leave running: every process under this test, a
# killed loop's orphans, the stand-ins.
end_all() {
    local pid pids
    pids="$(tree $$ | tail -n +2)"
    for pid in ${orphans:-}; do pids="$pids $(tree "$pid")"; done
    kill -CONT $pids 2>/dev/null
    pids="$pids $(stand-ins)"
    kill $pids 2>/dev/null
}
ON_EXIT='end_all'

tokens() {
    printf '%s\n' "$@"
}
# The workload's cloudflareds, and how many.
tunnels() {
    /usr/bin/pgrep -P "$workload" -x cloudflared | sort | tr '\n' ' '
}
count() {
    local list
    list="$(tunnels)"
    set -- $list
    echo "$#"
}
# Wait until COMMAND... holds, run anew each tenth of a second, for up to 15
# seconds.
until_true() {
    for _ in $(seq 1 150); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.1
    done
    return 1
}
ready_count() {
    "$script" state | grep -c ' ready$'
}

check "set writes the token file while no workload runs" eval 'tokens "prod tok-prod" "next tok-next" "m4-1 tok-own" | "$script" set prod next m4-1'
"$TMP/bin/cloudflared" &
stray=$!
"$script" > "$TMP/workload.log" 2>&1 &
workload=$!
check "tunnels.sh runs on /bin/bash" until_true eval '/usr/sbin/lsof -a -p "$workload" -d txt -Fn | grep -qx n/bin/bash'
check "a cloudflared a killed workload left is stopped" until_true eval '! kill -0 "$stray" 2>/dev/null'
check "it starts a tunnel for each token" until_true eval '[ "$(count)" -eq 3 ]'
check "and says each is ready" until_true eval '[ "$(ready_count)" -eq 3 ]'
check "the log has each connected" until_true eval '[ "$(grep -c " connected$" "$log")" -eq 3 ]'
before="$(tunnels)"
kill -HUP $before
sleep 0.5
check "a hangup, as of its loop's Rex block, ends no cloudflared" [ "$(tunnels)" = "$before" ]

check "set returns once the tunnels dropped have ended" eval 'tokens "m4-1 tok-own" | "$script" set m4-1'
check "only the own tunnel is left" [ "$(count)" -eq 1 ]
own="$(tunnels)"
own="${own% }"
check "the own tunnel keeps its process" contains "$before" "$own"
check "the log has prod lost" grep -q ' m4-1 prod lost$' "$log"

check "set returns once those gained are ready" eval 'tokens "prod tok-prod" "next tok-next" "m4-1 tok-own" | "$script" set prod next m4-1'
check "so all three are ready by then" [ "$(ready_count)" -eq 3 ]
check "a set missing a token fails" fails eval 'tokens "prod tok-prod" | "$script" set prod next m4-1'
check "and changes nothing" [ "$(wc -l < "$TMP/server/.tokens")" -eq 3 ]

prod="$(tunnels)"
kill -9 "$(/usr/bin/pgrep -n -P "$workload" -x cloudflared)"
check "a cloudflared that exits is lost alone" until_true eval '[ "$(ready_count)" -eq 2 ]'
kept="$(tunnels)"
set -- $kept
check "the others keep their processes" [ "$#" -eq 2 ] && contains "$prod" "$1" && contains "$prod" "$2"
check "it starts again 10 seconds later" until_true eval '[ "$(ready_count)" -eq 3 ]'
kill -9 "$(/usr/bin/pgrep -n -P "$workload" -x cloudflared)"
until_true eval '[ "$(ready_count)" -eq 2 ]'
start=$SECONDS
tokens "prod tok-prod" "next tok-next" "m4-1 tok-own" | "$script" set prod next m4-1
check "set returns at once while a tunnel it keeps is down" [ $((SECONDS - start)) -lt 5 ]
until_true eval '[ "$(ready_count)" -eq 3 ]'

kill "$bitcoind"
wait "$bitcoind" 2>/dev/null
check "bitcoind ending while bitviewd runs takes them down" until_true grep -q "tunnels down: bitcoind ended" "$log"
check "and they wait" until_true eval '"$script" state | grep -qx waiting'
check "set returns once a drop is taken while waiting" eval 'tokens "m4-1 tok-own" | "$script" set m4-1 2>/dev/null'
check "which it has taken by then" [ "$("$script" state | tail -n +3 | xargs)" = "m4-1 lost" ]
sleep 600 &
bitcoind=$!
echo "$bitcoind" > "$TMP/bitcoind"
check "they serve again with a new one" until_true eval '[ "$(ready_count)" -eq 1 ]'
kill -STOP "$bitviewd"
hung=$SECONDS
check "a hung Bitview takes them down within 3 seconds" until_true grep -q "tunnels down: Bitview left /health unanswered" "$log"
check "(in time)" [ $((SECONDS - hung)) -le 3 ]
kill -CONT "$bitviewd"
check "they serve again once it answers" until_true eval '[ "$(ready_count)" -eq 1 ]'
rm -f "$TMP/asked"
check "note logs who stopped a server" eval '"$script" note bitviewd stop: test && tail -1 "$log" | grep -q " bitviewd stop: test$"'
check "without asking the tailnet" [ ! -e "$TMP/asked" ]

check "set to nothing" eval '"$script" set < /dev/null'
kill -9 "$workload"
wait "$workload" 2>/dev/null
touch -t 202611161200 "$HOME/.config/dots/running/tunnels"
"$script" >> "$TMP/workload.log" 2>&1 &
workload=$!
check "started after a crash, it logs all lost when the crash left its state" until_true grep -q '^2026-11-16T..:00:00Z m4-1 \* lost$' "$log"
sleep 2
check "and runs with no tunnel" kill -0 "$workload"

kill -TERM "$workload"
wait "$workload" 2>/dev/null
check "stopped, it stops its tunnels" [ -z "$(stand-ins)" ]
# A hung Bitview whose accept queue is full: a connect to it may block for over a
# minute (cut short), or connect and die of SIGPIPE on the write (macOS): either
# way the workload lives on and says it waits.
kill -STOP "$bitviewd"
perl -MIO::Socket::INET -e '$| = 1; my @s = map { IO::Socket::INET->new(PeerAddr => "127.0.0.1:$ARGV[0]", Blocking => 0) } 1 .. 64; print "full\n"; sleep 600' "$BITVIEW_PORT" > "$TMP/filler" &
filler=$!
until_true grep -q full "$TMP/filler"
sleep 1
"$script" > "$TMP/hung.log" 2>&1 &
workload=$!
sleep 6
check "with Bitview's accept queue full, it says within 6 seconds that it waits" grep -q '^Waiting for Bitview' "$TMP/hung.log"
check "and still runs" kill -0 "$workload"
kill -9 "$workload" "$filler"
wait "$workload" "$filler" 2>/dev/null
kill -CONT "$bitviewd"
check "its state says only the token file's tunnels, none" [ "$("$script" state)" = "tokens " ]
workload=''
kill "$bitviewd" "$bitcoind"
wait "$bitviewd" "$bitcoind" 2>/dev/null

# In the loop: the real workloads.sh, Bitcoin Core a loop of sleeps, Bitview
# the stand-in on the same port. (workloads.sh sets its own PATH: the fakes,
# and /bin/bash for the scripts it runs, reach it through ~/.local/bin.)
real="$TMP/real"
running="$HOME/.config/dots/running"
mkdir -p "$real" "$HOME/.local/bin"
cp "$REPO/server/workloads.sh" "$REPO/server/crate.sh" "$REPO/server/tunnels.sh" "$real/"
printf '#!/bin/bash\nwhile sleep 1; do :; done\n' > "$real/bitcoin.sh"
printf '#!/bin/bash\n[ "${1:-}" != --cache-key ] || { echo key; exit 0; }\nexec %s "$BITVIEW_PORT"\n' "$TMP/bitviewd" > "$real/bitview.sh"
printf '#!/bin/bash\nexit 1\n' > "$TMP/bin/rex"
printf '#!/bin/bash\nexit 0\n' > "$TMP/bin/cargo"
chmod +x "$TMP"/bin/* "$real"/*.sh
cp "$TMP"/bin/* "$HOME/.local/bin/"
ln -sf /bin/bash "$HOME/.local/bin/bash"
tokens "prod tok-prod" "m4-1 tok-own" > "$real/.tokens"
workloads=("/bin/bash" "$real/workloads.sh")
loops=''
supervise() {
    "${workloads[@]}" supervise "$1" >> "$TMP/loop-$1.log" 2>&1 &
    loops="$loops $!"
}
serving() {
    "$real/tunnels.sh" state | grep -qx serving && [ "$("$real/tunnels.sh" state | grep -c ' ready$')" -eq 2 ]
}
# The events, as words on one line, and whether each tunnel ended before
# Bitview got TERM: no cf-end after it.
said() {
    xargs < "$events"
}
ended_in_order() {
    grep -q bitviewd-term "$events" && ! sed -n '/bitviewd-term/,$p' "$events" | grep -q cf-
}
# Whether COMMAND... holds within SECONDS, looked at each tenth of one.
within() {
    local limit=$(($1 * 10))
    shift
    for _ in $(seq 1 "$limit"); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.1
    done
    return 1
}
supervise bitcoind
supervise bitviewd
check "the loop starts the tunnels once Bitview answers at the tip" until_true serving
check "beside it, the tunnels' own process" "${workloads[@]}" pid tunnels
check "on /bin/bash" eval '/usr/sbin/lsof -a -p "$("${workloads[@]}" pid tunnels)" -d txt -Fn | grep -qx n/bin/bash'

: > "$events"
touch "$TMP/slow"
"${workloads[@]}" stop bitviewd > "$TMP/stop.log" 2>&1 &
stopper=$!
until_true grep -q "tunnels down" "$log"
sleep 1
# As when its ssh connection drops. (Not INT: a script's background job
# ignores it.)
# shellcheck disable=SC2046 # its children, apart
kill -HUP "$stopper" $(/usr/bin/pgrep -P "$stopper")
wait "$stopper" 2>/dev/null
check "a stop interrupted while the tunnels drain goes on, to Bitview's end" until_true eval '! "${workloads[@]}" pid bitviewd'
rm "$TMP/slow"
check "which got TERM only once both tunnels had ended" eval 'ended_in_order && [ "$(grep -c cf-end "$events")" -eq 2 ]'
check "and the tunnels are down for good" eval '! "${workloads[@]}" pid tunnels && [ -z "$(stand-ins)" ]'

supervise bitviewd
until_true serving
: > "$events"
kill -9 "$("${workloads[@]}" pid bitviewd)"
check "Bitview killed takes its tunnels down within 2 seconds" within 2 eval '[ "$(grep -c cf-end "$events")" -eq 2 ]'
check "and its loop logs the crash" until_true grep -q "bitviewd exited with status 137" "$HOME/Library/Logs/dots/crashes.log"

supervise bitviewd
until_true serving
read -r loop _ < "$running/bitviewd.loop"
# (Left running by the kill: Bitview and the loop's trim.)
orphans="$(tree "$loop" | tail -n +2 | xargs)"
: > "$events"
kill -9 "$loop"
check "its loop killed takes them down within 3 seconds" within 3 eval '[ "$(grep -c cf-end "$events")" -eq 2 ]'
check "and the log says why" grep -q "tunnels down: its loop ended" "$log"
# shellcheck disable=SC2046 # each pid apart
kill $(for pid in $orphans; do tree "$pid"; done) 2>/dev/null
orphans=''


supervise bitviewd
until_true serving
: > "$events"
kill -9 "$("${workloads[@]}" pid tunnels)"
check "the tunnels' own process killed, its cloudflareds end within 2 seconds" within 2 eval '[ "$(grep -c cf-end "$events")" -eq 2 ]'
check "and they serve again 10 seconds later" until_true serving

: > "$events"
"${workloads[@]}" stop tunnels > "$TMP/stop.log" 2>&1
check "stop tunnels takes them down, both ended" eval '[ "$(grep -c cf-end "$events")" -eq 2 ] && [ -z "$(stand-ins)" ]'
check "and Bitview runs on" "${workloads[@]}" pid bitviewd
sleep 12
check "they stay down, nothing to start them" status_is 2 "${workloads[@]}" pid tunnels
# (start removes the flag, then finds Bitview running.)
rm "$running/tunnels.off"
check "start has them serve again" until_true serving
exited="$(grep -c "tunnels exited" "$log")"
"${workloads[@]}" stop tunnels > "$TMP/stop.log" 2>&1
rm "$running/tunnels.off"
check "a start right after their stop, as ship apply's restart, has them serve at once" within 3 serving
check "and logs no crash" [ "$(grep -c "tunnels exited" "$log")" = "$exited" ]

kill -9 "$("${workloads[@]}" pid tunnels)"
sleep 1
: > "$events"
"${workloads[@]}" stop bitviewd > "$TMP/stop.log" 2>&1
sleep 11
check "a stop while they wait to start again starts none" eval 'grep -q bitviewd-term "$events" && ! grep -q cf-start "$events"'
"${workloads[@]}" stop bitcoind > "$TMP/stop.log" 2>&1
finish
