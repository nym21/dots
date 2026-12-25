#!/usr/bin/env bash

set -euo pipefail

source "$(dirname "$0")/external.sh"

DATA_DIR="$EXTERNAL_VOLUME/bitcoin"

mkdir -p "$DATA_DIR"

# Core 32 lets 16 callers in at once and makes the next one wait, up to 30 s, without a word in its log.
exec bitcoind -datadir="$DATA_DIR" -rpcmaxconnections=64 "$@"
