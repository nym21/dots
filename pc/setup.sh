#!/usr/bin/env bash
set -e

if [ "$#" -ne 0 ]; then
    echo "Usage: $0" >&2
    exit 1
fi

# shellcheck disable=SC2034 # read by shared/setup.sh
ROLE=pc
source "$(dirname "$0")/../shared/setup.sh"

shared_setup

update_cargo_hawk
install_fleet_health

# --- Agents ---
echo "Merging Claude Code settings..."
merge_claude_settings

# A second Claude account, in its own config dir: only its login and session
# state are its own, and the rest is linked to the first account's, so both
# share rules, settings, skills, plugins, memory and transcripts. Claude Code
# writes settings through the link, keeping it, but a new file moved over the
# link replaces it, so edits go to account 1's file, and brain sync reports a
# copy. Account 1 keeps the default dir: CLAUDE_CONFIG_DIR set, even to
# ~/.claude, names another keychain item.
mkdir -p ~/.claude-2
for name in CLAUDE.md settings.json skills agents plugins projects; do
    link ~/.claude/"$name" ~/.claude-2/"$name"
done
# T3 runs it as its own provider instance, "Claude 2"; T3 reloads the file
# when it changes, so it is written only when the instance differs.
t3_settings=~/.t3/userdata/settings.json
if [ -d ~/.t3/userdata ]; then
    [ -s "$t3_settings" ] || echo '{}' > "$t3_settings"
    tmp="$(mktemp)"
    jq --arg dir ~/.claude-2 '.providerInstances.claudeAgent_account2 += {
        driver: "claudeAgent", displayName: "Claude 2", enabled: true,
        environment: [{name: "CLAUDE_CONFIG_DIR", value: $dir, sensitive: false}]
    }' "$t3_settings" > "$tmp"
    if [ "$(jq -S . "$tmp")" != "$(jq -S . "$t3_settings")" ]; then
        echo "Adding Claude 2 to T3..."
        mv "$tmp" "$t3_settings"
    else
        rm "$tmp"
    fi
fi

# This Mac never sleeps, on battery or with its lid closed too, so T3 and its
# agents, fleet health, the node and the tunnels keep running; no deep sleep or
# Power Nap wakes either. Its display stays on with no screen saver, so the
# screen never locks, which iPhone Mirroring's automatic sign-in needs: with
# the lid closed, an attached display (an HDMI dummy) keeps it on.
sudo pmset -a sleep 0 displaysleep 0 disablesleep 1 standby 0 powernap 0
defaults -currentHost write com.apple.screensaver idleTime -int 0

# --- Mullvad, for Transmission alone ---
# The rest of this Mac goes direct. The Mullvad app tunnelled all of it, and
# under build load its userspace split-tunnel path stalled until the Mac had
# no internet (2026-11-17), so no Mullvad app: a WireGuard tunnel of this
# Mac's own carries only Transmission's address (pc/transmission-vpn says how).
# A LaunchDaemon brings it up at boot and keeps it alive; its device is
# registered by hand, once, as it takes the account number.
# Its second LaunchDaemon restarts the Mac when its login session is gone
# (pc/session-guard says why).
sudo mkdir -p /usr/local/sbin
for daemon in transmission-vpn:transmission-vpn-tunnel session-guard:session-guard; do
    echo "Installing ${daemon%%:*}..."
    label="com.local.${daemon#*:}"
    sudo install -o root -g wheel -m 755 "$ROLE_DIR/${daemon%%:*}" "/usr/local/sbin/${daemon%%:*}"
    sudo install -o root -g wheel -m 644 "$ROLE_DIR/$label.plist" /Library/LaunchDaemons/
    sudo launchctl bootstrap system "/Library/LaunchDaemons/$label.plist" 2>/dev/null ||
        sudo launchctl kickstart "system/$label"
done

# This Mac's own node, which its Bitview reads.
"$ROLE_DIR/bitcoin.sh"

# The home video server, a private repo: Transmission through its tunnel, files
# made ready for the phone, and a web app on port 8080.
[ -d ~/Developer/stream ] || git clone git@github.com:nym21/stream.git ~/Developer/stream
~/Developer/stream/install.sh

# This Mac's Bitview, a debug build of ~/Developer/mono's next (bitview-dev)
# listening on port 3110, served to the tailnet alone, at port 4110 of this
# Mac's name.
tailscale serve --bg --https=4110 http://127.0.0.1:3110

mkdir -p ~/.local/bin
link "$ROLE_DIR/trex" ~/.local/bin/trex
link "$ROLE_DIR/rex" ~/.local/bin/rex
link "$ROLE_DIR/cf" ~/.local/bin/cf
# Ahead of rustup's proxy in every PATH (brew shellenv puts it first).
link "$ROLE_DIR/cargo" /opt/homebrew/bin/cargo
agent_domain="gui/$(id -u)"
agent_dir="$HOME/Library/LaunchAgents"
mkdir -p "$agent_dir" "$HOME/Library/Logs"
link "$ROLE_DIR/bitview-dev" "$HOME/.local/bin/bitview-dev"
link "$ROLE_DIR/t3-alive" "$HOME/.local/bin/t3-alive"
# bitview-dev builds what bitviewd runs, and restarts it onto each build.
# session-alarm's token is its tunnel's, "mac", from Cloudflare (cf tunnels
# token get), kept by hand in ~/.config/session-alarm/token.
# t3-alive's thread, the one told of a second hang in a day, by hand too, in
# ~/.config/t3-alive/thread.
for job in bitviewd bitview-dev session-alarm t3-alive; do
    label=com.local.$job
    plist="$agent_dir/$label.plist"
    if ! cmp -s "$ROLE_DIR/$label.plist" "$plist" ||
        ! launchctl print "$agent_domain/$label" >/dev/null 2>&1; then
        launchctl bootout "$agent_domain/$label" 2>/dev/null || true
        # bootout can return while the job still stops (a Bitview stop waits for
        # its writes), and a bootstrap then fails.
        while launchctl print "$agent_domain/$label" >/dev/null 2>&1; do sleep 1; done
        install -m 644 "$ROLE_DIR/$label.plist" "$plist"
        launchctl bootstrap "$agent_domain" "$plist"
    fi
done
echo "Installing Cloudflare's cf..."
install_cf
# Cloned over HTTPS, as by bootstrap, dots pushes over SSH: the workstation
# makes every Git write.
if [ "$(git -C "$ROLE_DIR/.." remote get-url origin)" = https://github.com/nym21/dots.git ]; then
    git -C "$ROLE_DIR/.." remote set-url --push origin git@github.com:nym21/dots.git
fi

missing="$(missing_steps)"
echo
echo "PC setup complete."
if [ -n "$missing" ]; then
    echo "Remaining:"
    sed 's/^/  - /' <<< "$missing"
fi
