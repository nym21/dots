#!/usr/bin/env bash
# One line a minute of totals of the waiting payments, from this machine's Bitview, never an id or an address,
# appended to DIR/YYYY-MM.jsonl. cron runs it; `check [DIR]` says what is wrong with the record, or nothing.
# Fields, stop and start: brain's notes/mono/queue-record/README.md.
set -eu
dir=${2:-$HOME/.local/share/queue-record}
epoch() { date -j -u -f %Y-%m-%dT%H:%MZ "$1" +%s; }
minute() { sed -n 's/^{"t":"\([^"]*\)".*/\1/p'; }

if [ "${1:-}" = check ]; then
    set -- "$dir"/*.jsonl*
    [ -e "$1" ] || { echo "no record in $dir"; exit; }
    first=$(gzip -cdf "$1" | head -1 | minute)
    for f; do last=$f; done
    age=$(( ($(date +%s) - $(epoch "$(gzip -cdf "$last" | tail -1 | minute)")) / 60 ))
    [ "$age" -lt 5 ] || echo "last line is $age min old"
    day=$(date -u -v-1d +%Y-%m-%d)
    # (The day the record began has no full count.)
    if [[ ${first%T*} < $day ]]; then
        missing=$((1440 - $(gzip -cdf "$@" | grep -c "^{\"t\":\"${day}T" || :)))
        # (A release or a reboot costs a few minutes.)
        [ "$missing" -le 10 ] || echo "$missing min missing on $day"
    fi
    exit
fi

mkdir -p "$dir"
exec 9>>"$dir/.lock"
lockf -s -t 0 9 || exit 0 # another run holds this minute
t=$(date -u +%Y-%m-%dT%H:%MZ)
file=$dir/${t%-*T*}.jsonl
[ ! -s "$file" ] || [ "$(tail -1 "$file" | minute)" != "$t" ] || exit 0
get() { curl -fsS -m 10 "http://localhost:3110/api/$1"; }
# An answer that fails ends the run here: the minute is left out.
mempool=$(get mempool)
blocks=$(get v1/fees/mempool-blocks)
height=$(get blocks/tip/height)
# Fixed levels in sat/vB, each holding the vbytes from its rate up to the next: the server's own bins move.
line=$(printf '%s %s %s' "$mempool" "$blocks" "$height" | jq -cs --arg t "$t" '
    [0, .1, .11, .12, .13, .14, .15, .16, .17, .18, .2, .25, .3, .4, .5, .6, .8, 1, 1.25, 1.5,
     2, 2.5, 3, 4, 5, 6, 8, 10, 15, 20, 30, 50, 100, 200, 500, 1000] as $levels
    | .[0] as $m
    | {t: $t, height: .[2], count: $m.count, vsize: $m.vsize, fee: $m.total_fee,
       levels: (reduce $m.fee_histogram[] as [$rate, $vsize] ([$levels[] | 0];
           .[([$levels[] | select(. <= $rate)] | length) - 1] += $vsize)),
       blocks: [.[1][] | [(.blockVSize | round), .nTx, .totalFees, .medianFee, .feeRange[0]]]}')
# A line a full disk cut short is closed, so this one stands alone.
[ ! -s "$file" ] || [ -z "$(tail -c1 "$file")" ] || echo >>"$file"
printf '%s\n' "$line" >>"$file"
for old in "$dir"/*.jsonl; do
    [ "$old" = "$file" ] || gzip -f "$old"
done
