#!/usr/bin/env bash
set -euo pipefail

# This mini's Cloudflare tunnels, those fleet gave it in server/.tokens, one
# cloudflared each. Bitview's loop (workloads.sh) runs this script beside
# bitviewd, and it alone decides whether this mini takes traffic: it starts
# the tunnels once Bitcoin Core and Bitview run and Bitview answers /health
# at Bitcoin Core's tip, and takes them all down at once when bitcoind ends or
# Bitview leaves /health unanswered for a second, as when hung, looked at each
# second; they serve again only through that start. The loop sends TERM
# before it stops bitviewd and the moment bitviewd ends: the tunnels end
# after their last requests (cloudflared's own drain), then this script. It
# ends the same way when its loop is gone. TERM, HUP and its loop's pid are
# all it takes from the loop, so a loop of any age runs any version of it.
# HUP has it take the token file, as set asks: a tunnel gained starts, one
# dropped ends after its last requests, and the others stay connected. A
# cloudflared that exits starts again 10 seconds later, alone. It records
# which cloudflared runs each tunnel, and appends each tunnel's change to
# ~/Library/Logs/dots/tunnels.log, cut to its last 10,000 lines (about 500 KB)
# as it starts: TIME MINI TUNNEL connected|lost, TUNNEL being * when it
# starts, as what this mini held before is unknown then, dated by the record
# the last run left, when it ended without stopping, as in a power loss. It
# logs why the tunnels went down, and the workloads' stops and starts, who
# asked and why (note).
#
#   tunnels.sh set NAME...   take NAME..., their tokens on input as NAME TOKEN
#                            lines, as this mini's tunnels, and return once the
#                            running tunnels have taken them: they alone
#                            listed, even draining, and ready, or, while they
#                            wait for the servers, listed
#   tunnels.sh state         the tunnels the token file names, then, while
#                            they run, whether they serve or wait for the
#                            servers, and each tunnel's state, as found now:
#                            ready (connected, serving), lost, or draining
#   tunnels.sh note WORDS... log WORDS, as who stops or starts a workload and why

SERVER_DIR="$(cd "$(dirname "$0")" && pwd)"
# The port Bitview listens on, where the tunnels route (another for the tests'
# stand-in).
PORT="${BITVIEW_PORT:-3110}"
TOKEN_FILE="$SERVER_DIR/.tokens"
# Written at each change: serving or waiting, then a line per tunnel, NAME
# and the pid of its cloudflared if one runs, and NAME PID draining for those
# dropped until their last requests end.
STATE_FILE="$HOME/.config/dots/running/tunnels"
LOG="$HOME/Library/Logs/dots/tunnels.log"

usage() {
    echo "Usage: $0 [set NAME... | state | note WORDS...]" >&2
    exit 1
}

names() {
    awk '!/^#/ && NF { print $1 }' "$TOKEN_FILE" 2>/dev/null || true
}

# This mini's name on the tailnet, as fleet names it; nothing while tailscaled
# does not know it yet, as at boot.
own_name() {
    tailscale status --json 2>/dev/null | jq -r '.Self.DNSName // "" | split(".")[0] // empty' 2>/dev/null || true
}

# Log WORDS as TIME MINI WORDS, at the epoch second WHEN, or now when empty.
log_at() {
    local when="${1:-$(date +%s)}"
    shift
    printf '%s %s %s\n' "$(date -u -r "$when" +%Y-%m-%dT%H:%M:%SZ)" "${self:-?}" "$*" >> "$LOG"
}
log() {
    log_at '' "$@"
}

# The metrics port cloudflared PID listens on, and whether the one at PORT is
# connected, as its /ready says.
port_of() {
    lsof -nP -a -p "$1" -iTCP -sTCP:LISTEN -Fn 2>/dev/null | sed -n 's/^n.*://p' | head -1
}
connected_at() {
    [ -n "$1" ] && curl -s -m 1 "http://127.0.0.1:$1/ready" | grep -q '"readyConnections":[1-9]'
}

# The state while the tunnels run, from the record and the cloudflareds now:
# serving or waiting, then each tunnel's state.
state_lines() {
    local serving name pid draining
    "$SERVER_DIR/workloads.sh" pid tunnels >/dev/null && [ -r "$STATE_FILE" ] || return 0
    {
        read -r serving || return 0
        echo "$serving"
        while read -r name pid draining; do
            if [ -n "$draining" ]; then
                ! kill -0 "$pid" 2>/dev/null || echo "$name draining"
            elif [ "$serving" = serving ] && [ -n "$pid" ] && connected_at "$(port_of "$pid")"; then
                echo "$name ready"
            else
                echo "$name lost"
            fi
        done
    } < "$STATE_FILE"
}

case "${1:-}" in
    '') ;;
    state)
        [ "$#" -eq 1 ] || usage
        echo "tokens $(names | xargs)"
        state_lines
        exit 0
        ;;
    note)
        shift
        [ "$#" -gt 0 ] || usage
        mkdir -p "${LOG%/*}"
        # (Not own_name: no tailnet lookup on a server's start and stop. fleet
        # log names each line by the server it read it from.)
        self="${HOSTNAME%%.*}"
        log "$@"
        exit 0
        ;;
    set)
        shift
        # Only whole lines count, so a connection lost while they come in
        # leaves a tunnel without its token, and nothing is written.
        tokens=''
        while IFS=$' \t' read -r name token; do
            case " $* " in *" $name "*) tokens="$tokens$name $token"$'\n' ;; esac
        done
        for name; do
            grep -q "^$name " <<< "$tokens" || {
                echo "$SERVER_DIR/tunnels.sh: no token came for $name; nothing changed." >&2
                exit 1
            }
        done
        # Those it runs already need not be ready again, as its own tunnel
        # stopped while Bitview is behind.
        had=" $(state_lines | awk 'NF == 2 && $2 != "draining" { print $1 }' | xargs) "
        (umask 077 && printf '%s' "$tokens" > "$TOKEN_FILE.new" && mv "$TOKEN_FILE.new" "$TOKEN_FILE")
        # Not running, as while Bitview is stopped: they take it when they
        # start.
        pid="$("$SERVER_DIR/workloads.sh" pid tunnels)" || exit 0
        kill -HUP "$pid" 2>/dev/null || true
        want="$(printf '%s\n' "$@" | sort -u | xargs)"
        # Whether the tunnels took the token file: the state lists just those
        # tunnels, the dropped done draining, and each gained ready, or none
        # as they wait for the mini's servers. Ended meanwhile, as by a stop,
        # they take it when they start.
        taken() {
            local state name
            state="$(state_lines)"
            if [ -z "$state" ]; then
                "$SERVER_DIR/workloads.sh" pid tunnels >/dev/null && return 1
                return 0
            fi
            [ "$(awk 'NF == 2 { print $1 }' <<< "$state" | sort -u | xargs)" = "$want" ] || return 1
            if grep -qx waiting <<< "$state"; then
                echo "$SERVER_DIR/tunnels.sh: the tunnels wait for this mini's servers; they serve once it does." >&2
                return 0
            fi
            for name in $want; do
                case "$had" in *" $name "*) ;; *) grep -qx "$name ready" <<< "$state" || return 1 ;; esac
            done
        }
        # Looked at five times a second, as fleet acts on it at once.
        for _ in {1..600}; do
            ! taken || exit 0
            sleep 0.2
        done
        echo "$SERVER_DIR/tunnels.sh: the tunnels did not take $* within 2 minutes." >&2
        exit 1
        ;;
    *) usage ;;
esac

# Caught from the start: a set's HUP would otherwise end it.
reload=''
stop=''
trap 'reload=1' HUP
trap 'stop=1' TERM INT

command -v cloudflared >/dev/null || {
    echo "cloudflared is not installed; run ./server/setup.sh first." >&2
    exit 1
}

# Whether Bitview answers /health with a success within a second: a connect
# alone succeeds against a hung server, whose kernel still takes connections.
answers() {
    local code
    code="$(curl -s -m 1 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/health" || true)"
    [[ $code == 2?? ]]
}

# The tunnels send public traffic here as soon as they connect, so they start
# only once Bitview answers and has reached Bitcoin Core's tip.
at_tip() {
    local response body
    response="$(curl -s -m 5 -w '\n%{http_code}' "http://127.0.0.1:$PORT/api/server/sync")" || return 1
    body="${response%$'\n'*}"
    case "${response##*$'\n'}" in
        2*)
            # The API differs between versions; one without the sync status
            # counts as at the tip.
            if jq -e 'type == "object" and has("blocks_behind")' >/dev/null 2>&1 <<< "$body"; then
                jq -e '.blocks_behind == 0' >/dev/null <<< "$body"
            fi
            ;;
        404) ;;
        *) return 1 ;;
    esac
}

NAMES=()
TOKENS=()
# Each tunnel's cloudflared, its metrics port once known, and when it exited.
PIDS=()
PORTS=()
EXITED=()
# Those dropped, until their last requests end.
DRAINING=()
DRAINING_NAMES=()

# Start the tunnel at INDEX in NAMES and TOKENS.
start_tunnel() {
    echo "Starting tunnel ${NAMES[$1]}..."
    # HTTP/2, not QUIC, cloudflared's default: Bitview's large uncompressed
    # responses reach the edge about 18% faster over it, and small ones no slower.
    # (Over QUIC it would also log each failed request's URL.)
    # --url is the route every tunnel's settings at Cloudflare hold, served until
    # they arrive and replace it: without it, those first requests get a 503.
    # --log-directory keeps its own messages past a restart, in cloudflared.log
    # there, which it cuts at 1 MB, keeping 5 older ones. (--logfile has no limit.)
    cloudflared tunnel --log-directory "${LOG%/*}/cloudflared-${NAMES[$1]}" run --protocol http2 \
        --url "http://localhost:$PORT" --token-file <(printf '%s' "${TOKENS[$1]}") &
    PIDS[$1]=$!
    unset "PORTS[$1]" "EXITED[$1]"
}

# Stop the tunnel at INDEX, which drains until its last requests end.
stop_tunnel() {
    unset "EXITED[$1]"
    [ -n "${PIDS[$1]:-}" ] || return 0
    kill "${PIDS[$1]}" 2>/dev/null || true
    DRAINING+=("${PIDS[$1]}")
    DRAINING_NAMES+=("${NAMES[$1]}")
    unset "PIDS[$1]" "PORTS[$1]"
}

# Whether the tunnel at INDEX is connected, as its cloudflared's /ready says,
# on the metrics port it chose, looked up once.
tunnel_ready() {
    [ -n "${PIDS[$1]:-}" ] || return 1
    [ -n "${PORTS[$1]:-}" ] || PORTS[$1]="$(port_of "${PIDS[$1]}")"
    connected_at "${PORTS[$1]}"
}

# Take the token file: start the tunnels it gained while serving, stop those
# it dropped, and keep the others as they are. A tunnel keeps its index for as
# long as it runs, the others' left empty.
added=0
apply_tokens() {
    local index name token kept=' '
    while IFS=$' \t\r' read -r name token; do
        case "$name" in ''|\#*) continue ;; esac
        for index in "${!NAMES[@]}"; do
            if [ "${NAMES[$index]} ${TOKENS[$index]}" = "$name $token" ]; then
                kept="$kept$index "
                continue 2
            fi
        done
        added=$((added + 1))
        NAMES[added]="$name" TOKENS[added]="$token"
        kept="$kept$added "
        [ -z "$serving" ] || start_tunnel "$added"
    done < <(cat "$TOKEN_FILE" 2>/dev/null || true)
    for index in "${!NAMES[@]}"; do
        case "$kept" in *" $index "*) continue ;; esac
        echo "Leaving tunnel ${NAMES[$index]}..."
        stop_tunnel "$index"
        unset "NAMES[$index]" "TOKENS[$index]"
    done
    find_own
}

# Write the record, which state reads, when it changed.
recorded=''
record() {
    local index text
    if [ -n "$serving" ]; then text=serving; else text=waiting; fi
    for index in "${!NAMES[@]}"; do
        text="$text"$'\n'"${NAMES[$index]} ${PIDS[$index]:-}"
    done
    for index in "${!DRAINING[@]}"; do
        text="$text"$'\n'"${DRAINING_NAMES[$index]} ${DRAINING[$index]} draining"
    done
    [ "$text" != "$recorded" ] || return 0
    printf '%s\n' "$text" > "$STATE_FILE.new"
    mv -f "$STATE_FILE.new" "$STATE_FILE"
    recorded="$text"
}

# Log each tunnel that became connected or stopped being so since the last
# look. $steady says whether all is as it should stay: serving, each tunnel it
# runs connected, none draining or waiting to start again.
connected=' '
steady=''
observe() {
    local index now=' ' name
    steady="$serving"
    for index in "${!NAMES[@]}"; do
        if [ -n "$serving" ] && tunnel_ready "$index"; then
            now="$now${NAMES[$index]} "
        # (Not one stopped while Bitview is behind, which stays so.)
        elif [ -n "${PIDS[$index]:-}${EXITED[$index]:-}" ]; then
            steady=''
        fi
    done
    [ "${#DRAINING[@]}" -eq 0 ] || steady=''
    for name in $now; do
        case "$connected" in *" $name "*) ;; *) log "$name" connected ;; esac
    done
    for name in $connected; do
        case "$now" in *" $name "*) ;; *) log "$name" lost ;; esac
    done
    connected="$now"
}

# Forget the drained tunnels whose cloudflared has ended.
reap() {
    local index
    for index in "${!DRAINING[@]}"; do
        if ! kill -0 "${DRAINING[$index]}" 2>/dev/null; then
            wait "${DRAINING[$index]}" 2>/dev/null || true
            unset "DRAINING[$index]" "DRAINING_NAMES[$index]"
        fi
    done
}

# Every tunnel ends after its last requests, then the record goes: a record
# left means a run that ended without stopping. A second signal meanwhile
# changes nothing.
cleanup() {
    local index name
    trap '' HUP INT TERM
    trap - EXIT
    for index in "${!NAMES[@]}"; do
        stop_tunnel "$index"
    done
    serving=''
    record
    for name in $connected; do
        log "$name" lost
    done
    for index in "${!DRAINING[@]}"; do
        while kill -0 "${DRAINING[$index]}" 2>/dev/null; do
            wait "${DRAINING[$index]}" 2>/dev/null || true
        done
    done
    rm -f "$STATE_FILE"
}

# This mini's own tunnel, the one named after it on the tailnet, as fleet
# names it: its index in NAMES, if it has one. tailscaled may not know the name
# yet, as at boot, so it is asked again until it does.
self=''
find_own() {
    local index
    [ -n "$self" ] || self="$(own_name)"
    OWN=''
    [ -n "$self" ] || return 0
    for index in "${!NAMES[@]}"; do
        [ "${NAMES[$index]}" != "$self" ] || OWN="$index"
    done
}

mkdir -p "$(dirname "$STATE_FILE")" "$(dirname "$LOG")"
if [ -f "$LOG" ]; then
    tail -n 10000 "$LOG" > "$LOG.new" && mv "$LOG.new" "$LOG"
fi
# Only this script runs cloudflared on a mini, so any running now was left by
# a run killed before it could stop them, and serves what it was given then.
if pkill -x cloudflared; then
    echo "Stopped the tunnels a previous run left."
fi
# A record left means the last run ended without stopping, so the tunnels went
# at its last write; a clean stop removes it, having logged each.
lost_at=''
if grep -qxE 'serving|waiting' "$STATE_FILE" 2>/dev/null; then
    lost_at="$(stat -f %m "$STATE_FILE")"
fi
find_own
log_at "$lost_at" '*' lost
trap cleanup EXIT

# How long Bitview may stay behind the tip, in seconds, checked every minute,
# before this mini's own tunnel goes down. Steady, the tunnels are looked at
# as often.
STUCK_AFTER=600
CHECK_EVERY=60

# Serve while the servers run. While one is down or Bitview does not answer,
# the tunnels are down too, so the other servers serve, and they come back
# once it serves again. Bitview stuck behind the tip would serve on what it
# has: then only this mini's own tunnel goes down, so Cloudflare's alert names
# it, while the shared ones serve on, as the other servers may be stuck as
# well; it comes back once Bitview reaches the tip.
serving=''
said=''
OWN=''
# While serving: the pid of the bitcoind the tunnels started with.
bitcoind=''
observed=-$CHECK_EVERY
apply_tokens
# Each second, cut short by TERM or HUP; the tunnels' readiness each second
# too while something changes, and each minute once steady.
while [ -z "$stop" ]; do
    if [ -n "$reload" ]; then
        reload=''
        apply_tokens
        steady=''
    fi
    # (cleanup takes the tunnels down.)
    if ! kill -0 "$PPID" 2>/dev/null; then
        [ -z "$serving" ] || log tunnels down: its loop ended
        break
    fi
    why=''
    if [ -n "$serving" ]; then
        kill -0 "$bitcoind" 2>/dev/null || why="bitcoind ended"
        [ -n "$why" ] || answers || why="Bitview left /health unanswered for a second"
    fi
    if [ -n "$why" ]; then
        echo "The tunnels go down: $why." >&2
        log tunnels down: "$why"
        for index in "${!NAMES[@]}"; do
            stop_tunnel "$index"
        done
        serving='' said='' steady=''
    elif [ -z "$serving" ]; then
        if bitcoind="$("$SERVER_DIR/workloads.sh" pid bitcoind)" && answers && at_tip; then
            serving=1 said='' behind_since='' checked=$SECONDS steady=''
            for index in "${!NAMES[@]}"; do
                start_tunnel "$index"
            done
        elif [ -z "$said" ]; then
            echo "Waiting for Bitview to answer and reach the tip..."
            said=1
        fi
    else
        for index in "${!NAMES[@]}"; do
            pid="${PIDS[$index]:-}"
            if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
                status=0
                wait "$pid" 2>/dev/null || status=$?
                echo "Tunnel ${NAMES[$index]} exited with status $status; it starts again in 10 seconds." >&2
                unset "PIDS[$index]" "PORTS[$index]"
                EXITED[$index]=$SECONDS
                steady=''
            elif [ -n "${EXITED[$index]:-}" ] && [ $((SECONDS - EXITED[index])) -ge 10 ]; then
                start_tunnel "$index"
            fi
        done
        if [ -n "$OWN" ] && [ $((SECONDS - checked)) -ge "$CHECK_EVERY" ]; then
            checked=$SECONDS
            if at_tip; then
                behind_since=''
                if [ -z "${PIDS[$OWN]:-}" ] && [ -z "${EXITED[$OWN]:-}" ]; then
                    echo "Bitview is at the tip again; tunnel ${NAMES[$OWN]} serves again."
                    start_tunnel "$OWN"
                    steady=''
                fi
            elif [ -z "$behind_since" ]; then
                behind_since=$SECONDS
            elif [ $((SECONDS - behind_since)) -ge "$STUCK_AFTER" ] && [ -n "${PIDS[$OWN]:-}" ]; then
                echo "Bitview has been behind the tip for $((STUCK_AFTER / 60)) minutes; tunnel ${NAMES[$OWN]} waits for it." >&2
                stop_tunnel "$OWN"
                steady=''
            fi
        fi
    fi
    [ -n "$self" ] || find_own
    reap
    record
    if [ -z "$steady" ] || [ $((SECONDS - observed)) -ge "$CHECK_EVERY" ]; then
        observe
        observed=$SECONDS
    fi
    sleep 1 &
    wait $! || true
done
