#!/usr/bin/env bash
# server/tunnels.sh: the workload taking its token file, set's leave and join,
# while serving and while waiting, one tunnel's crash, a stray cloudflared
# reaped, down and a hung Bitview, a start after a crash, and the transition
# log, with a stand-in cloudflared that only waits, and once told to stop,
# ends half a second later, as one finishing its last requests, a stand-in
# Bitview answering 200 to each request, and fakes for what else it asks of
# the mini.
# shellcheck disable=SC2016,SC2034,SC2086 # ON_EXIT, expanded when it runs; the list counted by its words
source "$(dirname "$0")/lib.sh"
if ! command -v cc >/dev/null; then
    echo "  skipped: no C compiler for the stand-in cloudflared"
    exit 0
fi
mkdir -p "$TMP/bin" "$TMP/server" "$TMP/home"
cp "$REPO/server/tunnels.sh" "$TMP/server/"
cat > "$TMP/cloudflared.c" <<'EOF'
#include <signal.h>
#include <unistd.h>
int main(void) {
    sigset_t term;
    int signal;
    sigemptyset(&term);
    sigaddset(&term, SIGTERM);
    sigprocmask(SIG_BLOCK, &term, 0);
    sigwait(&term, &signal);
    usleep(access(SLOW, F_OK) == 0 ? 5000000 : 500000);
    return 0;
}
EOF
cc -DSLOW="\"$TMP/slow\"" -o "$TMP/bin/cloudflared" "$TMP/cloudflared.c"
# Listens on a port of its choosing, which it prints.
cat > "$TMP/bitviewd.c" <<'EOF'
#include <netinet/in.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>
int main(void) {
    struct sockaddr_in address = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    socklen_t length = sizeof address;
    char request[1024];
    int listener = socket(AF_INET, SOCK_STREAM, 0), connection;
    bind(listener, (struct sockaddr *)&address, length);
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
cc -o "$TMP/bitviewd" "$TMP/bitviewd.c"
"$TMP/bitviewd" > "$TMP/port" &
bitviewd=$!
for _ in $(seq 1 100); do [ -s "$TMP/port" ] && break; sleep 0.1; done
[ -s "$TMP/port" ] || { echo "FAIL the test's bitviewd did not start (cc build above)"; exit 1; }
BITVIEW_PORT="$(cat "$TMP/port")"
export BITVIEW_PORT
cat > "$TMP/bin/curl" <<'EOF'
#!/bin/bash
case "${*: -1}" in
    */api/server/sync) printf '{"blocks_behind":0}\n200' ;;
    */ready) printf '{"status":200,"readyConnections":1}' ;;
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
# workloads.sh pid: the servers, Bitcoin Core while its stand-in lives, run
# unless $TMP/down exists, the workload while it does.
cat > "$TMP/server/workloads.sh" <<EOF
#!/bin/bash
[ "\$2" = tunnels ] || [ ! -e "$TMP/down" ] || exit 2
case "\$2" in
    tunnels) exec /usr/bin/pgrep -f "$TMP/server/tunnels\\.sh\$" ;;
    bitcoind) kill -0 "\$(cat "$TMP/bitcoind")" 2>/dev/null || exit 2; cat "$TMP/bitcoind" ;;
    *) echo $bitviewd ;;
esac
EOF
# Only the stand-ins: this Mac's own cloudflared is not the test's.
printf '#!/bin/bash\nexec /usr/bin/pkill -f "%s/bin/cloudflared"\n' "$TMP" > "$TMP/bin/pkill"
printf '#!/bin/bash\necho >> %s/asked\necho %s\n' "$TMP" "'{\"Self\":{\"DNSName\":\"m4-1.tail.ts.net.\"}}'" > "$TMP/bin/tailscale"
mkdir -p "$TMP/tmp"
printf '#!/bin/bash\necho %s/\n' "$TMP/tmp" > "$TMP/bin/getconf"
chmod +x "$TMP"/bin/* "$TMP"/server/*.sh
export HOME="$TMP/home" PATH="$TMP/bin:$PATH"
script="$TMP/server/tunnels.sh"
log="$HOME/Library/Logs/dots/tunnels.log"
ON_EXIT='kill "$workload" 2>/dev/null; wait "$workload" 2>/dev/null; kill -CONT "$bitviewd"; kill "$bitviewd" "$(cat "$TMP/bitcoind")" ${loop:-} 2>/dev/null'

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
check "a cloudflared a killed workload left is stopped" until_true eval '! kill -0 "$stray" 2>/dev/null'
check "it starts a tunnel for each token" until_true eval '[ "$(count)" -eq 3 ]'
check "and says each is ready" until_true eval '[ "$(ready_count)" -eq 3 ]'
check "the log has each connected" until_true eval '[ "$(grep -c " connected$" "$log")" -eq 3 ]'
before="$(tunnels)"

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

touch "$TMP/down"
check "with a server down, it waits" until_true eval '"$script" state | grep -qx waiting'
check "set returns once a drop is taken while waiting" eval 'tokens "m4-1 tok-own" | "$script" set m4-1 2>/dev/null'
check "which it has taken by then" [ "$("$script" state | tail -n +3 | xargs)" = "m4-1 lost" ]
rm "$TMP/down"

until_true eval '[ "$(ready_count)" -eq 1 ]'
sleep 60 &
stopping=$!
check "down returns once the tunnels are down, while the server it names runs" eval '"$script" down "$stopping" && "$script" state | grep -qx waiting'
check "and the log says why" grep -q " m4-1 tunnels down: process $stopping stops" "$log"
sleep 2
check "they stay down while it runs" eval '"$script" state | grep -qx waiting'
kill "$stopping"
check "and serve again once it ended" until_true eval '[ "$(ready_count)" -eq 1 ]'
sleep 60 &
first=$!
sleep 60 &
second=$!
check "a second down, while the first server still stops, returns once they are down" eval '"$script" down "$first" && "$script" down "$second" && "$script" state | grep -qx waiting'
kill "$second"
sleep 2
check "the first one's down is not forgotten when the second ended" eval '"$script" state | grep -qx waiting'
kill "$first"
check "they serve again once both ended" until_true eval '[ "$(ready_count)" -eq 1 ]'
kill -STOP "$bitviewd"
hung=$SECONDS
check "a hung Bitview takes them down within 3 seconds" until_true grep -q "tunnels down: Bitview left /health unanswered" "$log"
check "(in time)" [ $((SECONDS - hung)) -le 3 ]
kill -CONT "$bitviewd"
check "they serve again once it answers" until_true eval '[ "$(ready_count)" -eq 1 ]'
kill "$bitcoind"
wait "$bitcoind" 2>/dev/null
check "bitcoind ending while bitviewd runs takes them down" until_true grep -q "tunnels down: bitcoind or bitviewd ended" "$log"
sleep 600 &
bitcoind=$!
echo "$bitcoind" > "$TMP/bitcoind"
check "they serve again with a new one" until_true eval '[ "$(ready_count)" -eq 1 ]'

# The real stop, of a Bitview whose loop is a stand-in holding its lock, its
# tunnels draining for 5 seconds, ended by HUP while they drain, as when its
# ssh connection drops. (Not INT: a script's background job ignores it.)
mkdir -p "$TMP/real" "$HOME/.config/dots/running"
cp "$REPO/server/workloads.sh" "$REPO/server/crate.sh" "$TMP/real/"
printf '#!/bin/sh\nPATH="%s/bin:$PATH" exec %s %s/server/tunnels.sh "$@"\n' "$TMP" "$BASH" "$TMP" > "$TMP/real/tunnels.sh"
chmod +x "$TMP/real/tunnels.sh"
perl -MFcntl=:flock -e 'open(my $lock, ">>", $ARGV[0]) or die; flock($lock, LOCK_EX) or die;
    my $child = fork // die; exec "sleep", "600" unless $child;
    open(my $w, ">", $ARGV[0]) or die; print $w "$$ $child\n"; close $w;
    $SIG{TERM} = sub { kill "TERM", $child; waitpid($child, 0); exit 0 }; waitpid($child, 0)' \
    "$HOME/.config/dots/running/bitviewd.loop" &
loop=$!
until_true grep -q ' ' "$HOME/.config/dots/running/bitviewd.loop"
touch "$TMP/slow"
"$BASH" "$TMP/real/workloads.sh" stop bitviewd > "$TMP/stop.log" 2>&1 &
stopper=$!
until_true grep -q "tunnels down: process $(cut -d' ' -f2 "$HOME/.config/dots/running/bitviewd.loop") stops" "$log"
# shellcheck disable=SC2046 # its children, apart
kill -HUP "$stopper" $(/usr/bin/pgrep -P "$stopper")
status=0
wait "$stopper" || status=$?
rm "$TMP/slow"
check "a stop interrupted while the tunnels drain ends there" [ "$status" -ne 0 ]
check "before it stopped Bitview" kill -0 "$loop"
check "and gives the tunnels back" until_true eval '[ "$(ready_count)" -eq 1 ]'
kill "$loop"
wait "$loop" 2>/dev/null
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
check "stopped, it stops its tunnels" fails /usr/bin/pgrep -f '^cloudflared tunnel .*--protocol http2'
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
finish
