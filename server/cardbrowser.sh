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
#                           start); remove versions nothing uses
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

# One run at a time: a second would clear the first's temp folder.
mkdir -p "$DIR"
exec 9>>"$DIR/.lock"
lockf -s -t 600 9 || { echo "Another cardbrowser.sh has run for ten minutes." >&2; exit 1; }

# The folder is moved in whole, once it runs, so one that exists is complete.
if [ ! -d "$DIR/$VERSION" ]; then
    rm -rf "${DIR:?}"/.install.*
    work="$(mktemp -d "$DIR/.install.XXXXXX")"
    trap 'rm -rf "${work:?}"' EXIT
    curl -fsS "$URL" -o "$work/zip" || { echo "Could not download $URL" >&2; exit 1; }
    ditto -x -k "$work/zip" "$work/out" || { echo "$URL is not a usable archive" >&2; exit 1; }
    folder="$work/out/chrome-headless-shell-mac-arm64"
    "$folder/chrome-headless-shell" --headless --dump-dom about:blank >/dev/null 2>&1 ||
        { echo "chrome-headless-shell $VERSION does not run on this Mac" >&2; exit 1; }
    mv "$folder" "$DIR/$VERSION"
    echo "chrome-headless-shell $VERSION"
fi

# A version is in use while a process runs a file of it, or Bitview's arguments
# name it, as the browser starts on demand. Without a process list, keep all.
running="$(lsof -d txt -Fn 2>/dev/null || true)"
[ -n "$running" ] || exit 0
pid="$("$SERVER_DIR/workloads.sh" pid bitviewd 2>/dev/null || true)"
[ -z "$pid" ] || running="$running$(ps -o command= -p "$pid" || true)"
for old in "$DIR"/[0-9]*/; do
    old="${old%/}"
    [ "$old" != "$DIR/$VERSION" ] || continue
    case "$running" in *"$old/"*) continue ;; esac
    rm -rf "${old:?}"
done
