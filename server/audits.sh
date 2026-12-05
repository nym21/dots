#!/usr/bin/env bash
set -euo pipefail

# The file work of fleet's audit seed (sync_server in pc/fleet), on this mini.
# Bitview's block audits are observations of its own mempool and can't be
# rebuilt from the chain, so a server joining prod whose audits differ from
# the recorder's takes the recorder's store in place of its own: a copy,
# checked here with the installed bitviewd, put alone in an emptied store's
# import/, from which bitviewd rebuilds the store when it opens it (it merges
# <store>/import/*, in name order, and removes import/). Its own store goes
# first, as a merge keeps every block the copy lacks: so the seeded server
# holds exactly the recorder's audits. fleet streams this file, after
# path-guard.sh and external.sh, for every step but place, which runs in a job
# on the joining server from its own dots.
#
#   audits.sh supported    whether the installed bitviewd merges audit copies: 0 yes, 4 no
#   audits.sh clone        an APFS clone of this mini's store into OUT, for fleet to fetch
#   audits.sh clear        remove OUT and fleet's numbered copies in STAGE
#   audits.sh check NAME   bitviewd --checkaudits STAGE/NAME (a copy fleet put there)
#   audits.sh place        the store removed, then every copy in STAGE in its import/, once bitviewd is stopped
#   audits.sh merged       whether the store has no import/ left: bitviewd merged it
#   audits.sh tail [HEIGHT [SINCE]]  the height, then the audit summaries of
#                          blocks HEIGHT (default: the tip) down to SINCE (at
#                          most HEIGHT-2, its default) as Bitview answers them,
#                          "none" for one it has not: what fleet compares
#                          between a server and the recorder
#   audits.sh follow [URL] ~/.config/dots/audit-from, by an atomic rename:
#                          URL, the recorder whose audits bitviewd copies,
#                          written only once it answers from here;
#                          none, empty: this server records its own from now
#                          on, the tip's height noted in ~/.config/dots/audit-own
#                          (fleet compares from there when it joins again).
#                          Never removed: bitviewd warns when it is absent
#
# A copy put in STAGE by hand under a name after the numbers (as "repair")
# stays until a place, and merges last, so it wins.

# Streamed by fleet, path-guard.sh and external.sh came first; run as a file, it sources them.
if ! declare -F guard_path > /dev/null; then
    # shellcheck source=server/external.sh
    source "$(dirname "$0")/external.sh"
    # shellcheck source=shared/path-guard.sh
    source "$(dirname "$0")/../shared/path-guard.sh"
fi
# As workloads.sh runs bitviewd: ssh brings no PATH of the login shell's.
export PATH="$HOME/.cargo/bin:$HOME/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

ROOT="$EXTERNAL_VOLUME/bitview/mempool"
STORE="$ROOT/audits"
OUT="$ROOT/audits-out"
STAGE="$ROOT/audits-stage"

case "$#:${1:-}" in
    1:supported)
        # 4 only when bitviewd ran and lacks the flag: every failure to ask
        # (external.sh's 1, a missing bitviewd, ssh's 255) is another status,
        # which fleet takes as an error, never as a build without the merge.
        # (Read whole first: grep -q ending the pipe early fails it under pipefail.)
        help="$(bitviewd --help)" || exit 2
        case "$help" in *--checkaudits*) ;; *) exit 4 ;; esac
        ;;
    1:clone)
        # A clone of the live store: one write per block makes a torn clone
        # rare, and check refuses one.
        [ -d "$STORE" ] || { echo "no audit store at $STORE" >&2; exit 3; }
        guard_path "$ROOT" "$OUT" "$OUT/import"
        rm -rf "$OUT"
        cp -c -R "$STORE" "$OUT"
        rm -rf "$OUT/import"
        ;;
    1:clear)
        guard_path "$ROOT" "$OUT"
        rm -rf "$OUT"
        for copy in "$STAGE"/[0-9]*; do
            [ -e "$copy" ] || continue
            guard_path "$ROOT" "$copy"
            rm -rf "$copy"
        done
        ;;
    2:check)
        case "$2" in '' | */* | .*) echo "bad copy name $2" >&2; exit 1 ;; esac
        bitviewd --checkaudits "$STAGE/$2"
        ;;
    1:place)
        # The managed bitviewd, not a seat's own of the same name.
        if "$(dirname "$0")/workloads.sh" pid bitviewd >/dev/null; then
            echo "bitviewd runs: its store can't take an import now" >&2
            exit 1
        fi
        [ -n "$(ls -A "$STAGE" 2>/dev/null)" ] || { echo "nothing staged at $STAGE" >&2; exit 1; }
        guard_path "$ROOT" "$STORE"
        rm -rf "$STORE"
        mkdir -p "$STORE/import"
        for copy in "$STAGE"/*; do
            guard_path "$ROOT" "$copy"
            mv "$copy" "$STORE/import/"
        done
        guard_path "$ROOT" "$STAGE"
        rm -rf "$STAGE"
        ;;
    1:merged)
        [ ! -e "$STORE/import" ]
        ;;
    1:tail | 2:tail | 3:tail)
        site=http://localhost:3110
        height="${2:-$(curl -fs "$site/api/blocks/tip/height")}"
        since="${3:-$((height - 2))}"
        case "$height:$since" in *[!0-9:]* | :* | *:) echo "no height: $height, since $since" >&2; exit 1 ;; esac
        [ "$since" -le $((height - 2)) ] || since=$((height - 2))
        echo "$height"
        for ((at = height; at >= since; at--)); do
            hash="$(curl -fs "$site/api/block-height/$at")" && summary="$(curl -fs "$site/api/v1/block/$hash/audit-summary")" ||
                summary=none
            echo "$summary"
        done
        ;;
    1:follow | 2:follow)
        from="$HOME/.config/dots/audit-from"
        mkdir -p "${from%/*}"
        if [ -z "${2:-}" ]; then
            : > "$from.new"
            mv -f "$from.new" "$from"
            own="$HOME/.config/dots/audit-own"
            height="$(curl -fs http://localhost:3110/api/blocks/tip/height)" && [ -n "$height" ] ||
                { echo "no tip height: the audits it records from now on are compared from its last note" >&2; exit 1; }
            printf '%s\n' "$height" > "$own.new"
            mv -f "$own.new" "$own"
        else
            case "$2" in http://*) ;; *) echo "not a base URL: $2" >&2; exit 1 ;; esac
            # bitviewd only warns, a block at a time, when it can't reach it.
            curl -fs -m 10 -o /dev/null "$2/api/blocks/tip/height" ||
                { echo "$2 does not answer from here: audit-from is left as it was" >&2; exit 1; }
            printf '%s\n' "$2" > "$from.new"
            mv -f "$from.new" "$from"
        fi
        ;;
    *)
        echo "Usage: $0 supported | clone | clear | check NAME | place | merged | tail [HEIGHT [SINCE]] | follow [URL]" >&2
        exit 1
        ;;
esac
