#!/usr/bin/env bash
set -euo pipefail

# macOS installs nothing and restarts nothing on a server by itself: Apple's
# updates come only through ship update and fleet update, at a time fleet
# chooses, as a restart or a background install mid-benchmark would spoil it.
# Each key is set off, never left unset, as an unset key reads as on (macOS
# 15.4 turned automatic installs on where it was unset). SplatEnabled is the
# Background Security Improvements' "Automatically Install" (Apple's name for
# them was splat), each of which restarts the Mac. Off too: macOS's own
# downloads and XProtect's background data, as they run during benchmarks.
#
#   updates-off.sh            set them, as root: lent the password, or asking
#   updates-off.sh --stdinpass   the same, the password on standard input
#   updates-off.sh --check    status 0 when they are all off, 1 when not
#
# Server setup runs it, and fleet update after a server's update, lent the
# password when a key is not off, as a macOS update can turn them back on.

# shellcheck source=shared/lent.sh
source "$(dirname "$(readlink -f "$0")")/../shared/lent.sh" "$@"

KEYS=(
    "/Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates"
    "/Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload"
    "/Library/Preferences/com.apple.SoftwareUpdate CriticalUpdateInstall"
    "/Library/Preferences/com.apple.SoftwareUpdate ConfigDataInstall"
    "/Library/Preferences/com.apple.SoftwareUpdate SplatEnabled"
    "/Library/Preferences/com.apple.commerce AutoUpdate"
)

# The keys not off, one a line.
not_off() {
    local entry
    for entry in "${KEYS[@]}"; do
        # shellcheck disable=SC2086
        [ "$(defaults read $entry 2>/dev/null)" = 0 ] || echo "$entry"
    done
}

case "$#:${1:-}" in
    0: | 1:--stdinpass) ;;
    1:--check) [ -z "$(not_off)" ]; exit ;;
    *)
        echo "Usage: $0 [--check]" >&2
        exit 1
        ;;
esac

on="$(not_off)"
[ -n "$on" ] || exit 0
echo "Turning off macOS's automatic updates: $(awk '{ print $2 }' <<< "$on" | xargs)"
while read -r domain key; do
    as_root defaults write "$domain" "$key" -bool false
done <<< "$on"
on="$(not_off)"
[ -z "$on" ] || { echo "Still not off after writing them: $(awk '{ print $2 }' <<< "$on" | xargs)" >&2; exit 1; }
