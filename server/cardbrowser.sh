#!/usr/bin/env bash

set -euo pipefail

# The browser bitviewd makes share cards with (--cardbrowser): the stable
# chrome-headless-shell that Chrome for Testing publishes, a folder a version
# under DIR, `current` linking to the newest (the binary needs the files beside it).
#
#   cardbrowser.sh          install the newest if missing (the network, so ship
#                           fetch runs it, never a start), point current at it,
#                           remove versions no process runs
#   cardbrowser.sh --path   print the binary's path

DIR="$HOME/.local/share/cardbrowser"
PUBLISHED=https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json

case "$#:${1:-}" in
    1:--path) echo "$DIR/current/chrome-headless-shell"; exit ;;
    0:) ;;
    *) echo "Usage: $0 [--path]" >&2; exit 1 ;;
esac

read -r version url <<< "$(curl -fsS "$PUBLISHED" | jq -r '.channels.Stable |
    "\(.version) \(first(.downloads["chrome-headless-shell"][] | select(.platform == "mac-arm64")).url)"')"
[ -n "${url:-}" ] || { echo "$PUBLISHED gave no stable mac-arm64 chrome-headless-shell" >&2; exit 1; }

# Moved in whole, so a folder that exists is complete.
if [ ! -d "$DIR/$version" ]; then
    mkdir -p "$DIR"
    work="$(mktemp -d "$DIR/.install.XXXXXX")"
    trap 'rm -rf "${work:?}"' EXIT
    curl -fsS "$url" -o "$work/zip"
    ditto -x -k "$work/zip" "$work/out"
    mv "$work/out/chrome-headless-shell-mac-arm64" "$DIR/$version"
fi

if [ "$(readlink "$DIR/current" 2>/dev/null)" != "$version" ]; then
    ln -sfh "$version" "$DIR/current.new"
    mv -fh "$DIR/current.new" "$DIR/current"
    echo "chrome-headless-shell $version"
fi

# A version is in use while a process has a file of its folder as its program.
running="$(lsof -d txt -Fn 2>/dev/null || true)"
for old in "$DIR"/[0-9]*/; do
    old="${old%/}"
    [ "$old" != "$DIR/$version" ] || continue
    case "$running" in *"n$old/"*) continue ;; esac
    rm -rf "${old:?}"
done
