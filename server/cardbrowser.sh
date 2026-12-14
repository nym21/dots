#!/usr/bin/env bash

set -euo pipefail

# The browser bitviewd makes its share cards with (--cardbrowser): Google's
# chrome-headless-shell, the newest stable, which bunx installs, one directory a
# version, under one fixed place. `current` there is a link to the newest's
# folder, whose binary is the only path anything names, bitview.sh's launch
# included: a link to the binary alone would not find the files beside it.
#
#   cardbrowser.sh          install the newest stable if it is not there (the
#                           network, so ship fetch runs it, never a start) and
#                           point current at it
#   cardbrowser.sh --path   print that path
#
# An update never touches a version a running browser started from: the link
# is swapped in one rename, the browser restarts onto the new version the next
# time it exits, and an older version is removed only once no process runs it.

DIR="$HOME/.local/share/cardbrowser"
CURRENT="$DIR/current"
BINARY=chrome-headless-shell

case "$#:${1:-}" in
    1:--path)
        echo "$CURRENT/$BINARY"
        exit
        ;;
    0:) ;;
    *) echo "Usage: $0 [--path]" >&2; exit 1 ;;
esac

# Its last line names the version and the binary, a download made only when that version is not in --path yet.
installed="$(bunx @puppeteer/browsers install chrome-headless-shell@stable --path "$DIR" | tail -1)"
binary="${installed#* }"
folder="$(dirname "$binary")"
if [ ! -x "$binary" ] || [ "${binary##*/}" != "$BINARY" ]; then
    echo "bunx @puppeteer/browsers did not install a chrome-headless-shell binary (it said: $installed)" >&2
    exit 1
fi

if [ "$(readlink "$CURRENT" 2>/dev/null)" != "$folder" ]; then
    ln -s "$folder" "$CURRENT.new"
    mv -fh "$CURRENT.new" "$CURRENT"
    echo "chrome-headless-shell: $installed"
fi

# A version's folder, once nothing runs from it and it isn't current's.
for version in "$DIR"/chrome-headless-shell/*/; do
    version="${version%/}"
    case "$folder" in "$version"/*) continue ;; esac
    pgrep -qf -- "$version/" || rm -rf "${version:?}"
done
