# shellcheck shell=bash disable=SC2016,SC2034,SC2329 # sourced: its globals and helpers are the tests'
# The whole of pc/fleet, end to end, against a model of the four minis, for
# tests/fleet.sh and brain's checks that drive fleet (server-lock's gate):
# sourced after lib.sh, or with REPO (this repository) and TMP (a scratch
# directory) set and contains defined.
# A fake ssh answers for the minis from $SIM/m/NAME, and appends to $SIM/events, at each
# change of the tunnels a serving mini runs, who serves each, at which version.
# KILL_AT and KILL_WHEN stop the run's process group at a selected change.
export SIM="$TMP/sim"
EVENTS="$SIM/events"
FAKES="$TMP/fakes"
mkdir -p "$FAKES"
cat > "$FAKES/tailscale" <<'EOF'
#!/bin/bash
for d in "$SIM"/m/*; do printf '%s\n' "${d##*/}"; done |
    jq -Rn '{MagicDNSSuffix: "ts.net", Peer: [inputs | {key: ., value: {OS: "macOS", DNSName: (. + ".ts.net.")}}] | from_entries}'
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
            # A restart on the recorder's copy fleet staged (sync_server): the
            # store on disk as $M/audit holds it, the copy staged, then the
            # real audits.sh place; bitviewd's open then merges import/*
            # into the store, a copy's block winning, and deletes none (with
            # no-take it drops the import unmerged).
            *"ship stop bitviewd && if "*"audits.sh place; then "*)
                # (die-once: the run is killed as the seed's restart starts, as a Ctrl+C or a reboot would.)
                if [ -e "$M/die-once" ]; then rm "$M/die-once"; kill -9 -- -"$(cat "$SIM/pgid")"; exit 255; fi
                echo "$host" >> "$SIM/merged"
                ext="$M/ext" store="$M/ext/bitview/mempool/audits"
                rm -rf "$ext"
                mkdir -p "$store" "$ext/bitview/mempool/audits-stage/1-copy"
                cp "$M/audit" "$store/blocks"
                cp "$SIM/last-clone" "$ext/bitview/mempool/audits-stage/1-copy/blocks"
                SIM_EXT="$ext" bash "$SIM/place/server/audits.sh" place > /dev/null 2>&1 || echo 1 > "$M/job"
                if [ -d "$store/import" ]; then
                    [ -e "$M/no-take" ] || cat "$store"/import/*/blocks "$store/blocks" 2> /dev/null | awk '!seen[$1]++' | sort > "$ext/merged"
                    mv "$ext/merged" "$store/blocks" 2> /dev/null || :
                    rm -rf "$store/import"
                fi
                cat "$store/blocks" > "$M/audit" 2> /dev/null || : > "$M/audit"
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
    # (The volume's free space as df -h says it, from $M/free: 800Gi unless set.)
    *"ship status") echo "$(cut -d ' ' -f 1 "$M/mode") v0.1.0#$(get running), $(get free || echo 800Gi) free, dots x$(get keep)" ;;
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
                    r="$(sed 's|^http://||; s|\..*||' "$M/audit-from")"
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
    'tunnels connections')
        # (A connector for each machine up whose cloudflared runs the tunnel, answering or not.)
        for holder in "$SIM"/m/*; do
            [ "$(cat "$holder/down")" = 0 ] && grep -qx "${5#id-}" "$holder/applied" && echo "${holder##*/}"
        done | jq -R . | jq -s 'map({id: ., conns: [1]})'
        ;;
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
    # audits.sh place as a mini runs it, on the mini's $SIM_EXT, its bitviewd stopped.
    mkdir -p "$SIM/place/server" "$SIM/place/shared"
    cp "$REPO/server/audits.sh" "$SIM/place/server/"
    cp "$REPO/shared/path-guard.sh" "$SIM/place/shared/"
    echo 'EXTERNAL_VOLUME="${SIM_EXT:?}"' > "$SIM/place/server/external.sh"
    printf '#!/bin/bash\nexit 1\n' > "$SIM/place/server/workloads.sh"
    chmod +x "$SIM/place/server/workloads.sh"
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
    # (Its audit store: a block's audit a line, the block first.)
    echo "B1 store-$server" > "$m/audit"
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
