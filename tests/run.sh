#!/usr/bin/env bash
# The stand-in tests: each script of tests/ but this one, lib.sh and sim.sh, run on
# this Mac alone, with fakes for whatever it would change or reach, all at once, as
# each has a scratch directory of its own. Exits failing when any check failed.
set -u
cd "$(dirname "$0")" || exit 1
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
for test in *.sh; do
    case "$test" in
        run.sh | lib.sh | sim.sh) continue ;;
    esac
    { bash "$test" > "$out/$test" 2>&1 < /dev/null || touch "$out/failed"; } &
done
wait
for test in "$out"/*.sh; do
    echo "== $(basename "$test" .sh)"
    cat "$test"
done
if [ ! -e "$out/failed" ]; then
    echo "All passed."
else
    echo "Some failed; see above."
    exit 1
fi
