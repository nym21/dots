#!/usr/bin/env bash

set -euo pipefail

SERVER_DIR="$(dirname "$0")"

if [ "$#" -gt 2 ]; then
    echo "Usage: $0 [prod | next | BRANCH | local] [COMMIT]" >&2
    exit 1
fi
if [ "${1:-}" = release ]; then
    echo "bitviewd_bench isn't published on crates.io any more: $0 prod COMMIT benches a release's commit" >&2
    exit 1
fi

source "$SERVER_DIR/crate.sh"

rustup update

# (Pinned to a commit, to bench one build on several minis.)
install_crate bitviewd_bench "${1:-prod}" "${2:-}"

source "$SERVER_DIR/external.sh"
mkdir -p "$EXTERNAL_VOLUME/bitview"

exec bitviewd_bench \
    --bitcoindir "$EXTERNAL_VOLUME/bitcoin" \
    --bitviewdir "$EXTERNAL_VOLUME/bitview"
