#!/usr/bin/env bash
# pc/fleet's functions, taken from it, with ssh, the keychain, and the servers
# faked: what they record of their calls in $calls says what they did.
# shellcheck disable=SC2034,SC2088,SC2218,SC2329 # pc/fleet's globals and functions, taken by eval, and stand-ins
source "$(dirname "$0")/lib.sh"
fleet="$REPO/pc/fleet"
eval "$(sed -n '/^check_password() {/,/^}/p; /^detach() {/,/^}/p;
    /^follow_job() {/,/^}/p; /^kept_password() {/,/^}/p; /^check_passwords() {/,/^}/p; /^macos_note() {/,/^}/p;
    /^update_macos() {/,/^}/p; /^update_tailscaled() {/,/^}/p' "$fleet")"
work="$TMP/work" STATE_DIR="$TMP/state"
mkdir -p "$work"
server_user=mini ready_timeout=43200 fetch_timeout=3600 incomplete=''
SHIP=ship JOB=job TAILSCALE_SH=tailscale.sh MACOS_UPDATE=macos-update.sh PASSWORD='~/pw'
calls="$TMP/calls"
# (The hold gate, which detach passes, has its own rows below.)
hold() { :; }
record() {
    echo "$*" >> "$calls"
}
reset() {
    : > "$calls"
    incomplete=''
}
called() {
    grep -q -- "$1" "$calls"
}
sleep() {
    SECONDS=$((SECONDS + ${1%.*} + 1))
}

# check_password: what the server's answer means.
for pair in 0:0 9:1 255:2 1:2; do
    ssh_to() { cat > /dev/null; return "${pair%%:*}"; }
    check "a password check answered ${pair%%:*} means ${pair##*:}" status_is "${pair##*:}" check_password m4-1 pw
done

# detach: one job at a time.
tries=0
on() { tries=$((tries + 1)); [ "$tries" -ge 3 ] && return 0 || return 3; }
check "a job waits for an earlier one, then starts" eval 'detach m4-1 "ship apply" > /dev/null'
on() { return 3; }
SECONDS=0
check "and gives up after 12 hours" fails eval 'detach m4-1 "ship apply" > /dev/null 2>&1'

# follow_job: how long a server may go unanswered.
on() { return 255; }
SECONDS=0
follow_job m4-1 "$fetch_timeout" 2> /dev/null
check "while readying, a server unanswered for an hour is let go" [ "$SECONDS" -ge 3600 ] && [ "$SECONDS" -lt 7200 ]
SECONDS=0
follow_job m4-1 2> /dev/null
check "otherwise after 12 hours" [ "$SECONDS" -ge 43200 ]
unset -f sleep

# check_passwords: a refused password is not tried again until it changes.
keychain_password() { echo dummy; }
keychain_changed() { echo "$CHANGED"; }
check_password() { record "checked $1"; return "$ANSWER"; }
on() { return 0; }
reset; CHANGED=0xA ANSWER=1 check_passwords m4-1 2> /dev/null
check "a refused password is tried once" called "checked m4-1"
reset; CHANGED=0xA ANSWER=1 check_passwords m4-1 2> /dev/null
check "and not again while the keychain keeps it" fails called "checked m4-1"
check "the run still ends failing" [ -n "$incomplete" ]
reset; CHANGED=0xB ANSWER=0 check_passwords m4-1 2> /dev/null
check "once fleet init keeps another, it is tried" called "checked m4-1"
check "and works" grep -qx m4-1 "$work/checked"
reset; keychain_password() { :; }; CHANGED='' ANSWER=0 check_passwords m4-1 2> /dev/null
check "no password kept makes no attempt" fails called "checked m4-1"

# update_macos: installs what fetch downloaded, as a job.
echo 'macOS 27.0.1 and its other software are up to date.' > "$work/fetch.m4-1"
printf '%s\n' 'Could not download macOS 27.2 without the password, which fleet update lends.' \
    'macOS 27.2 is downloaded.' > "$work/fetch.m4-2"
printf 'm4-1\nm4-2\n' > "$work/checked"
lend_password() { record "lent $1"; }
detach() { record "job on $1: $2"; }
follow_job() { return 1; }
wait_serving() { record "waited for $1"; }
on() {
    case "$2" in
        sw_vers*) echo 27.0.1 ;;
    esac
}
reset; update_macos m4-2 > /dev/null 2>&1
check "a downloaded update is installed, as a job" called "job on m4-2: macos-update.sh"

# update_tailscaled: only when the daemon is not on root's copy.
for code in 0 255; do
    on() { return "$code"; }
    reset; update_tailscaled m4-1 > /dev/null
    check "--check answering $code moves nothing" fails called "job on"
done
on() { return 1; }
follow_job() { return 0; }
reset; update_tailscaled m4-1 > /dev/null
check "--check answering 1 moves the daemon, as a job" called "job on m4-1: tailscale.sh --update"
follow_job() { return 1; }
check "and a move that fails stops the run" fails eval '(update_tailscaled m4-1) > /dev/null 2>&1'

# The whole of pc/fleet, end to end, against a model of the four minis: a fake
# ssh answers for them from $SIM/m/NAME, and appends to $SIM/events, at each
# change of the tunnels a serving mini runs, who serves each, at which version.
# KILL_AT and KILL_WHEN stop the run's process group at a selected change.
export SIM="$TMP/sim"
EVENTS="$SIM/events"
FAKES="$TMP/fakes"
mkdir -p "$FAKES"
cat > "$FAKES/tailscale" <<'EOF'
#!/bin/bash
for d in "$SIM"/m/*; do printf '%s\n' "${d##*/}"; done |
    jq -Rn '{Peer: [inputs | {key: ., value: {OS: "macOS", DNSName: (. + ".ts.net.")}}] | from_entries}'
EOF
cat > "$FAKES/ssh" <<'EOF'
#!/bin/bash
set -u
while [ "$1" = -o ]; do shift 2; done
host="${1#*@}"
shift
cmd="$*" M="$SIM/m/$host"
[ -d "$M" ] && [ ! -e "$M/unreachable" ] || exit 255
get() { cat "$M/$1" 2>/dev/null; }
names() { get "$1" | sort | xargs; }
changed() {
    local line="$host: $1" t d n
    for t in prod; do
        line="$line | $t:"
        for d in "$SIM"/m/*; do
            [ "$(cat "$d/down")" != 0 ] || ! grep -qx "$t" "$d/applied" || line="$line ${d##*/}@$(cat "$d/running")"
        done
    done
    echo "$line" >> "$SIM/events"
    for d in "$SIM"/m/*; do
        [ "$(cat "$d/down")" != 0 ] || grep -qx "${d##*/}" "$d/applied" || echo "$host: ${d##*/}" >> "$SIM/own_lost"
    done
    n=$(($(cat "$SIM/changes" 2>/dev/null || echo 0) + 1))
    echo "$n" > "$SIM/changes"
    if [ "$n" = "${KILL_AT:-}" ] || { [ -n "${KILL_WHEN:-}" ] && [[ "$line" =~ $KILL_WHEN ]]; }; then
        kill -9 -- -"$(cat "$SIM/pgid")"
        exit 255
    fi
}
pending() {
    { [ "$(get running)" = "$(get installed)" ] && [ "$(get running_mode)" = "$(cut -d ' ' -f 1 "$M/mode")" ] &&
        cmp -s "$M/cache_running" "$M/cache_installed" || echo bitviewd
      [ "$(get cf_running)" = "$(get cf_installed)" ] && [ ! -e "$M/old" ] || echo tunnels; } | xargs
}
restart() {
    get installed > "$M/running"
    cut -d ' ' -f 1 "$M/mode" > "$M/running_mode"
    get cache_installed > "$M/cache_running"
    get cf_installed > "$M/cf_running"
    rm -f "$M/old"
    get tokens > "$M/applied"
    cat "$M/recompute" 2>/dev/null > "$M/down" || echo "${RECOMPUTE:-2}" > "$M/down"
    changed restart
}
case "$cmd" in
    *"tunnels.sh state")
        # (Builtins only: fleet asks it most.)
        states=0 fail=''
        [ ! -e "$M/states" ] || read -r states < "$M/states"
        echo $((states += 1)) > "$M/states"
        [ ! -e "$M/fail_state" ] || read -r fail < "$M/fail_state"
        [ "$states" != "$fail" ] || exit 255
        read -r running < "$M/running"
        read -r down < "$M/down"
        read -r mode < "$M/running_mode"
        read -r cache < "$M/cache_running"
        if [ -e "$M/missing-record" ]; then
            rm "$M/missing-record"
        else
            printf 'mode %s\nbitviewd v0.1.0 (https://x/mono?rev=%s#x):\ncache %s\n' "$mode" "$running" "$cache"
        fi
        read -r job < "$M/job" || job=''
        echo "job $job"
        # (A missing audit-from reads "absent" only to a probe that asks so, as
        # the real one's cat would.)
        from=''
        if [ -e "$M/audit-from" ]; then
            read -r from < "$M/audit-from" || true
        else
            case "$cmd" in *"audit-from 2>/dev/null || printf absent"*) from=absent ;; esac
        fi
        echo "from $from"
        own=''
        [ ! -e "$M/audit-own" ] || read -r own < "$M/audit-own"
        echo "own $own"
        tokens='' applied=''
        while read -r t; do tokens="$tokens $t"; done 2> /dev/null < "$M/tokens"
        while read -r t; do applied="$applied $t"; done < "$M/applied"
        echo "tokens${tokens}"
        # A workload from before tunnels.sh's state: ready while it runs them all.
        if [ -e "$M/old" ]; then
            [ "$down" != 0 ] || [ "$tokens" != "$applied" ] || for t in $tokens; do echo "$t ready"; done
        elif [ "$down" = 0 ]; then
            echo serving
            for t in $applied; do echo "$t ready"; done
        else
            echo waiting
            for t in $applied; do echo "$t lost"; done
        fi
        ;;
    *"tunnels.sh set"*)
        set -- ${cmd#*tunnels.sh set}
        got="$(cat)"
        for n; do grep -q "^$n " <<< "$got" || exit 1; done
        before="$(names applied)"
        printf '%s\n' "$@" | grep . > "$M/tokens"
        get tokens > "$M/applied" # an old workload too: set has it reload (USR1)
        [ "$before" = "$(names applied)" ] || changed "set $*"
        ;;
    *"ship apply --pending") pending ;;
    *"ship status --check")
        d="$(get down)"
        [ "$d" -gt 0 ] || exit 0
        echo $((d - 1)) > "$M/down"
        [ "$d" -eq 1 ] || exit 1
        changed "serving again"
        ;;
    *"job.sh start "*)
        echo 0 > "$M/job"
        case "$cmd" in
            *"ship fetch"*)
                # Everything but Bitview, which a release installs: here
                # Homebrew's cloudflared. The job as fleet asked for it.
                echo "$host ${cmd#*job.sh start }" >> "$SIM/fetched"
                if [ -e "$M/fetch_fails" ]; then
                    echo 1 > "$M/job"
                else
                    cat "$SIM/cf_version" > "$M/cf_installed"
                fi
                ;;
            *"ship apply"*) [ -z "$(pending)" ] || restart ;;
            *"ship stop && "*) restart ;;
            # A restart on the audit copies fleet staged, which it merges (sync_audits).
            *"ship stop bitviewd && if "*"audits.sh place; then "*)
                echo "$host" >> "$SIM/merged"
                [ -e "$M/no-take" ] || cp "$SIM/last-clone" "$M/audit"
                restart
                ;;
        esac
        ;;
    *"job.sh status") get job ;;
    "cat ~/.config/dots/running/bitviewd") printf 'bitviewd v0.1.0 (https://x/mono?rev=%s#x):\n' "$(get running)" ;;
    *"> ~/.config/dots/public-url'")
        sed -E "s/.*echo (.*) > ~\/\.config\/dots\/public-url'/\1/" <<< "$cmd" > "$M/public-url"
        ;;
    "git -C ~/Developer/dots pull -q --ff-only" | "tail -n +"* | *"tailscale.sh --check" | "rm -f ~/.config/dots/password") ;;
    # (Its keep, as server/status.sh ends the line, from $M/keep.)
    *"ship status") echo "$(cut -d ' ' -f 1 "$M/mode") v0.1.0#$(get running), dots x$(get keep)" ;;
    *password* | *"sudo -S"*) cat > /dev/null ;;
    # server/audits.sh, streamed. A mini's store is the token in its audit
    # file: tail answers it (or, with $SIM/follower, the token of the recorder
    # its audit-from names, as bitviewd's copy would), a clone notes it, a
    # place takes the last clone's. A mini with no-merge runs a bitviewd from
    # before the merge, which fails supported (4) and every check, one with
    # no-ask can't be asked (2), one with torn fails every check, one with
    # clone-fails answers but can't clone, one with drop-once drops its first
    # clone's connection (255), one with no-take keeps its own store.
    "bash -s -- "*)
        cat > /dev/null
        echo "$host ${cmd#bash -s -- }" >> "$SIM/audits"
        set -- ${cmd#bash -s -- }
        case "$1" in
            supported)
                [ ! -e "$M/no-ask" ] || exit 2
                [ ! -e "$M/no-merge" ] || exit 4
                ;;
            clone)
                if [ -e "$M/drop-once" ]; then rm "$M/drop-once"; exit 255; fi
                [ ! -e "$M/clone-fails" ] && cp "$M/audit" "$SIM/last-clone"
                ;;
            check) [ ! -e "$M/torn" ] && [ ! -e "$M/no-merge" ] ;;
            tail)
                echo "${2:-100}"
                # (lag-once: its first answer misses the block it is still copying.)
                if [ -e "$M/lag-once" ]; then rm "$M/lag-once"; echo lagging; exit 0; fi
                if [ -e "$SIM/follower" ] && [ -s "$M/audit-from" ]; then
                    r="$(sed 's|^http://||; s|:3110$||' "$M/audit-from")"
                    cat "$SIM/m/$r/audit"
                else
                    cat "$M/audit"
                fi
                ;;
            follow)
                if [ -n "${2:-}" ]; then echo "$2" > "$M/audit-from"; else : > "$M/audit-from"; echo 90 > "$M/audit-own"; fi
                echo "$host: follow ${2:-none}" >> "$SIM/events"
                ;;
        esac
        ;;
    *) echo "fake ssh: $host: $cmd" >&2; exit 1 ;;
esac
EOF
printf '#!/bin/bash\n[ "$1" != ls-remote ] || printf "%%s\\trefs/heads/x\\n" "$(cat "$SIM/pin.${3#refs/heads/}")"\n' > "$FAKES/git"
cat > "$FAKES/cf" <<'EOF'
#!/bin/bash
case "$1 $2" in
    'auth whoami') echo '{"authenticated":true}' ;;
    'tunnels list') echo '[]' ;;
    'tunnels config')
        if [ -e "$SIM/empty-ingress.${4#id-}" ]; then
            echo '{"config":{"ingress":[{"service":"http_status:404"}]}}'
        else
            printf '{"config":{"ingress":[{"hostname":"%s.invalid"}]}}\n' "${4#id-}"
        fi
        ;;
    'cache purge')
        while [ "$1" != --body ]; do shift; done
        tunnel="$(jq -er '.hosts[0] | rtrimstr(".invalid")' <<< "$2")" || exit 1
        echo "$tunnel" >> "$SIM/purges"
        [ ! -e "$SIM/fail-purge.$tunnel" ] || exit 1
        states="$(for holder in "$SIM"/m/*; do
            if [ "$(cat "$holder/down")" = 0 ] && grep -qx "$tunnel" "$holder/applied"; then
                paste "$holder/running" "$holder/cache_running"
            fi
        done | sort -u)"
        [ "$(wc -l <<< "$states")" -eq 1 ] || echo "$tunnel" >> "$SIM/premature-purges"
        echo '{"id":"fixture"}'
        ;;
    *) exit 1 ;;
esac
EOF
printf '#!/bin/bash\necho %s >&2\n' "'password: \"pw\"'" > "$FAKES/security"
# rsync of the audit copies: a local destination is made, nothing copied.
printf '#!/bin/bash\nfor a; do :; done\ncase "$a" in *:*) ;; *) mkdir -p "$a" ;; esac\n' > "$FAKES/rsync"
printf '#!/bin/bash\n' > "$FAKES/sleep"
# Nothing reaches a server or Cloudflare: a call to either fails, said.
for tool in scp curl; do printf '#!/bin/bash\necho "fake %s: $*" >&2\nexit 1\n' "$tool" > "$FAKES/$tool"; done
chmod +x "$FAKES"/*
for tool in ssh scp curl cf; do
    [ "$(PATH="$FAKES:$PATH" command -v "$tool")" = "$FAKES/$tool" ] || { echo "the fake $tool is not first on PATH: nothing run"; exit 1; }
done


# The four minis: m4-1 and m6-1 serving prod at PROD, with prod's tunnel,
# m4-2 and m6-2 out of it at NEXT; each with its own.
sim_setup() {
    rm -rf "$SIM"
    mkdir -p "$SIM/pc" "$SIM/server" "$SIM/home"
    mkdir -p "$SIM/shared"
    cp "$REPO/server/audits.sh" "$REPO/server/external.sh" "$SIM/server/"
    cp "$REPO/shared/path-guard.sh" "$SIM/shared/"
    cp "$REPO/pc/fleet" "$REPO/pc/fleet.conf" "$SIM/pc/"
    for name in prod m4-1 m4-2 m6-1 m6-2; do
        echo "$name $(printf '{"t":"id-%s"}' "$name" | base64)"
    done > "$SIM/pc/.tunnels"
    echo cf1 > "$SIM/cf_version"
    echo "$1" > "$SIM/pin.prod"
    sim_mini m4-1 prod "$1" prod
    sim_mini m6-1 prod "$1" prod
    sim_mini m4-2 next "$2"
    sim_mini m6-2 next "$2"
    : > "$SIM/events"
    : > "$SIM/purges"
    : > "$SIM/fetched"
    : > "$SIM/audits"
    : > "$SIM/merged"
    rm -f "$SIM/changes"
}
# SERVER in MODE, running VERSION, serving TUNNEL... and its own.
sim_mini() {
    local server="$1" mode="$2" version="$3" m="$SIM/m/$1"
    shift 3
    mkdir -p "$m"
    echo "$mode $version" > "$m/mode"
    echo "$mode" > "$m/running_mode"
    echo "$version" | tee "$m/installed" > "$m/running"
    echo default | tee "$m/cache_installed" > "$m/cache_running"
    echo cf1 | tee "$m/cf_installed" > "$m/cf_running"
    echo 0 | tee "$m/down" > "$m/job"
    echo "store-$server" > "$m/audit"
    printf '%s\n' "$@" "$server" | tee "$m/tokens" > "$m/applied"
}
# Run fleet ARGS... as a process group of its own.
sim_fleet() {
    local status=0
    set -m
    PATH="$FAKES:$PATH" HOME="$SIM/home" "$SIM/pc/fleet" "$@" > "$SIM/out" 2>&1 &
    echo "$!" > "$SIM/pgid"
    wait "$!" || status=$?
    set +m
    return "$status"
}
# Whether every snapshot kept prod at two servers.
sim_floors() {
    awk -F ' [|] ' '{ for (i = 2; i <= NF; i++) { split($i, f, ":"); if (split(f[2], h, " ") < 2) bad = 1 } }
        END { exit bad }' "$SIM/events"
}
# Whether SERVER records its own audits: its audit-from there and empty (never
# removed: bitviewd warns when it is absent).
records_own() {
    [ -e "$SIM/m/$1/audit-from" ] && [ ! -s "$SIM/m/$1/audit-from" ]
}
# Whether the servers PROD (a list) serve prod at prod's pin, and the others
# next at NEXT with no tunnel but their own, each serving.
sim_final() {
    local prod="$1" next="$2" server want version
    for server in m4-1 m6-1 m4-2 m6-2; do
        if contains "$prod" "$server"; then want=prod version="$(cat "$SIM/pin.prod")"; else want='' version="$next"; fi
        [ "$(printf '%s\n' $want "$server" | sort | xargs)" = "$(sort "$SIM/m/$server/applied" | xargs)" ] &&
            [ "$(cat "$SIM/m/$server/running")" = "$version" ] &&
            [ "$(cat "$SIM/m/$server/down")" = 0 ] && [ ! -e "$SIM/m/$server/old" ] || return 1
    done
}
# Whether no snapshot showed prod's tunnel on servers at two versions.
sim_one_version() {
    ! awk -F ' [|] ' '{ for (i = 2; i <= NF; i++) { split($i, f, ":"); n = split(f[2], h, " "); delete v; c = 0
        for (j = 1; j <= n; j++) { sub(/.*@/, "", h[j]); if (!(h[j] in v)) { v[h[j]]; c++ } } if (c > 1) bad = 1 } }
        END { exit !bad }' "$SIM/events"
}
# Whether no server of the prod pair (m4-1 m6-1) was readied in any run since setup.
sim_a_untouched() {
    ! grep -qE '^m[46]-1 ' "$SIM/fetched"
}
# Whether SERVER was readied (ship fetch) since setup.
fetched_on() {
    grep -q "^$1 " "$SIM/fetched"
}
# A release's install of VERSION on SERVER...: its binary in place, which the
# next ship apply starts (a release's own job restarts it at once).
sim_install() {
    local version="$1" server
    shift
    for server; do
        echo "$version" > "$SIM/m/$server/installed"
        echo "next $version" > "$SIM/m/$server/mode"
    done
}

# fleet update installs no Bitview: the pair out of prod keeps its version.
sim_setup P0 N0
echo cf2 > "$SIM/cf_version"
check "fleet update leaves Bitview as installed, updating the rest (cloudflared)" eval \
    'sim_fleet update && sim_final "m4-1 m6-1" N0 && [ "$(cat "$SIM/m/m4-2/cf_running")" = cf2 ] && [ "$(cat "$SIM/m/m4-1/cf_running")" = cf1 ]'
check "ship fetch is asked for no mode or version" eval \
    '[ "$(grep -cE "^m[46]-2 .nice -n 10 [^ ]*/ship fetch.\$" "$SIM/fetched")" = 2 ] && [ "$(($(wc -l < "$SIM/fetched")))" = 2 ]'

# A version a release installed on the pair out of prod starts there, prod untouched.
sim_setup P0 N0
sim_install N1 m4-2 m6-2
check "a version a release installed starts on the pair out of prod" eval 'sim_fleet update && sim_final "m4-1 m6-1" N1'
check "with the floors kept throughout" sim_floors
check "the prod pair untouched and serving prod throughout" eval \
    'sim_a_untouched && ! grep -q "prod:[^|]*m[46]-2@" "$EVENTS"'
check "each server's Bitview gets its own address, the pair's here" \
    diff <(printf 'https://%s.bitview.space\n' m4-2 m6-2) <(cat "$SIM"/m/m4-2/public-url "$SIM"/m/m6-2/public-url)
check "each mini keeping its own tunnel except while it restarts" [ ! -e "$SIM/own_lost" ]

# A promotion of what next runs: a flip, nothing built. Fleet has run before,
# so it holds each tunnel's purge record: the entering servers' restarts on
# their audits, before the flip, purge nothing.
sim_setup P0 N1
sim_fleet tunnels
: > "$SIM/purges"
: > "$EVENTS"
echo N1 > "$SIM/pin.prod"
check "prod's branch moved to what the pair out of prod runs flips" eval 'sim_fleet update && sim_final "m4-2 m6-2" P0'
check "fleet records prod's commit and its previous at the flip" \
    eval '[ "$(cat "$SIM/home/Library/Application Support/dots/prod")" = "N1 P0" ]'
check "the pair that left prod keeping its version, the way back" eval '[ "$(cat "$SIM/m/m4-1/running")" = P0 ]'
check "and the floors kept throughout" sim_floors
check "prod's cache purged once, after the flip" eval \
    '[ "$(grep -cx prod "$SIM/purges")" = 1 ] && [ ! -e "$SIM/premature-purges" ]'
check "both entering servers restart on their merged audits before prod moves to them" eval \
    '[ "$(sort "$SIM/merged" | xargs)" = "m4-2 m6-2" ] &&
     [ "$(grep -n "prod:[^|]*m[46]-2@" "$EVENTS" | head -n 1 | cut -d : -f 1)" -gt \
       "$(grep -n "^m6-2: restart" "$EVENTS" | cut -d : -f 1)" ]'
check "taking one copy, of the recorder's store (m4-1, the first M4 in prod)" eval \
    '[ "$(awk "\$2 == \"clone\" { print \$1 }" "$SIM/audits" | xargs)" = m4-1 ]'
check "the recorder moved to m4-2, named before m4-1 left; m6-2 copies it, those out of prod record their own" eval \
    'records_own m4-2 && [ "$(cat "$SIM/m/m6-2/audit-from")" = http://m4-2:3110 ] &&
     records_own m4-1 && records_own m6-1 &&
     [ "$(grep -n "^m6-2: follow http://m4-2:3110" "$EVENTS" | cut -d : -f 1)" -lt "$(grep -n "^m4-1: set m4-1 |" "$EVENTS" | cut -d : -f 1)" ]'
check "fleet role names the new roles" eval \
    'sim_fleet role && [ "$(sort "$SIM/out" | xargs)" = "m4-1 next m4-2 prod m6-1 next m6-2 prod" ]'
echo P0 > "$SIM/pin.prod"
check "prod pushed back to what the pair that left runs flips back at once" eval \
    'sim_fleet update && sim_final "m4-1 m6-1" N1 && sim_floors'

# prod's branch at a commit no server runs: nothing moves, the run says so.
sim_setup P0 N0
echo C1 > "$SIM/pin.prod"
check "prod moved to a commit no server runs: prod stays, nothing installed, the run ends incomplete, saying so" eval \
    'status_is 5 sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m6-1/applied" &&
     [ "$(cat "$SIM/m/m4-2/running")" = N0 ] && grep -q "which 0 server(s) run, under its floor of 2" "$SIM/out" && sim_floors'
check "fleet status says so too, and names the holders prod still" eval \
    'sim_fleet status; grep -q "which 0 server(s) run" "$SIM/out" && grep -q "^m4-1 *prod " "$SIM/out" && grep -q "^m4-2 *next " "$SIM/out"'

# A promotion of what the pair out of prod runs, after its install: IndexNow told
# once, and killed after any change, a rerun ends the same.
sim_install_promoted() {
    sim_setup P0 N0
    sim_install N1 m4-2 m6-2
    sim_fleet update > /dev/null
    rm -f "$SIM/changes"
    : > "$EVENTS"
    echo N1 > "$SIM/pin.prod"
}
sim_install_promoted
mkdir -p "$SIM/home/Developer/mono/scripts" "$SIM/home/Library/Application Support/dots"
printf '#!/bin/bash\necho "$1 $2" >> "$SIM/announced"\n' > "$SIM/home/Developer/mono/scripts/indexnow.sh"
chmod +x "$SIM/home/Developer/mono/scripts/indexnow.sh"
echo P0 > "$SIM/home/Library/Application Support/dots/indexnow-prod"
check "prod moved to what the pair out of prod was given: it takes prod" eval 'sim_fleet update && sim_final "m4-2 m6-2" P0 && sim_floors'
check "IndexNow told once, of the old prod commit to the new, after the flip" \
    [ "$(cat "$SIM/announced")" = "P0 N1" ]
total="$(cat "$SIM/changes")"
for at in $(seq 1 "$total"); do
    (
        SIM="$TMP/sim.$at"
        sim_install_promoted
        KILL_AT="$at" sim_fleet update
        rm -f "$SIM/changes"
        sim_fleet update && sim_floors && sim_final "m4-2 m6-2" P0 &&
            [ "$(grep -cx prod "$SIM/purges")" -ge 1 ] && [ ! -e "$SIM/premature-purges" ] || echo "$at" >> "$TMP/broken"
    ) > /dev/null 2>&1 &
    [ $((at % 8)) -ne 0 ] || wait
done
wait
check "killed after any of its $total changes (mid-flip), a rerun ends the same, floors kept, prod purged" \
    eval '[ "$total" -gt 3 ] && [ ! -e "$TMP/broken" ]'

# An audit copy that fails its check twice leaves prod where it is.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
touch "$SIM/m/m6-2/torn"
check "a copy failing its check twice keeps the flip from happening, m6-2 not restarted" eval \
    '! sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && ! grep -qx prod "$SIM/m/m4-2/applied" &&
     ! grep -qx m6-2 "$SIM/merged" && sim_floors && sim_one_version'
# So does a leaving server that answers but whose store can't be copied.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
touch "$SIM/m/m4-1/clone-fails"
check "a leaving server answering without a copy of its audits keeps the flip from happening" eval \
    '! sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && ! grep -qx prod "$SIM/m/m4-2/applied" &&
     [ ! -s "$SIM/merged" ] && sim_floors'
# A flip to a build from before the merge (a flip back) takes prod, saying it
# carries no history.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
touch "$SIM/m/m4-2/no-merge" "$SIM/m/m6-2/no-merge"
check "a flip to a build without the audit merge happens, nothing merged, said loudly" eval \
    'sim_fleet update && sim_final "m4-2 m6-2" P0 && [ ! -s "$SIM/merged" ] && grep -q "takes prod with NO audit history" "$SIM/out"'
# A bitviewd that can't be asked whether it merges is no build without the
# merge: the flip waits.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
touch "$SIM/m/m6-2/no-ask"
check "an entering server that can't be asked about the merge keeps the flip from happening" eval \
    '! sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && ! grep -qx prod "$SIM/m/m6-2/applied" &&
     ! grep -qx m6-2 "$SIM/merged" && sim_floors && sim_one_version'
# One dropped connection to a leaving server that answered the probe is tried again.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
touch "$SIM/m/m4-1/drop-once"
check "a dropped connection while copying m4-1's audits is tried again, and the flip carries them" eval \
    'sim_fleet update && sim_final "m4-2 m6-2" P0 && [ "$(grep -cx "m4-1 clone" "$SIM/audits")" = 2 ] &&
     ! grep -q "m4-1.*left out" "$SIM/out"'
# A run cut short once prod's tunnels began to move: the rerun merges nothing again.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
{ KILL_WHEN='m[46]-2: set [^|]*prod [|]' sim_fleet update; } 2> /dev/null
check "(cut short with prod half moved)" eval '! sim_final "m4-2 m6-2" P0 && grep -q "prod:[^|]*m[46]-2@" "$EVENTS"'
check "a rerun after prod's tunnels began to move finishes the flip without merging again" eval \
    'sim_fleet update && sim_final "m4-2 m6-2" P0 && sim_floors && [ "$(sort "$SIM/merged" | xargs)" = "m4-2 m6-2" ]'

# A fetch that fails leaves that server as it is, and prod where it is.
sim_setup P0 N0
touch "$SIM/m/m6-2/fetch_fails"
check "a next server whose fetch fails is left as it is, the run fails, prod untouched" eval \
    '! sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m6-1/applied" &&
     ! grep -qx prod "$SIM/m/m4-2/applied" && grep -qx m6-2 "$SIM/m/m6-2/applied" && sim_floors'

# A prod server gone: the servers out of prod on prod's commit join it; on
# another commit they can't, as nothing builds it there.
sim_setup P0 P0
touch "$SIM/m/m6-1/unreachable"
check "a prod server that does not answer has the servers on prod's commit join prod, each synced" eval \
    '! sim_fleet update && grep -qx prod "$SIM/m/m4-2/applied" && grep -qx prod "$SIM/m/m6-2/applied" &&
     grep -qx prod "$SIM/m/m4-1/applied" && [ "$(sort "$SIM/merged" | xargs)" = "m4-2 m6-2" ]'
sim_setup P0 N0
touch "$SIM/m/m6-1/unreachable"
check "and servers on another commit stay out, nothing built, the run failing, prod on one said loudly" eval \
    '! sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && ! grep -qx prod "$SIM/m/m4-2/applied" &&
     [ "$(cat "$SIM/m/m4-2/running")" = N0 ] && grep -q "held ready by 1 server(s) at prod.s commit, under its floor of 2" "$SIM/out"'

# A next server gone: no flip, prod untouched, the run fails.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
touch "$SIM/m/m6-2/unreachable"
check "a next server that does not answer keeps its pair off prod, and the run fails" eval \
    '! sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m6-1/applied" &&
     ! grep -qx prod "$SIM/m/m4-2/applied" && sim_floors'
# What brain's fleet-build/release.sh reads of fleet status (status_now, not_ready):
# it exits 0 with a server unreachable, each given server on its own line as
# "SERVER ROLE LINE", the one that does not answer with "unreachable" third.
check "fleet status of next exits 0, a line each, the unreachable one said third" eval \
    'sim_fleet status m4-2 m6-2 && [ "$(awk "\$1 ~ /^m[46]-2$/ { print \$1, \$2, \$3 }" "$SIM/out" | grep unreachable)" = "m6-2 next unreachable" ] &&
     grep -q "^m4-2 *next next " "$SIM/out"'

# A job of fleet's still running on a next server (an earlier run's build).
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
echo > "$SIM/m/m4-2/job"
check "a next server with a job running takes no prod" eval \
    'sim_fleet tunnels && grep -qx prod "$SIM/m/m4-1/applied" && ! grep -qx prod "$SIM/m/m4-2/applied"'
echo 0 > "$SIM/m/m4-2/job"
check "and once it ends, fleet tunnels flips" eval 'sim_fleet tunnels && sim_final "m4-2 m6-2" P0 && sim_floors'

# A hold for timed work on a next server.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
mkdir -p "$SIM/home/Developer/brain/bin"
printf '#!/bin/bash\ncase "$1" in status) echo "held: bench since 2026-11-23T09:08:14Z (9 min)" ;; take) echo "$2" >> "$SIM/takes"; exit 75 ;; esac\n' \
    > "$SIM/home/Developer/brain/bin/m6-2-lock"
chmod +x "$SIM/home/Developer/brain/bin/m6-2-lock"
check "a held next server keeps its pair off prod, untouched" eval \
    'sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && ! fetched_on m6-2 && sim_floors'
echo P0 > "$SIM/pin.prod"
check "fleet update leaves it alone, taking no hold, saying so" eval \
    'sim_fleet update && [ ! -e "$SIM/takes" ] && ! fetched_on m6-2 && grep -q "m6-2 is held for timed work: left alone" "$SIM/out"'
check "while the holder's own run, with --force, updates it" eval \
    'sim_fleet update --force m6-2 && fetched_on m6-2 && [ ! -e "$SIM/takes" ]'

# A release's own hold on a next server, named in FLEET_HOLDER.
sim_setup P0 N1
echo N1 > "$SIM/pin.prod"
mkdir -p "$SIM/home/Developer/brain/bin"
printf '#!/bin/bash\ncase "$1" in status) echo "held: release-1 since 2026-11-23T09:08:14Z (9 min)" ;; take) echo "$2" >> "$SIM/takes"; exit 75 ;; esac\n' \
    > "$SIM/home/Developer/brain/bin/m6-2-lock"
chmod +x "$SIM/home/Developer/brain/bin/m6-2-lock"
check "a hold named in FLEET_HOLDER is fleet's own: its pair takes prod, the lock not taken" eval \
    'FLEET_HOLDER=release-1 sim_fleet update && grep -qx prod "$SIM/m/m6-2/applied" && [ ! -e "$SIM/takes" ] && sim_final "m4-2 m6-2" P0 && sim_floors'

# The pair out of prod restarts at once, each let go once it serves: m6-2 re-indexes
# three times as long, and the locks log their takes and releases as events.
# (sleep does nothing here: m4-2's polls outlast the start of m6-2's job.)
# (HOLDER: a hold each lock starts with.)
sim_locks() {
    sim_setup P0 N0
    sim_install N1 m4-2 m6-2
    echo 4 > "$SIM/m/m4-2/recompute"
    echo 12 > "$SIM/m/m6-2/recompute"
    mkdir -p "$SIM/home/Developer/brain/bin"
    for server in m4-2 m6-2; do
        printf '#!/bin/bash
    f="$SIM/lock-%s"
    case "$1" in
    status) if [ -s "$f" ]; then echo "held: $(cat "$f") since x"; else echo free; fi ;;
    take) echo "$2" > "$f" ;;
    release) [ "$(cat "$f" 2>/dev/null)" = "$2" ] || exit 1; : > "$f"; echo "%s: hold of $2 ends" >> "$SIM/events" ;;
    esac
    ' \
            "$server" "$server" > "$SIM/home/Developer/brain/bin/$server-lock"
        chmod +x "$SIM/home/Developer/brain/bin/$server-lock"
    done
    [ -z "${1:-}" ] || for server in m4-2 m6-2; do echo "$1" > "$SIM/lock-$server"; done
}
sim_locks
line() { grep -n "$1" "$EVENTS" | head -1 | cut -d : -f 1; }
check "both next servers restart before either serves again" eval \
    'sim_fleet update && sim_final "m4-1 m6-1" N1 && sim_floors &&
     [ "$(line "^m6-2: restart")" -lt "$(line "^m4-2: serving again")" ] && [ "$(line "^m4-2: restart")" -lt "$(line "^m6-2: serving again")" ]'
check "m4-2, serving first, is let go before m6-2 serves; both let go once" eval \
    '[ "$(line "^m4-2: hold of fleet-auto ends")" -lt "$(line "^m6-2: serving again")" ] &&
     [ "$(grep -c "hold of fleet-auto ends" "$EVENTS")" = 2 ] && [ ! -s "$SIM/lock-m4-2" ] && [ ! -s "$SIM/lock-m6-2" ]'
sim_locks release-1
check "a release's holds stay through its restarts" eval \
    'FLEET_HOLDER=release-1 sim_fleet update && sim_final "m4-1 m6-1" N1 && ! grep -q "hold of" "$EVENTS" &&
     [ "$(cat "$SIM/lock-m4-2")" = release-1 ] && [ "$(cat "$SIM/lock-m6-2")" = release-1 ]'
rm -f "$SIM/home/Developer/brain/bin/"m[46]-2-lock

# Prod never restarts.
sim_setup P0 N0
check "a prod server is never restarted: its tunnels would fall below their floor" eval \
    '! sim_fleet restart m4-1 && grep -q "below its floor of 2" "$SIM/out" && [ ! -s "$EVENTS" ]'
check "a next server restarts" eval \
    'sim_fleet restart m4-2 && sim_floors && sim_final "m4-1 m6-1" N0'

sim_setup P0 N0
first=m4-1
touch "$SIM/m/$first/unreachable"
check "an unobserved holder blocks only its tunnels from purging" eval \
    'status_is 1 sim_fleet tunnels && grep -q "Skipping the cache purge of prod" "$SIM/out" &&
     ! grep -qx prod "$SIM/purges" && grep -qx m4-2 "$SIM/purges"'

broken=''
for at in 1 2 3 4 5 6; do
    sim_setup P0 N0
    sim_install N1 m4-2 m6-2
    echo "$at" > "$SIM/m/m6-2/fail_state"
    sim_fleet update
    sim_floors && sim_fleet update && sim_final "m4-1 m6-1" N1 || broken="$broken $at"
done
check "a mini that does not answer a probe keeps its tunnels, and a rerun ends right" [ -z "$broken" ]

sim_setup P0 N0
rm "$SIM/m/m6-2/tokens" "$SIM/m/m6-2/applied"
touch "$SIM/m/m6-2/applied"
check "a new mini gets its tunnels and its own" eval 'sim_fleet update && sim_final "m4-1 m6-1" N0'

sim_setup P0 N0
for server in m4-2 m6-2; do touch "$SIM/m/$server/old"; done
sim_fleet update
check "the pair's workloads from before tunnels.sh's state restart in turn, within two runs" eval \
    'sim_floors && { sim_final "m4-1 m6-1" N0 || { sim_fleet update && sim_floors && sim_final "m4-1 m6-1" N0; }; }'

# A next mini whose fetch failed takes its tunnel back.
sim_setup P0 N0
touch "$SIM/m/m4-2/fetch_fails"
sim_fleet update
rm "$SIM/m/m4-2/fetch_fails"
check "a mini whose fetch failed, restarted, takes its tunnel back" eval \
    'sim_fleet restart m4-2 && sim_floors && grep -qx m4-2 "$SIM/m/m4-2/applied"'

# A cache-affecting change on the pair out of prod purges its own hosts alone, at the same build.
sim_setup P0 N0
sim_fleet update
: > "$SIM/purges"
for server in m4-2 m6-2; do echo changed > "$SIM/m/$server/cache_installed"; done
check "a flag change on the pair out of prod restarts it and purges its own hosts alone" eval \
    'sim_fleet update && [ "$(sort -u "$SIM/purges" | xargs)" = "m4-2 m6-2" ] && [ ! -e "$SIM/premature-purges" ]'


# Step 2: all four serve prod, each out only for timed work, back by join.
# All four at P serving prod, synced to m4-1, the recorder.
sim_four() {
    local server
    sim_setup "$1" "$1"
    for server in m4-2 m6-2; do printf 'prod\n%s\n' "$server" | tee "$SIM/m/$server/tokens" > "$SIM/m/$server/applied"; done
    sim_fleet tunnels > /dev/null
    : > "$EVENTS"
    : > "$SIM/audits"
    : > "$SIM/merged"
}
# SERVER held as NAME (none: free), as its lock grants a hold after fleet leave.
sim_hold() {
    mkdir -p "$SIM/home/Developer/brain/bin"
    printf '#!/bin/bash\nf="$SIM/lock-%s"\ncase "$1" in status) if [ -s "$f" ]; then echo "held: $(cat "$f") since x"; else echo free; fi ;; take) [ ! -s "$f" ] || [ "$(cat "$f")" = "$2" ] || exit 75; echo "$2" > "$f" ;; release) : > "$f" ;; esac\n' \
        "$1" > "$SIM/home/Developer/brain/bin/$1-lock"
    chmod +x "$SIM/home/Developer/brain/bin/$1-lock"
    printf %s "${2:-}" > "$SIM/lock-$1"
}
sim_four P0
check "four serve: the recorder m4-1 records, the three others copy it" eval \
    'records_own m4-1 && for s in m6-1 m4-2 m6-2; do [ "$(cat "$SIM/m/$s/audit-from")" = http://m4-1:3110 ] || exit 1; done'
check "four serve, a hold's leave on m6-2: out at once, its own tunnel kept, 0" eval \
    'sim_fleet leave m6-2 && sim_final "m4-1 m6-1 m4-2" P0 && sim_floors && records_own m6-2'
sim_hold m6-2 bench
check "three serve, a second leave (m4-2): out, 0" eval 'sim_fleet leave m4-2 && sim_final "m4-1 m6-1" P0 && sim_floors'
sim_hold m4-2 seat
check "two serve, a third leave (m6-1): 75, nothing changed, said" eval \
    'status_is 75 sim_fleet leave m6-1 && sim_final "m4-1 m6-1" P0 && grep -q "below its floor of 2" "$SIM/out"'
check "a leave of a server out of prod: 0, nothing changed" eval 'sim_fleet leave m4-2 && sim_final "m4-1 m6-1" P0'
check "fleet role names those out next" eval \
    'sim_fleet role && [ "$(sort "$SIM/out" | xargs)" = "m4-1 prod m4-2 next m6-1 prod m6-2 next" ]'
: > "$EVENTS"
check "a join after a bench (its store its own), under the bench's hold: seeded from the recorder's, then in prod" eval \
    'FLEET_HOLDER=bench sim_fleet join m6-2 && sim_final "m4-1 m6-1 m6-2" P0 && [ "$(cat "$SIM/merged")" = m6-2 ] &&
     [ "$(cat "$SIM/m/m6-2/audit")" = store-m4-1 ] && [ "$(cat "$SIM/m/m6-2/audit-from")" = http://m4-1:3110 ] && sim_floors'
sim_hold m6-2
echo none > "$SIM/m/m4-2/audit"
: > "$SIM/merged"
touch "$SIM/m/m4-2/no-take"
check "a join whose audits still differ after the seed: refused (1), out of prod, said" eval \
    'FLEET_HOLDER=seat status_is 1 sim_fleet join m4-2 && ! grep -qx prod "$SIM/m/m4-2/applied" && grep -q "audits still differ" "$SIM/out" &&
     records_own m4-2'
rm "$SIM/m/m4-2/no-take"
check "a from-zero server (no store) seeded, then joins" eval \
    'FLEET_HOLDER=seat sim_fleet join m4-2 && sim_final "m4-1 m6-1 m4-2 m6-2" P0 && [ "$(cat "$SIM/m/m4-2/audit")" = store-m4-1 ]'
check "a join of a server held by another: refused (1), said" eval \
    'sim_fleet leave m6-2 && sim_hold m6-2 bench && status_is 1 sim_fleet join m6-2 && grep -q "held (bench)" "$SIM/out"'
sim_hold m4-2
sim_hold m6-2
sim_fleet tunnels > /dev/null
: > "$SIM/merged"
: > "$EVENTS"
check "the recorder leaving: m4-2 named first, then m4-1 out" eval \
    'sim_fleet leave m4-1 && sim_final "m6-1 m4-2 m6-2" P0 && records_own m4-2 &&
     [ "$(cat "$SIM/m/m6-1/audit-from")" = http://m4-2:3110 ] &&
     [ "$(grep -n "^m4-2: follow none" "$EVENTS" | cut -d : -f 1)" -lt "$(grep -n "^m4-1: set m4-1 |" "$EVENTS" | cut -d : -f 1)" ]'
touch "$SIM/follower"
check "with bitviewd's copy (the follower), a join needs no seed: it follows, then matches; m4-2 stays the recorder" eval \
    'sim_fleet join m4-1 && [ ! -s "$SIM/merged" ] && sim_final "m4-1 m6-1 m4-2 m6-2" P0 &&
     [ "$(cat "$SIM/m/m4-1/audit-from")" = http://m4-2:3110 ] && records_own m4-2'
rm "$SIM/follower"
sim_fleet leave m6-2 > /dev/null
echo N9 > "$SIM/m/m6-2/installed"
echo N9 > "$SIM/m/m6-2/running"
check "a join of a server on another commit: refused (1), said" eval \
    'status_is 1 sim_fleet join m6-2 && grep -q "not prod.s" "$SIM/out" && ! grep -qx prod "$SIM/m/m6-2/applied"'
rm "$SIM/m/m4-2/audit-from" "$SIM/m/m6-1/audit-from" "$SIM/m/m6-2/audit-from"
check "an absent audit-from (a mini set up wrong; bitviewd warns) written by the next run: the recorder's empty, a follower's its URL, one out of prod's empty" eval \
    'sim_fleet tunnels && records_own m4-2 && [ "$(cat "$SIM/m/m6-1/audit-from")" = http://m4-2:3110 ] && records_own m6-2'

# Back as soon as it's done: fleet health's hourly join, gains only.
dots_state="$SIM/home/Library/Application Support/dots"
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
check "fleet join with none named takes nobody out and makes no flip that is due: prod stays on P0, never mixed" eval \
    'sim_fleet join && grep -qx prod "$SIM/m/m4-1/applied" && grep -qx prod "$SIM/m/m6-1/applied" &&
     ! grep -qx prod "$SIM/m/m4-2/applied" && sim_one_version'
sim_four P0
sim_fleet leave m6-2 > /dev/null
mkdir -p "$SIM/home/Developer/brain/bin"
printf '#!/bin/bash\n[ "$1" != status ] || printf "free\\nin line: seat\\n"\n' > "$SIM/home/Developer/brain/bin/m6-2-lock"
chmod +x "$SIM/home/Developer/brain/bin/m6-2-lock"
check "a server someone waits for stays out: fleet join m6-2 says who, 0; the hourly join leaves it too" eval \
    'sim_fleet join m6-2 && grep -q "seat waits for it" "$SIM/out" && ! grep -qx prod "$SIM/m/m6-2/applied" &&
     sim_fleet join && ! grep -qx prod "$SIM/m/m6-2/applied"'
sim_four P0
sim_fleet leave m4-2 > /dev/null
echo none > "$SIM/m/m4-2/audit"
touch "$SIM/m/m4-2/no-take"
check "health says when a free server at prod's commit can't be put back (its audits differ)" eval \
    'sim_fleet health; ! grep -qx prod "$SIM/m/m4-2/applied" && grep -q "free, yet out of prod" "$dots_state/failing/out.m4-2" &&
     [ ! -e "$dots_state/failing/out.m6-2" ]'
sim_four P0
sim_fleet leave m6-2 > /dev/null
mkdir -p "$dots_state/fleet.lock"
echo $$ > "$dots_state/fleet.lock/pid"
check "a leave of a server out of prod while another fleet run holds fleet's lock: 0 at once, said" eval \
    'sim_fleet leave m6-2 && grep -q "m6-2 is out of prod" "$SIM/out"'
rm -rf "${dots_state:?}/fleet.lock"

# The recorder: replaced when dead; a join compares every block since it stopped copying, waiting for one in flight.
sim_four P0
touch "$SIM/m/m4-1/unreachable"
check "a dead recorder (m4-1) is replaced by the hourly join: m4-2 records, the others copy it" eval \
    'sim_fleet health; records_own m4-2 && [ "$(cat "$SIM/m/m6-1/audit-from")" = http://m4-2:3110 ] &&
     [ "$(cat "$SIM/m/m6-2/audit-from")" = http://m4-2:3110 ]'
sim_four P0
sim_fleet leave m6-2 > /dev/null
cp "$SIM/m/m4-1/audit" "$SIM/m/m6-2/audit"
: > "$SIM/audits"
touch "$SIM/m/m6-2/lag-once"
check "a join whose first compare misses the block it is copying asks again: no seed" eval \
    'sim_fleet join m6-2 && sim_final "m4-1 m6-1 m4-2 m6-2" P0 && [ ! -s "$SIM/merged" ]'
check "and compares every block since it stopped copying (from 90, noted at its leave), on both" eval \
    'grep -qx "m4-1 tail 100 90" "$SIM/audits" && grep -qx "m6-2 tail 100 90" "$SIM/audits"'

# Each server's keep, as its ship status line ends (brain's install-mini.sh), judged by fleet status and health against
# prod's previous, recorded at the flip, and the 100 GiB limit.
sim_four P0
echo "P0 PP" > "$dots_state/prod"
for server in m4-1 m6-1 m4-2 m6-2; do echo ", keeps PP 0h 1.0 GiB unshared" > "$SIM/m/$server/keep"; done
echo ", keeps C9 0h 1.0 GiB unshared" > "$SIM/m/m6-1/keep"
echo ", keeps PP 0h 1.0 GiB unshared, second copy plugins.aside" > "$SIM/m/m4-2/keep"
echo ", keeps PP 2d 120.5 GiB unshared" > "$SIM/m/m6-2/keep"
sim_fleet status
check "fleet status says each keep: its commit, age and unshared size" grep -q "^m4-1 .*, keeps PP 0h 1.0 GiB unshared$" "$SIM/out"
check "loudly a server at prod's commit keeping another than prod's previous" \
    grep -q "!! m6-1 runs prod's P0 but keeps C9, not prod's previous PP" "$SIM/out"
check "loudly a second copy of the data beside the keep" grep -q "!! m4-2 holds a second copy of its data beside its keep: plugins.aside" "$SIM/out"
check "loudly a keep over 100 GiB of its own" grep -q "!! m6-2's keep holds 120.5 GiB of its own, over 100" "$SIM/out"
sim_fleet health > /dev/null
check "and health keeps the three failing, the good keep fine" eval \
    '[ -e "$dots_state/failing/keep.m6-1" ] && [ -e "$dots_state/failing/keep.m4-2" ] && [ -e "$dots_state/failing/keep.m6-2" ] &&
     [ ! -e "$dots_state/failing/keep.m4-1" ]'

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
check "the flip brings it back to two: the pair takes prod (synced), m4-1 leaves, m4-2 records" eval \
    '! sim_fleet tunnels && grep -qx prod "$SIM/m/m4-2/applied" && grep -qx prod "$SIM/m/m6-2/applied" &&
     ! grep -qx prod "$SIM/m/m4-1/applied" && records_own m4-2 &&
     [ "$(cat "$SIM/m/m6-2/audit-from")" = http://m4-2:3110 ]'
sim_four P0
sim_fleet leave m4-2 > /dev/null
sim_install C1 m4-2
echo C1 > "$SIM/m/m4-2/running"
echo C1 > "$SIM/pin.prod"
: > "$EVENTS"
check "prod moved to a commit one server runs: nothing moves, never two versions behind prod, said" eval \
    'status_is 5 sim_fleet update && grep -qx prod "$SIM/m/m4-1/applied" && ! grep -qx prod "$SIM/m/m4-2/applied" &&
     sim_one_version && grep -q "which 1 server(s) run" "$SIM/out"'

finish
