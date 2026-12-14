#!/usr/bin/env bash

set -euo pipefail

# The browser bitviewd makes share cards with (--cardbrowser): Google's
# chrome-headless-shell, one VERSION for the whole fleet, in a folder a version
# under DIR. To bump it, set VERSION to the Stable in Chrome for Testing's
# last-known-good-versions.json and commit: its path is in Bitview's cache key,
# so ship apply restarts each mini onto it in fleet's order.
#
#   cardbrowser.sh          install VERSION if it is not there, after a trial
#                           run (the network, so ship fetch runs it, never a
#                           start); remove versions Bitview no longer names,
#                           or none, saying so, when that can't be known
#   cardbrowser.sh --path   print the binary's path

VERSION=159.0.8154.59
DIR="$HOME/.local/share/cardbrowser"
SERVER_DIR="$(cd "$(dirname "$0")" && pwd)"
URL="https://storage.googleapis.com/chrome-for-testing-public/$VERSION/mac-arm64/chrome-headless-shell-mac-arm64.zip"

case "$#:${1:-}" in
    1:--path) echo "$DIR/$VERSION/chrome-headless-shell"; exit ;;
    0:) ;;
    *) echo "Usage: $0 [--path]" >&2; exit 1 ;;
esac

# Any failure ends in the one line fleet shows beside a mini's "ready" (pc/fleet
# card_note), with its reason: fail's, the failed command's, or the signal's.
reason=''
fail() {
    reason="$*"
    exit 1
}
trap 'reason="line $LINENO: $BASH_COMMAND failed"' ERR
trap 'reason=interrupted; exit 130' INT TERM
finish() {
    local status=$?
    [ -z "${work:-}" ] || rm -rf "${work:?}"
    [ "$status" = 0 ] || echo "Card browser not installed: ${reason:-it stopped at an error above}; Bitview keeps its release cards here."
}
trap finish EXIT

# Fleet waits on a fetch without limit, so every step is bounded: a download
# attempt ends after ATTEMPT s or a minute under 1 kB/s, a transient failure is
# retried once, and the trial gets TRIAL s.
ATTEMPT=300
TRIAL=60

# One run at a time: a second would clear the first's temp folder. The wait
# covers a whole run of the holder.
mkdir -p "$DIR"
exec 9>>"$DIR/.lock"
lock_wait=$((2 * ATTEMPT + TRIAL + 60))
lockf -s -t "$lock_wait" 9 || fail "could not lock $DIR/.lock within $lock_wait s"

# The folder is moved in whole, once it runs, so one that exists is complete.
if [ ! -d "$DIR/$VERSION" ]; then
    rm -rf "${DIR:?}"/.install.*
    work="$(mktemp -d "$DIR/.install.XXXXXX")"
    curl -fsS --connect-timeout 20 --speed-limit 1000 --speed-time 60 --max-time "$ATTEMPT" --retry 1 \
        "$URL" -o "$work/zip" ||
        fail "could not download $URL"
    ditto -x -k "$work/zip" "$work/out" || fail "$URL is not a usable archive"
    folder="$work/out/chrome-headless-shell-mac-arm64"
    trial=0
    # (stderr to a file: a helper the alarm doesn't reach may keep a pipe open.)
    perl -e 'alarm shift; exec @ARGV or exit 127' "$TRIAL" "$folder/chrome-headless-shell" \
        --dump-dom about:blank >/dev/null 2>"$work/trial.err" 9>&- || trial=$?
    [ "$trial" != 142 ] || fail "chrome-headless-shell $VERSION did not finish its trial run in $TRIAL s"
    [ "$trial" = 0 ] ||
        fail "chrome-headless-shell $VERSION does not run on this Mac (status $trial: $(tail -n 1 "$work/trial.err"))"
    mv "$folder" "$DIR/$VERSION"
    echo "chrome-headless-shell $VERSION"
fi

# Kept: VERSION, and the version the running Bitview names, whose browser
# starts from it on demand until ship apply restarts Bitview onto VERSION. When
# that can't be known, nothing is removed: bitview.sh still waiting for Core
# holds a path its command line doesn't show.
keep_all() {
    echo "Kept every card browser in $DIR: can't tell which one the running Bitview uses."
    exit 0
}
found=0
pid="$("$SERVER_DIR/workloads.sh" pid bitviewd 2>/dev/null)" || found=$?
case "$found:$pid" in
    0:?*) running="$(ps -o command= -p "$pid")" || keep_all
          case "$running" in bitviewd\ *|*/bitviewd\ *) ;; *) keep_all ;; esac ;;
    2:) running='' ;;
    *) keep_all ;;
esac
for old in "$DIR"/[0-9]*/; do
    old="${old%/}"
    [ "$old" != "$DIR/$VERSION" ] || continue
    case "$running" in *"$old/"*) continue ;; esac
    rm -rf "${old:?}"
done
