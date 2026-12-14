#!/usr/bin/env bash

set -euo pipefail

# Run the installed bitviewd, as the bitviewd block of workloads.sh does.
# ship install chooses the version.

case "$#:${1:-}" in
    0: | 1:--cache-key) action="${1:-}" ;;
    *) echo "Usage: $0 [--cache-key] (ship install chooses the version)" >&2; exit 1 ;;
esac

# A bitviewd from before a flag refuses it and does not start, and dots reaches
# a mini before its new build does (a fetch fails, the mini boots in between),
# as a release's keep, swapped back, is older. So each flag goes only to a build
# whose --help has it, and not in ~/.bitview/config.toml, which such a build
# refuses whole.
# TEMPORARY: delete this once every build a mini may run, a crates.io release
# included, has --siteurl (the MCP server, 2026-11) and --cardbrowser (share
# cards made on demand, 2026-12).
help="$(bitviewd --help)"

# Record the arguments that change what the edge can hold, so changing them
# restarts Bitview even when the installed build is unchanged. The card browser
# is one only while installed, so it restarts Bitview when it arrives.
set -- --cdn true
card_browser="$("$(dirname "$0")/cardbrowser.sh" --path)"
case "$help" in *--cardbrowser*)
    if [ -x "$card_browser" ]; then
        set -- "$@" --cardbrowser "$card_browser"
    elif [ -z "$action" ]; then
        echo "Card browser missing at $card_browser; ship fetch installs it. Pages keep their release cards." >&2
    fi ;;
esac
if [ "$action" = --cache-key ]; then
    printf '%s\0' "$@" | shasum | cut -d ' ' -f 1
    exit
fi

source "$(dirname "$0")/external.sh"

mkdir -p "$EXTERNAL_VOLUME/bitview"

# Bitview needs Bitcoin Core's RPC, which answers once its index is loaded. It
# waits here, in its block, so workloads.sh start never does, and starts
# whenever Core does.
if ! bitcoin-cli -datadir="$EXTERNAL_VOLUME/bitcoin" getblockcount >/dev/null 2>&1; then
    echo "Waiting for Bitcoin Core's RPC..."
    until bitcoin-cli -datadir="$EXTERNAL_VOLUME/bitcoin" getblockcount >/dev/null 2>&1; do
        sleep 2
    done
fi

# This mini's own address, SERVER.bitview.space, which fleet update writes.
public_url="$(cat ~/.config/dots/public-url 2>/dev/null || true)"

# The site's public origin, which the MCP server at /mcp names itself by, the
# same on every mini whatever its mode.
site_url=https://bitview.space
case "$help" in *--siteurl*) ;; *) site_url='' ;; esac

RUST_BACKTRACE=1 LOG=debug exec bitviewd \
    --bitcoindir "$EXTERNAL_VOLUME/bitcoin" \
    --bitviewdir "$EXTERNAL_VOLUME/bitview" \
    "$@" \
    ${public_url:+--publicurl "$public_url"} \
    ${site_url:+--siteurl "$site_url"}
