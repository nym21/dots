# Headless Mac mini setup

Commands below run from the repository root unless stated otherwise.

Setup requires Full Disk Access on the mini. If the startup access check fails:

- **Over SSH:** System Settings > General > Sharing > Remote Login > Info >
  Allow full disk access for remote users, then reconnect over SSH.
- **In a local terminal:** System Settings > Privacy & Security > Full Disk
  Access > enable the terminal app, then quit and reopen it.

As the server's user, without `sudo`, run `bootstrap` with `server`, as the
[main README](../README.md#setup) shows, or `./server/setup.sh` from a clone.
The script uses `sudo` where needed; it does not grant macOS Full Disk Access.
Before making setup changes, it authenticates with `sudo` and checks read access
to a protected system file. If access cannot be verified, it stops with the
instructions above. This is a read-only probe, not a macOS permission-query API.
Connect and verify Ethernet before setup disables Wi-Fi and Bluetooth.

For initial Tailscale setup, run `./shared/tailscale.sh` separately and authenticate.
It installs the system daemon so remote access does not require a desktop login,
running as root from a copy of Homebrew's `tailscaled` that only root can change,
which `fleet update` and `ship update` keep on Homebrew's newest (see the
README's Passwords).
Keep the server at the login screen; the workloads run in the Rex server, which
starts at boot (see [Workloads](#workloads)). Do not enable automatic desktop
login.

From your other Mac, which runs the same daemon, use `ssh mini@tailscale-host`.

Server setup keeps SSH enabled; Screen Sharing is turned on once in System
Settings (below). File transfers use `rsync` over SSH. It disables File Sharing
(SMB), Spotlight indexing on mounted volumes, Content Caching, printer sharing,
and remote Apple Events. It also prevents idle sleep and enables restart after
power loss. Setup also installs the login-aware `audiomxd` suspension
workaround below. Fish becomes the login shell for later terminal and SSH
sessions; `exec fish -l` switches the terminal that ran setup.

## Finish once in System Settings

For a new Mac, use its desktop. Skip items already completed; setup lists the
ones it can detect as remaining.

In **General > Sharing**, turn on **Screen Sharing** and check that the server's
user is allowed. Only this switch gives Screen Sharing permission to capture the
screen. Enabled from the command line, as earlier versions of setup did, it
accepts connections but fails them with "Screen Sharing is not permitted"; turn
it off and on again here to fix that.

In **General > Device Management**, install **Headless Mac mini server** from
[profile.mobileconfig](profile.mobileconfig). Local setup opens the file if
the profile is missing. After SSH setup, open the file on the mini itself.

Then log out of the desktop. Fish applies automatically to new terminal/SSH
sessions. Recheck these settings after a major macOS upgrade.

The profile configures Handoff, AirDrop, AirPlay Receiver, diagnostic submission,
Siri, external AI integrations, and supported Apple Intelligence features off.
It also forces settings that have no restriction off: "Hey Siri", the Siri menu
bar icon, automatic summaries in Mail, Messages, and notifications, inline text
predictions, and Spatial Photos. It adds no background service.
When changing `server/profile.mobileconfig`, replace its top-level `PayloadUUID`
with a new `uuidgen` value. Setup compares it with the installed profile and
asks for a reinstall when they differ. Remove the profile from Device
Management to release its restrictions.

macOS requires approval in System Settings to install local configuration
profiles. The profile does not modify Full Disk Access; the initial setup check
covers the process running setup.
No TCC database edits are used. The forced settings and model download block use
undocumented preference keys, mapped by
[RemoveMacAI](https://github.com/omlahore/RemoveMacAI) and
[pared](https://github.com/4evy/pared); recheck them after a macOS upgrade.
Turning a feature off does not guarantee its process disappears.

Apple references: [profile installation](https://support.apple.com/guide/mac-help/mh35561/mac),
[profile restrictions](https://developer.apple.com/documentation/devicemanagement/restrictions),
[managed privacy permissions](https://developer.apple.com/documentation/devicemanagement/privacypreferencespolicycontrol).

### Apple Intelligence models

The profile stops macOS downloading the Apple Intelligence models again, but it
does not delete models already on disk. To delete them once, on the mini's
desktop or through Screen Sharing:

```sh
brew install omlahore/tap/removemacai
removemacai off
```

RemoveMacAI installs its own profile before deleting the models. Check the
result with `removemacai status`, then remove the **RemoveMacAI** profile in
**General > Device Management** and run `brew uninstall removemacai`. The server
profile keeps the downloads blocked. macOS deletes the model files on its own
schedule, so Storage settings can count them for a while.

## Optional cleanup

These settings are not applied by the profile. On a fresh headless Mac, review
them only if enabled during setup:

- **General > Sharing:** turn off Media Sharing and Bluetooth Sharing.
- **Privacy & Security > Analytics & Improvements:** turn off other optional
  contributions. The profile blocks automatic diagnostic submission only.

## audiomxd workaround

macOS's `audiomxd` loops on the CPU while no one is logged in. Server setup
installs `com.local.suspend-audiomxd` under `/Library/LaunchDaemons`, a small
guard that replaces earlier versions of this workaround. Every two seconds it
checks who owns the console:

- At the login screen, it suspends `audiomxd` with `SIGSTOP`, including a
  daemon that restarted since the last check.
- Once a user logs in, locally or through Screen Sharing, it resumes the
  daemon with `SIGCONT`.

macOS does not restart a suspended daemon, so every app that touches audio
waits on it indefinitely. Suspending it during a desktop session makes apps,
Safari, and the menu bar hang, which is why the guard applies only at the
login screen. Audio may take up to two seconds to resume after logging in.

While it is suspended no program has sound: a browser's `AudioContext` stays
`suspended` for ever, or its clock stands still. Whatever needs sound touches
`/var/tmp/com.local.audiomxd-hold` at least once a minute, as
`server/locate.sh` does; any user may, and the daemon runs again within two
seconds. The guard ignores a hold older than one minute, so an interrupted
script cannot leave the workaround off for long.
This is a workaround for the macOS bug and does not change SIP.

At the login screen, verify that the daemon's state contains `T` and check
whether `configd` CPU falls; in a desktop session the state should not
contain `T`:

```sh
ps -axo pid,state,pcpu,comm | rg 'PID|audiomxd|configd'
sudo launchctl print system/com.local.suspend-audiomxd
```

The guard should be listed as running. If a desktop session is frozen by an
earlier version of the workaround, run `sudo killall -CONT audiomxd`, then
rerun server setup.

To remove the workaround and resume audio, run in this order:

```sh
sudo launchctl bootout system/com.local.suspend-audiomxd
sudo rm /Library/LaunchDaemons/com.local.suspend-audiomxd.plist
sudo killall -CONT audiomxd
```

Running server setup again reinstalls the workaround.

## Workloads

The workstation decides what each mini runs: `pc/fleet.conf` gives each its
tunnels, a release installs the Bitview it built for the mini's CPU, and
`fleet update` runs `ship fetch` and `ship apply` there for the rest (see the
[main README](../README.md#servers)). A mini keeps what it was given, so it
boots and serves without the workstation.

Every mini runs the same setup, and the mode is the only difference: Bitview
comes from crates.io (**release**), from a branch of the official
`bitvieworg/bitview` repository (**prod**, **next**, or any other branch), or from
the workstation's `~/Developer/mono`, which `fleet` copies to the mini
(**local**).

`ship install` installs Bitview in the mini's mode, restarts a workload
that runs another build than the one installed, and starts whatever is not
running, so a run with nothing new leaves a running mini alone. Each start of
Bitview records the mode and build it runs in
`~/.config/dots/running`; its mode, version and commit decide a restart, so a rebuild of the same one needs
none, and cargo builds a version only once, the crate's own binary alone, as
one behind a feature, such as bitviewd 0.12.2's `bitview-bindgen`, would have
it build the package again on every install. It is run by hand, as for a new
mini, taking the newest crates.io release in release and a branch's newest
commit, or the version given; given a mode, as in `ship install next`, it
switches the mini to it. Nothing builds Bitview on a mini that serves prod,
as a build beside a serving Bitview stalls it: a release takes the mini out
of prod, then builds and installs it there with `ship install --build REV
PROFILE TOOLCHAIN`, or, on a mini identical to one that built it, installs
that binary with `ship install --binary FILE REV`: in place of cargo's, the
records naming its commit and version. When the new build changes Bitview's
stored data, which the old one then can't read, the release has the old build
and its data kept first, as a clone in
`/Volumes/External/scratch/bitview-COMMIT`: an install of that commit puts both
back, in place of reading the chain again. `ship
update` and `ship fetch` leave Bitview as it is installed; `ship apply`
restarts what runs another build than the one installed.
The first run asks for `sudo` to install `com.local.workloads`, which starts the
workloads at boot.

The workloads run in the Rex session `server`, one block each, under the Rex
server, which reaches the external volume through its Full Disk Access (see
[Rex](#rex)):

```sh
ship start                    # start what is not running, in order
ship stop                     # stop all cleanly, tunnels first
ship stop tunnels bitviewd    # stop some; start brings them back
```

| Block | Runs |
| --- | --- |
| `bitcoind` | `server/bitcoin.sh` |
| `bitviewd` | `server/bitview.sh` |
| `tunnels` | `server/tunnels.sh` |

`start` starts Bitcoin Core, Bitview and the tunnels and returns: Bitview
waits in its block for Core's RPC, and the tunnels in theirs until Bitview
reaches the tip. It leaves a workload that already runs alone, and replaces the
block a stopped one left with its last output. `stop` sends each workload TERM
and waits until it has shut down, which can take Bitcoin Core minutes; after 30
it fails and leaves the mini as it is, to be looked at: the workload ends when
it ends, and nothing starts it again but `ship start`, an update or a reboot.
A workload is the child of its loop, `workloads.sh supervise NAME`, which holds
a lock on `~/.config/dots/running/NAME.loop` while it lives and records there
its pid and the child's; `workloads.sh pid NAME` is the one answer to whether
it runs, for status, the tunnels and install alike, so a process of the same
name started otherwise (a seat's own `bitviewd`) counts for nothing.

A workload that fails is not restarted, since a crash is to be looked at: its
exit is logged in `~/Library/Logs/dots/crashes.log`, with the end of its output
beside it for a week, and `ship status` shows the last week's. Bitcoin Core or
Bitview then stays down, and with it this mini's tunnels, until `ship start`, a
reboot, or an update starts it. Only the tunnels start again, 10 seconds later,
as `cloudflared` gives up during a long network outage.

Attach to the session from the Rex app to watch them, or run `ship status` for
one line:

```text
release v0.12.2, workloads 3/3, tunnels prod m4-1 2/2 ready, 0 behind, 730Gi free, macOS 27.0.1, Rex 0.0.1792607779-g171246, dots 3b1a84f
```

They come back on their own after a reboot and after a Rex update restarts the
Rex server, through `ship boot`: it waits for the Rex server and the
external volume, then runs `start` in the block `start`, which keeps its output.
It runs `start` there because reaching Bitcoin Core needs the Rex server's access
to the volume.

The workloads only run the installed binaries, so a restart keeps the version
installed last, and `~/.config/dots/mode` names its mode and version, written
once built. Each start of Bitview records that mode
and its build in `~/.config/dots/running`; `ship apply` restarts one whose
record differs. `cargo install --list` shows each installed version, with the
branch and commit or the checkout's path. Builds use the native-CPU settings in
`shared/home/.cargo/config.toml`, linked during setup. A local build uses its own
target directory in `~/Library/Caches/dots`, outside the copy of
`~/Developer/mono` that `fleet` keeps in sync with the workstation's.

Bitview passes `--bitcoindir /Volumes/External/bitcoin`,
`--bitviewdir /Volumes/External/bitview`, and `--cdn true` directly, so those
settings do not require a config file. An existing config file still supplies
other settings. It passes `--siteurl https://bitview.space`, the site's public
origin, which the MCP server at `/mcp` names itself by, on every mini, whatever
its mode. It also passes `--publicurl` with the mini's own address,
`https://SERVER.bitview.space`, which `fleet update` writes to
`~/.config/dots/public-url` when the mini has its own tunnel. Clients then
stay on the server that answered, even when they reach it through a shared
hostname. `--siteurl` and `--cardbrowser` go only to a build whose `--help` has
them, so an older one (a release's keep, swapped back) still starts; for that
reason they do not belong in the config file, which such a build refuses whole.

`--cardbrowser` names the browser that makes each page's share card on demand:
the binary `server/cardbrowser.sh --path` prints, a Chrome for Testing
chrome-headless-shell at the `VERSION` that script holds. `ship install`, `ship
fetch` and `ship update` install it, after a trial run, and remove the versions
other than it and the one the running Bitview names (all are kept, saying so,
when that can't be known). A bump of `VERSION` is a
dots commit, and the path is in Bitview's cache key, so `ship apply` restarts
each mini onto it in fleet's order.
Bitview gets the flag only once the binary is there; until then, and on a build
without the flag, pages keep their release cards. A failed install does not stop
the rest, and fleet's "ready" line for that mini says so.

Bitcoin Core keeps its data in `/Volumes/External/bitcoin`. Its launcher passes
no arguments, so put lasting options in `/Volumes/External/bitcoin/bitcoin.conf`,
for example `dbcache=8192` for the initial sync, then restart it with
`ship stop bitcoind` and `ship start`.

### Benchmark

`server/bench.sh` runs in the foreground, like a terminal command, in a Rex pane
or over SSH, which reach the external volume. It installs `bitviewd_bench` in
the mode given, prod when none, pinned to a commit if one follows,
to bench one build on several minis:

```sh
ship bench                     # the official repository's prod branch
ship bench next                # the official repository's next branch
ship bench next 4a0464f5a      # that commit of it
ship bench local               # ~/Developer/mono
```

Reboot the mini first, `fleet reboot SERVER` from the workstation, so runs
start from a fresh boot and compare. It reuses and writes Bitview's data in `/Volumes/External/bitview`, so stop
Bitview first with `ship stop tunnels bitviewd`; the script
exits while `bitviewd` runs. Change the script's `--bitviewdir` to an empty
directory for a full rebuild. Bitcoin Core must be running and synced. The
benchmark exits after bootstrap without starting the HTTP server. Results are
stored under `/Volumes/External/bitview/benches/MACHINE/COMMIT/TIMESTAMP/`
(`apple-m4-16gb-external-tb/4a0464f5a/20261030T170751Z/`), following
`--bitviewdir`. It prints that path before bootstrap starts and after
completion. Run `ship start` afterwards to start Bitview again.

## Cloudflare tunnels

Cloudflare holds the tunnel tokens, and the workstation keeps them at hand in
the Git-ignored `pc/.tunnels`. `fleet` gives each mini only the tunnels that are
its own, with `server/tunnels.sh set NAME...`, their tokens on its input: it
writes the Git-ignored `server/.tokens` whole and returns once the running
tunnels have taken it, as their state shows: those named alone listed, even
draining, the dropped ones having ended after their last requests, and each
connected, or, while the mini waits for its servers, listed. A connection lost
while the tokens come in leaves one missing, and nothing is written. The
running `tunnels.sh`, woken by `set`, takes the token file at once, starting
the tunnels it gained and stopping those it dropped, the others staying
connected, so the file is never a change waiting to happen. `tunnels.sh
state`, which `fleet` and `ship status` read, says what
the file names and each tunnel's state, as the running `tunnels.sh` records it
in `~/.config/dots/running/tunnels` when asked (each second while something
changes, each minute once steady): ready (connected, Bitview answering),
lost, or draining.

`tunnels.sh` starts this mini's tunnels, one `cloudflared` each, once Bitcoin
Core and Bitview run, Bitview answers, and it has
reached Bitcoin Core's tip (`blocks_behind` in `/api/server/sync`; a version
without it counts as at the tip), so a restarting node gets no public traffic.
A tunnel is never connected in front of a Bitview that does not answer.
`ship stop` and `ship install` take the tunnels down before they stop Bitcoin
Core or Bitview (`tunnels.sh down PID`), the tunnels' last requests done (a
stop that ends before it stops the server gives them back), and a
server's supervisor tells them the moment it ends, as in a crash or `kill -9`.
Each second while serving, whatever else it waits for, `tunnels.sh` also
checks, starting no process, that `bitcoind` and `bitviewd` are the processes
the tunnels started with and that Bitview answers `/health` within a second,
so a hung one takes them down within about two seconds. Each way, every tunnel
goes down at once, and they come back only once the node serves again, as
above. A stop takes along a tunnels workload running an older `tunnels.sh`,
which may not take `down`. A `cloudflared` that exits starts again 10 seconds later, alone,
the other tunnels serving on, and any running when `tunnels.sh` starts, left by
one killed before it could stop them, are stopped first. `ship install` and
`ship apply` restart Bitview when it changes version, the tunnels when they
run an older `cloudflared` than the one installed or `tunnels.sh` as it was
before it changed, and the whole node when
Bitcoin Core runs an older binary than the one Homebrew installed, so its
upgrades take effect in `fleet`'s order, not at the next reboot. `ship apply
--pending` says what it would restart, which `fleet` reads to take the mini's
tunnels off it first.

Every change of a tunnel's state goes to `~/Library/Logs/dots/tunnels.log`,
cut to its last 10,000 lines as `tunnels.sh` starts, a line each, `TIME MINI
TUNNEL connected|lost`, in UTC to the second; `TUNNEL` is `*` when `tunnels.sh` starts, as what the mini held before
is unknown then, dated by the state the last run left, when it ended without
stopping, as in a power loss, so the loss shows when it happened. Beside them
go why the tunnels went down (`tunnels down: WHY`), each stop and start of
Bitcoin Core or Bitview with who asked and why (`bitviewd stop: fleet update;
ship apply`, from `SHIP_WHY`, which `fleet`, a release and a lock's run set,
else `by hand`), and each exit no stop asked for with its status. `fleet log`
merges the minis' logs.

While serving, `tunnels.sh` checks every minute that Bitview is at the tip. One
stuck behind it for 10 minutes would serve on what it has, so the mini's own
tunnel, the one named after it on the tailnet, goes down until it catches up,
and its status in Cloudflare (and `fleet status`) names the mini. The shared tunnels serve on, since the
other servers may be stuck at the same block.

The tunnels use HTTP/2 rather than QUIC, `cloudflared`'s default: Bitview sends
its responses uncompressed for Cloudflare to compress, and large ones reached
the edge about 18% faster over HTTP/2, with small ones no slower.

Each tunnel's routes are set at Cloudflare and reach its `cloudflared` just
after it connects. Until then it serves the `--url` it starts with, Bitview's,
which every tunnel routes to; without one it answers 503.

Each `cloudflared`'s own messages go to
`~/Library/Logs/dots/cloudflared-TUNNEL/cloudflared.log`, JSON, a line each,
which it cuts at 1 MB, keeping 5 older files. At the default level, over
HTTP/2, they hold no visitor's address and no request's URL or headers: keep
both, as the debug level logs headers, and QUIC a failed request's URL.

Cloudflare emails when a tunnel goes down, comes back, or degrades, but only
for the shared `prod` tunnel: its one notification policy lists
their tunnel IDs. Each server's own tunnel, `next` and `local` send no email,
so restarts and test servers stay quiet. A new shared tunnel needs its ID
added to that policy.

## Rex

`server/rex.sh` installs the Rex server from Rex's update feed and runs it at
boot as the `com.local.rex` LaunchDaemon under the server's user, so it works at
the login screen. The Rex app's own updater only runs in a desktop session.

The feed is not public, so its URL lives in the Git-ignored `server/.rex-feed`.
Copy it from the Rex app on your other Mac:

```sh
plutil -extract SUFeedURL raw "/Applications/Rex Beta.app/Contents/Info.plist" |
    ssh mini@tailscale-host 'cat > ~/Developer/dots/server/.rex-feed'
```

Then `ship update` on the mini installs it, and every later run updates it: it
downloads the newest build, checks its Developer ID signature, and installs it
in `~/Applications/Rex Server.app`, linked as `~/.local/bin/rex`, which
`ship fetch` does alone. A new build needs a restart of the server, which
`ship apply` does: it ends its sessions and every program in them, so it stops
the workloads cleanly first and starts them again after, Bitcoin Core
included, which takes minutes. A terminal of the server would end too, so
update servers with `fleet update` from the workstation, which runs it over
SSH; from a Rex terminal of the mini, `ship update` installs the build and
leaves the restart for a run over SSH. The restart needs no password. `server/rex.sh` alone asks before ending
open sessions. The server logs to `~/Library/Logs/rex-server.log`.

Grant the Rex server Full Disk Access once, so the programs it runs, the
workloads among them, can reach the external volume. On the mini's desktop,
through Screen Sharing: **System Settings > Privacy & Security > Full Disk
Access**, **+**, Cmd-Shift-G, `~/Applications/Rex Server.app`. Without it they
fail with "Operation not permitted". macOS ties the grant to Rex's signature, so
updates keep it, and it applies without restarting the server.

## Container images

The M6s build container images too, since 29 December 2026. `touch
~/.config/dots/images` on a mini and its next `ship update` installs
`Brewfile.images`: colima, Docker and its Compose and Buildx. Nothing of it
starts by itself: a job starts the virtual machine, with its disk on the
external drive (`COLIMA_HOME=/Volumes/External/colima`), and stops it when it
ends. Compose is found once `~/.docker/config.json` names Homebrew's plugins:
`{"cliPluginsExtraDirs": ["/opt/homebrew/lib/docker/cli-plugins"]}`.

## Locate a mini

Run `ship locate` on the mini to loop a short sound, or start it remotely:

```sh
ssh -t mini@m6-1 ship locate
```

The script downloads nothing. It unmutes the current output and sets its volume
to 100%. With `SwitchAudioSource`, which server setup installs, it prefers the
built-in speaker; without it, select that in **System Settings > Sound > Output**
if needed.
Ctrl-C stops playback and restores the previous output, volume, and mute state.
At the login screen, the script holds `audiomxd` running before
touching audio settings and releases the hold after restoring them; the guard
then suspends it again within two seconds. It also cleans up on termination,
SSH disconnection, or command failure.

## Verification

After attaching a new data disk, check `mdutil -as`. Disable indexing for that
specific volume if needed with `sudo mdutil -i off "/Volumes/your-data-disk"`.
An idle `mds` process does not by itself indicate that indexing is enabled.

After a planned reboot, verify from another machine that Tailscale, SSH, `rsync`,
and Screen Sharing work while the mini remains at the login screen. Also verify
that data volumes mount and the workloads came back; the `start` block in the
Rex session `server` shows how, and `~/Library/Logs/workloads-boot.log` why if
it is missing.
