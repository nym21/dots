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
#                           start); remove versions Bitview no longer names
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
# card_note), with fail's reason when it has one.
reason='it stopped at an error above'
fail() {
    reason="$*"
    exit 1
}
finish() {
    local status=$?
    [ -z "${work:-}" ] || rm -rf "${work:?}"
    [ "$status" = 0 ] || echo "Card browser not installed: $reason; Bitview keeps its release cards here."
}
trap finish EXIT

# One run at a time: a second would clear the first's temp folder. A run takes
# at most about 11 minutes (the download's 10 and the trial's 1).
mkdir -p "$DIR"
exec 9>>"$DIR/.lock"
lockf -s -t 720 9 || fail "could not lock $DIR/.lock within twelve minutes"

# The folder is moved in whole, once it runs, so one that exists is complete.
if [ ! -d "$DIR/$VERSION" ]; then
    rm -rf "${DIR:?}"/.install.*
    work="$(mktemp -d "$DIR/.install.XXXXXX")"
    # (Fleet waits on a fetch without limit, so a stall must end as a failed
    # install: under 1 kB/s for a minute, or 10 minutes in all.)
    curl -fsS --connect-timeout 20 --speed-limit 1000 --speed-time 60 --max-time 600 "$URL" -o "$work/zip" ||
        fail "could not download $URL"
    ditto -x -k "$work/zip" "$work/out" || fail "$URL is not a usable archive"
    folder="$work/out/chrome-headless-shell-mac-arm64"
    trial=0
    perl -e 'alarm 60; exec @ARGV or exit 127' "$folder/chrome-headless-shell" --dump-dom about:blank \
        >/dev/null 2>&1 9>&- || trial=$?
    [ "$trial" != 142 ] || fail "chrome-headless-shell $VERSION did not finish its trial run in 60 s"
    [ "$trial" = 0 ] || fail "chrome-headless-shell $VERSION does not run on this Mac"
    mv "$folder" "$DIR/$VERSION"
    echo "chrome-headless-shell $VERSION"
fi

# Kept: VERSION, and the version the running Bitview names, whose browser
# starts from it on demand until ship apply restarts Bitview onto VERSION. When
# that can't be known, nothing is removed: bitview.sh still waiting for Core
# holds a path its command line doesn't show.
found=0
pid="$("$SERVER_DIR/workloads.sh" pid bitviewd 2>/dev/null)" || found=$?
case "$found" in
    0) running="$(ps -o command= -p "$pid")" || exit 0
       case "$running" in bitviewd\ *|*/bitviewd\ *) ;; *) exit 0 ;; esac ;;
    2) running='' ;;
    *) exit 0 ;;
esac
for old in "$DIR"/[0-9]*/; do
    old="${old%/}"
    [ "$old" != "$DIR/$VERSION" ] || continue
    case "$running" in *"$old/"*) continue ;; esac
    rm -rf "${old:?}"
done
