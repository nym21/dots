#!/usr/bin/env bash
# A mini's side of the audit copy: server/audits.sh follow writes
# ~/.config/dots/audit-from (the recorder's URL, or empty: never removed), and
# server/bitview.sh hands bitviewd that file as --auditfrom when the installed
# build has the flag. Run as copies beside a stand-in external.sh, with fake
# bitviewd, bitcoin-cli and curl, and HOME in the scratch directory.
source "$(dirname "$0")/lib.sh"

mkdir -p "$TMP/server" "$TMP/shared" "$TMP/home/.cargo/bin" "$TMP/ext"
cp "$REPO/server/audits.sh" "$REPO/server/bitview.sh" "$TMP/server/"
cp "$REPO/shared/path-guard.sh" "$TMP/shared/"
echo "EXTERNAL_VOLUME='$TMP/ext'" > "$TMP/server/external.sh"
bin="$TMP/home/.cargo/bin"
printf '#!/bin/bash\n[ "$1" != --help ] || { cat "%s/help"; exit; }\nprintf "%%s\\n" "$@" > "%s/args"\n' "$TMP" "$TMP" > "$bin/bitviewd"
printf '#!/bin/bash\necho 100\n' > "$bin/bitcoin-cli"
printf '#!/bin/bash\necho 900\n' > "$bin/curl"
chmod +x "$bin"/*
export HOME="$TMP/home" PATH="$bin:$PATH"
# shellcheck disable=SC2034 # read in the checks' eval strings
from="$HOME/.config/dots/audit-from"

check "follow, no URL: audit-from there and empty, the tip noted" eval \
    'bash "$TMP/server/audits.sh" follow && [ -e "$from" ] && [ ! -s "$from" ] && [ "$(cat "$HOME/.config/dots/audit-own")" = 900 ]'
check "follow URL: audit-from holds the recorder's base URL" eval \
    'bash "$TMP/server/audits.sh" follow http://m4-1:3110 && [ "$(cat "$from")" = http://m4-1:3110 ]'
check "follow again, no URL (named recorder): emptied, never removed" eval \
    'bash "$TMP/server/audits.sh" follow && [ -e "$from" ] && [ ! -s "$from" ]'

echo '  --siteurl <URL>  --auditfrom <PATH>' > "$TMP/help"
check "a bitviewd with --auditfrom is given the file" eval \
    'bash "$TMP/server/bitview.sh" && grep -qx -- --auditfrom "$TMP/args" && grep -qxF -- "$from" "$TMP/args"'
echo '  --siteurl <URL>' > "$TMP/help"
check "one without it (an older keep) is not, and starts" eval \
    'bash "$TMP/server/bitview.sh" && grep -qx -- --siteurl "$TMP/args" && lacks --auditfrom "$TMP/args"'

finish
