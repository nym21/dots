#!/usr/bin/env bash
# pc/cargo's --one-cargo-hold: a hold returns its command's exit code. From 30426fd to fe488fb every hold
# exited 0, failed builds included (12-21). A private lock line and a scratch HOME, so the hold's trim
# finds no real target.
source "$(dirname "$0")/lib.sh"
mkdir -p "$TMP/home/Developer/brain/bin" "$TMP/lock"
ln -s "$HOME/Developer/brain/bin/lock" "$TMP/home/Developer/brain/bin/lock"
# (FIRST: without it a hold asked by an agent, or away from a terminal, is refused on this Mac.)
hold=(env HOME="$TMP/home" LOCK_DIR="$TMP/lock" ONE_CARGO_FIRST=1 "$REPO/pc/cargo" --one-cargo-hold)

check "a hold returns its command's failure" status_is 3 "${hold[@]}" sh -c 'exit 3'
check "a hold returns its command's success" status_is 0 "${hold[@]}" true
finish
