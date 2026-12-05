# dots

Shared macOS dotfiles and setup for a workstation and headless Mac minis.
The workstation is an agents' Mac: it runs T3 Code, Claude Code, and Codex,
controls the minis with `fleet`, and reaches them over Tailscale. It installs
what that work needs and nothing personal.
Run commands from this repository's root as your normal login user.

## Setup

On a new Mac, as its user, with nothing installed yet:

```sh
curl -fsSL https://raw.githubusercontent.com/nym21/dots/main/bootstrap | bash -s -- pc
```

`bootstrap` installs the Command Line Tools, clones this repository into
`~/Developer/dots` over HTTPS, and runs `./pc/setup.sh`; from a clone, run that
directly. For a headless mini, follow the
[server setup instructions](server/README.md), then run `bootstrap` with
`server`, or `./server/setup.sh`. Setup ends by listing what only you can do,
such as logins, while it is missing; run it again to check. T3 Code and the Rex
app are installed by hand.

Setup installs the shared packages and the role's, from the `Brewfile` and
`cargo.txt` in `shared/` and in the role's directory. It links `shared/home/`
and the role's dotfiles into your home directory, keeping existing files as
`.backup`; edit the repository's files to change them. On the workstation, it
also has dots push over SSH, as the workstation makes every Git write.

Codex and Claude Code write machine state into their settings, such as
trusted projects, hooks, and auto mode, so their settings cannot be linked:
setup and `ship update` merge `shared/home/.codex/config.toml` and
`shared/home/.claude/settings.json` into each machine's own file. Shared keys
overwrite the machine's values and the rest is kept; removing a key from a
shared file does not remove it from machines that have it.

The workstation runs a second Claude account from `~/.claude-2`, whose login
and session state are its own, the rest linked to `~/.claude`'s: rules,
settings, skills, agents, plugins, memory and transcripts. Setup makes those
links and adds it to T3 as the provider instance "Claude 2", when T3 is
installed; its login is one of the steps setup lists. Edit settings in
`~/.claude/settings.json` only: moving a new file over the second account's
link replaces it with a copy, which brain sync reports.

One tool cannot come from the Brewfile: **`cargo-hawk`** comes from Astral's
installer, which setup and `ship update` run when a newer release is out:
Cargo cannot build it, and each release is built against one stable Rust, so a
Rust update needs its newest.

Both roles turn the firewall on and Spotlight's index off. On the workstation,
setup keeps it from ever sleeping, on battery or with its lid closed too, and
its display on with no screen saver, so nothing locks it, which iPhone
Mirroring's automatic sign-in needs; with the lid closed, a display must stay
attached (an HDMI dummy does). Mullvad carries Transmission alone, and the
rest of this Mac goes direct: no Mullvad app, whose whole-Mac tunnel stalled
under build load until the Mac had no internet, but a WireGuard tunnel of this
Mac's own, `pc/transmission-vpn`, which a LaunchDaemon brings up at boot and
restarts when its handshake goes stale. Only packets from its address use it,
which is what Transmission binds to, and that address can leave through
nothing else, so with the tunnel down Transmission reaches no one. Its device
is registered by hand, once, with the account number
(`sudo /usr/local/sbin/transmission-vpn register`). Setup also runs this Mac's Bitcoin Core node
(`pc/bitcoin.sh`, a LaunchAgent whose first sync runs fast, then plain) and
installs the private `stream` repo, the home video server.

This Mac comes back by itself after any restart: FileVault stays off, as macOS
refuses automatic login with it on, and setup says when either is wrong.
`pc/password.sh` gives its user a new password, five random words shown once,
and sets it everywhere that holds it: the account, the login keychain, the
"agent mac password" item and automatic login.

## Layout

- `shared/`: what both roles use: packages, shell dotfiles, setup internals, and `ship`; also the servers' Helix config.
- `pc/`: the workstation: development tools, Codex and Claude Code, Chromium for screenshots and checks, `ffmpeg`, `ios-webkit-debug-proxy` for Mobile Safari on a real iPhone, Transmission's Mullvad tunnel, `fleet`, `trex`, and Cloudflare's `cf`, which Bun runs as the workstation has no Node. Its own Bitview, a debug build of the commit `pc/bitview-dev` checks (`~/Developer/mono`'s `next` once it moves, or a release's candidate; built by `pc/bitview-bin` from the commit alone, each verdict a line in `~/Library/Application Support/bitviewd/checked.tsv`; the check behind the invariants release builds leave out; a new indexer format rebuilds its data from genesis, in debug, and a build of an older format is held), is served to the tailnet alone, at port 4110 of its name.
- `server/`: headless setup, profile, Helix and difftastic, and the workloads.
- `tests/`: stand-in tests of `fleet` and the scripts it runs on the servers,
  each run on this Mac alone with fakes for whatever it would change or reach:
  `tests/run.sh` runs them all, in about 20 seconds, and fails when any check
  does. `tests/tunnels.sh` builds a stand-in `cloudflared`, so it needs Xcode's
  Command Line Tools.

Each role's `setup.sh` sources `shared/setup.sh` for what both share. Servers
stay lean: development happens on the workstation.

## Maintenance

Every Mac has `ship`, for itself; the workstation also has `fleet`, for the
servers. Setup links them into `~/.local/bin` and records the Mac's role in
`~/.config/dots/role`. They run the scripts in this repository, so pulling it
updates them. `ship` alone lists this Mac's commands.

```sh
ship update    # Update everything and restart what changed; macOS last.
ship clean     # Free what caches and old builds take; ship update runs it too.
ship status    # On the workstation: what only you can do, while it is missing.
fleet init     # On the workstation: what fleet needs from you, once: logins, tunnels, passwords, Rex.
fleet status   # On the workstation: one line per server, its role, and what is due.
fleet role     # On the workstation: which servers serve prod and which next.
fleet update   # On the workstation: update the systems of the servers out of prod; prod moves to those on its commit.
fleet leave    # On the workstation: take a server out of prod, while two stay; a take of its lock runs it.
fleet join     # On the workstation: put back in prod every server that may serve it; health runs it hourly.
fleet restart  # On the workstation: restart the servers' workloads cleanly, in turn.
fleet reboot   # On the workstation: restart the servers themselves, cleanly, in turn.
fleet shutdown # On the workstation: turn the servers off, cleanly, in turn.
fleet tunnels  # On the workstation: give the servers their roles' tunnels, updating nothing.
fleet log      # On the workstation: how many servers each tunnel had, and when below its floor.
fleet purge    # On the workstation: purge Cloudflare's cache of the servers' hostnames.
fleet health   # Run hourly by a LaunchAgent: log and report what fails, changing nothing.
```

`ship update` pulls this repository and runs the version pulled. It installs
what the Brewfiles and Cargo lists gained, upgrades Homebrew, Rust, and the
listed Cargo tools, and names anything installed that the lists lack, so the
Macs stay alike: add it to one, or uninstall it. On a server it updates Rex and
the workloads within the mini's mode (see the
[server instructions](server/README.md)), leaving Bitview as a release
installed it, in two halves that `fleet` runs
apart: `ship fetch` readies everything while the mini serves next, restarting
nothing, then `ship apply` restarts only what runs an older build than the one
installed, for the seconds that takes. It then runs `ship clean`, which keeps
what is in use and frees the rest: Homebrew's downloads, Rust toolchains but the
default and those a project pins, Cargo's caches, builds unused for 30 days,
old releases of Codex's packages, and simulator runtimes but the newest stable
iOS. Last, if macOS has an update, it downloads it, waits 30 seconds for
Ctrl-C, stops a server's workloads cleanly, installs it, and restarts, the
workloads coming back at boot, or at once if the install fails or does not
restart the Mac within 10 minutes; without one, it installs the newest of the
other updates, such as the Command Line Tools. On a server, `ship update` in a
terminal then moves the Tailscale daemon onto Homebrew's newest tailscaled
(see [Passwords](#passwords)).

### Passwords

`ship update` asks for a password only when a step needs root. With
`/etc/sudoers.d/dots`, which setup installs, it installs Apple's updates and,
on a server, restarts the Rex server without one; when that file lacks a rule,
the first such step asks once to add it, and that step and later runs need
none, and a rule dots no longer makes goes once a password is at hand.
Installing a daemon still asks, and macOS asks for its owner's password to
download an update as well as to install it, so without a terminal
`ship update` leaves it.

On every Mac, Tailscale's daemon runs as root from `/usr/local/libexec/tailscaled`,
a copy of Homebrew's that only root can change: Homebrew's own belongs to the
login user, so root running it would let anything running as that user become
root. `shared/tailscale.sh --update` brings the copy and the daemon onto Homebrew's
newest, which needs root, restarting the daemon only when that changes it,
and puts back what it ran should the daemon not come back within two minutes.

`fleet` holds the servers' password for the two jobs that need it there,
macOS's updates and the Tailscale daemon's. `fleet init` asks for `mini`'s
password on each server, trying the one just typed before asking for another,
checks it there, and keeps it in this Mac's login keychain; run again, it asks
only for one missing or no longer right, as after a change. `fleet update`
never asks: it checks each server's first, and one missing or no longer right
goes without those two jobs, saying to run `fleet init`, a refused one not
tried again until `fleet init` keeps another, so a changed password costs the
server one failed attempt rather than one an hour, and the run ends
failing; `ship status` lists `fleet init` while
one is not kept. Just before such a job, `fleet` writes the password to the
server's `~/.config/dots/password`, readable by `mini` alone, and the job,
through `shared/lent.sh`, reads it and deletes it at once, so it is on disk for
seconds, then only in that script's memory, never its environment; `sudo` and
`softwareupdate` get it on their input. One no job read, as when a restart
came first, goes at the server's next boot, at the next run's check, or at the
end of the run.

## Servers

The workstation decides what each server runs. `pc/fleet.conf` lists the
servers by their Tailscale names, the floor, and `prod`'s tunnels. Mono's
branches are tiers, each a prefix of the one before it and promoted by
fast-forward: `main` the releases, `prod` what bitview.space runs, `next` the
work in progress, and feature branches off `next`. next.bitview.space is
retired: Cloudflare sends it to bitview.space with a 301 that keeps the path
and query.

Every server serves prod while it serves, at the tip, the commit `prod`
names, with no job of fleet's running there, no hold on it, and nobody
waiting for it unless prod's floor needs it (see [Holds](#holds)); the others
serve only their own tunnels. A server leaves prod only for timed work
(`fleet leave`, which a take of its lock runs first) or a release's install,
and comes back with `fleet join`, which the
lock's release starts at once and `fleet health` also runs hourly: it only
puts servers back, never takes one out or flips. The lock's gate asks
`fleet leave --check`, which only reads whether the server still holds a
shared tunnel. `FLEET_FLOOR` lowers prod's floor for one run (a rollback with a
server dead, which brain's release.sh names). No server builds Bitview, as a build beside a serving Bitview
stalls it for a minute (memory, not CPU, so `nice` does not help): a release
builds it on the workstation, once for each CPU, its code byte for byte a
mini's own build, and installs it on two servers out of prod, an M4 and an
M6 (brain's `fleet-build/release.sh`). Roles are never kept, only read, each
run. Pushing `prod` to the commit those two run has the next `fleet tunnels`
or `fleet update` flip: they take prod's tunnels and the servers on the old
commit leave them together (seconds); pushed back to what the others still
run, it flips back. `prod` pushed to a commit fewer than two servers run
moves nothing: `fleet` says so, and a release installs it. `fleet role`
prints each server's role now.

One server in prod records block audits, the recorder, until it leaves; the
others copy its record of each block (`~/.config/dots/audit-from`), and a
server joins prod only once it holds the recorder's audits of every block
since it stopped copying them. When not, it is seeded: its own store removed
and the recorder's copy put alone in its import folder, which bitviewd rebuilds
the store from at its start, so it then holds exactly the recorder's audits (a
merge into its own would keep its record of a block the recorder lacks). A
seed is tried once per server and commit: one that fails is said loudly and
not repeated at that commit.

Since tunnel tokens go out by name, `fleet update` first
checks that every server is on the tailnet under its `fleet.conf` name and
calls itself that; `fleet status` also names a Mac on the tailnet that
`fleet.conf` lacks.

### Tunnels

A tunnel is named after what it serves: the site (`prod`),
or a server, which serves the tunnel named after it too, to
reach that server alone, at a hostname such as `m4-1.bitview.space`. Cloudflare
holds the tokens; `fleet` keeps them at hand in the Git-ignored `pc/.tunnels`,
one `NAME TOKEN` per line, fetching any it lacks with `cf`, so a new
workstation needs only Cloudflare's login. Each server gets only its own
tunnels' tokens.

`prod`'s tunnel keeps a floor of servers holding it ready, two at its
commit, and a server's own tunnel one, at every step of every `fleet`
command: a server leaves a tunnel only while the others holding it ready,
counted just before, number at least its floor, so prod has two servers
throughout a flip, and a prod server never restarts. Desired is the roles
alone; what each server holds is what its
tunnels run, which `fleet` reads from all of them before each step, so a run
stopped at any moment and run again starts from there, with nothing to resume.
A server that does not answer is left as it is, as what it holds is unknown,
never nothing. A run stopped between a tunnel's gain and its drop, which only
killing it does, leaves the tunnel on the servers leaving it too until the next
run of `fleet update` or `fleet tunnels`.

`fleet tunnels` gives the servers their roles' tunnels now and updates
nothing, as a flip due, or after an outage: the servers gaining a tunnel take
it, waiting until it is connected, then those losing it leave it together. A
server takes one of prod's tunnels only while it runs the commit `prod`
names; during a flip both versions serve
prod for seconds (each ETag carries the release, so caches never hand one
version's file to the other). The run ends failing while a tunnel's servers
holding it ready are not those its role gives it.
`fleet rotate TUNNEL...` gives each tunnel a new token, as when one leaked:
Cloudflare takes a new secret and from then on refuses the old token's new
connections, keeping those it has, and each server holding the tunnel takes
the new token in turn, the next only once Cloudflare
has the new connector, so a shared tunnel loses one server at a time, for
seconds. Any connector left from the old token is then dropped.
Each tunnel's cache is purged once the servers holding it run one version
again, other than the one it was last purged for (kept in
`~/Library/Application Support/dots/purged`, so a run stopped before its purge
leaves it to the next).

`fleet log [SINCE]` merges the servers' `tunnels.log`, where each server notes
every tunnel it gains or loses (see the
[server instructions](server/README.md#cloudflare-tunnels)), into how many
servers held each tunnel ready at each change since SINCE, a day ago by
default, the changes of one second taken together, then the fewest and every
span below its floor.

### Holds

Timed work on a server, a benchmark or a profile, holds its lock in brain,
`~/Developer/brain/bin/SERVER-lock`, or `next-m4-lock` and `next-m6-lock`,
which take the last server of that CPU out of prod, else the last of that
CPU. A take first takes the server out of prod (`fleet leave`, which waits
while prod needs it for its floor); the lock's gate then refuses a grant on a
server back in prod. Every `fleet` command that changes a server (`update`,
`restart`, `reboot`, `shutdown`, `tunnels`) takes its lock, as `fleet-auto`,
before it updates it, restarts it or gives it prod, and keeps it until the run
ends, or until a server it restarted serves again, so no timed work starts on
a server fleet is changing. A run waits a second for it, then stops with
status 4, naming the holder. `--force` goes on over a hold, as when the holder
runs fleet on its own server (`fleet reboot --force m6-2` before a bench).
`fleet update` leaves a held server alone, and a held server never takes
prod; one someone waits for takes it only when prod's floor needs it, and its
waiter is then refused at its grant and loses its place. A release holds its
servers from their install to their join and names its hold in
`FLEET_HOLDER`: fleet changes those servers and
gives them prod as if the holds were its own, and keeps them. fleet's own hold
on a server it restarted ends once it serves. Nothing in `fleet.conf` changes
for a hold.

### Setting up

`fleet init [SERVER...]`, all of them by default, is what `fleet` needs from
you, once for a new workstation and again after adding a server to
`fleet.conf`, each part only where it is missing, so a rerun changes nothing.
In a terminal, in turn:

1. The tailnet: `shared/tailscale.sh` sets up Tailscale's daemon and prints
   the login link, when the daemon does not run.
2. Cloudflare's: `cf auth login`, when `cf` is not logged in.
3. Each server's own tunnel, keeping Cloudflare to the names: it gives every
   tunnel its `pc/.tunnels` name, and for each server creates its tunnel,
   routes the server's hostname alone through it to the site, makes that
   hostname the only DNS name pointing at it, and saves its token, each only
   where that differs.
4. `mini`'s password on each server (see [Passwords](#passwords)).
5. The Rex app's forwards to the servers, with `trex`.

`ship status` says to run it, and which part is missing.

### Updates

`fleet update [SERVER...]`, all of them by default, updates the servers out
of prod among them, never prod's, and never their Bitview, which a release
installs:

1. It pins `prod`'s commit and works out the roles (see [Servers](#servers)),
   flipping first when one is due, and says so, ending incomplete, when fewer
   than two servers run that commit.
2. It readies the servers out of prod at once, and runs `ship fetch` there at
   a low priority. That
   does all of `ship update` that restarts nothing: Homebrew, Rust, Cargo, Rex's
   newest build, the cleanup, and Apple's other updates
   while no macOS update waits; then macOS's download, as a job of its own,
   with the password `fleet` lends it (see [Passwords](#passwords)). Each is a
   job of the server's own, which finishes however this Mac or the connection
   fares. A server that fails to get ready is left as it is while the others
   update, and the run ends failing.
3. Then it takes them one at a time. When `ship apply --pending` says `ship
   apply` would restart anything (the Rex server, Bitview on a build a
   release installed, the tunnels on a new cloudflared or a changed `tunnels.sh`, or
   the whole node on a new Bitcoin Core), or a macOS update waits, the server first leaves its shared
   tunnels, each only while it keeps its floor without it and the servers
   already gone. A server that would take a tunnel below its floor is left as
   it is, and the run ends failing.
4. On all of them at once, it runs `ship apply`, which restarts only what runs another build
   than the one installed and starts what is not running, then waits until the
   server serves, workloads running, tunnels connected and Bitview at the tip:
   about 10 seconds for a restart, or as long as Bitview recomputes what a new
   version changed. Its Tailscale daemon then
   moves onto Homebrew's newest tailscaled, when that changes it, and a macOS
   update that the fetch found installs, with the lent password, and restarts
   the server, which must serve again on it; macOS's automatic updates are
   then turned off where one was on (`server/updates-off.sh`). A server that
   restarted lets its hold go here, so timed work waiting for it starts while
   the others still re-index (11-29: two servers held 3.1 h for 1.5 h each).
5. Once all serve, they get their tunnels back as in `fleet tunnels`, and those
   on `prod`'s commit take prod (a flip, when it moved). Caches are purged as
   there, and IndexNow told of the pages a new prod commit changed, once every
   prod server serves it.

A release that cannot serve beside the one before it is switched by hand that
day; `fleet` has no such mode.

(Temporary, with the shim in `tunnels.sh`: delete both once no mini has
`~/.config/dots/running/tunnels.pid`.) `tunnels.sh` changed how it reports its
tunnels in November 2026, so each mini's running one restarts into the new
one, as `ship apply` does for any change of it. Until then, a mini on the old
one counts as holding its tunnels while each of its `cloudflared` is
connected, and `set` has it take a new token file with its own reload. A
server restarts into the new one at its next update out of prod.

Every connection to a server has keepalives, so one that goes away mid-step
ends rather than waits, and one that stops answering while it readies is left
out after an hour rather than holding the others' update. It stops if `ship
apply` fails, if a server does not answer or serve again within 12 hours, or at
once when a workload of the server crashed, as it stays down until looked at:
the later servers, prod among them, could fail the same way. A step that stops and starts what a server runs
is a job of the server's own, started with `nohup`, which finishes there however
the connection fares, while `fleet` follows its output and, after a lost
connection, takes it up again, one job at a time on each server, a later one
waiting for an earlier one, as of a run cut short.

Nothing updates the servers by itself: a server out of prod installs the
Bitview a release builds for it, and what a release's or a hand's `fleet
update` gives it: Homebrew, Rust, Rex, cloudflared, Bitcoin Core, Tailscale, and macOS's
updates, major upgrades included, which a prod server gets once it is out.
An hourly install of `next`'s newest commit only collided with the releases
and benches those servers are for: on 2026-11-30 one started a full reindex
under a release. `fleet tunnels`, which a promotion runs, makes the flip and
tells search engines which pages the new prod version changed.
`fleet reboot [SERVER...]` and `fleet shutdown [SERVER...]` restart or turn
off the Macs themselves, one at a time, each as a job with its password lent:
`server/power.sh`, which is `ship reboot` and `ship shutdown` there, stops the
workloads cleanly first, as shutting down would end Bitcoin Core mid-write, and
the boot daemon starts them again. Each leaves its tunnels first, as in an
update; rebooted, the next goes once it serves again and has its tunnels back,
or, one that wasn't serving, as a mini benching, once it answers on a new boot. A
fresh boot before a benchmark keeps runs comparable.

One `fleet update`, `restart`, `reboot` or `shutdown` runs at a time: another stops at once.
`fleet health`, which a LaunchAgent that setup and `ship update` install runs
hourly, first runs `fleet join` (a server back from timed work, or a
recorder gone and replaced), then logs to `~/Library/Logs/fleet-health.log`
one line: what each server does (serving, catching up, held by whom,
updating, crashed, not serving or unreachable) and how many serve prod's
tunnel against its floor. It also fails a server serving and free yet out of
prod, whatever it runs (one a release or bench left on another commit, killed
before its own put it back, included), naming a failed audit seed, and a keep
`fleet status` calls loud.
A failure that lasts 3 hours reaches the owner: prod's tunnel below its floor,
as when one of its servers fails, by one text (brain's `ping --now`) at
its start and one when it recovers; a server failing by one line in brain's
`todo/dots.md`, kept while it lasts. Held and catching up are no failures, and
nothing is kept while no server answers, as when this Mac is offline.
`ship status` says when none ran for over 3 days.

### Automatic macOS updates

`server/updates-off.sh` writes these keys to false on a server, as they read as on
when unset: `AutomaticallyInstallMacOSUpdates`, `AutomaticDownload`,
`CriticalUpdateInstall` and the App Store's `AutoUpdate`. Servers install and
restart nothing by themselves: a macOS update, which restarts, or a background
download mid-benchmark would spoil a run, so Apple's updates come only through
`ship update` and `fleet update`.

`ConfigDataInstall` (XProtect and other config data) and `SplatEnabled`
(background security patches) stay on, as dots has no install path of its own
for them yet and `SplatEnabled`'s meaning is unconfirmed; the script leaves
them alone. All minis keep both on: m6-2 and m4-1 were set on 2026-12-01, m6-1
has `SplatEnabled` on and `ConfigDataInstall` unset (reads as on). m4-2 gets
`updates-off.sh` after its holds.

### Status and alerts

`fleet status` prints a line per server with its role, and flags a server
whose tunnels differ from its role's, a tunnel that serves more than one
version, `prod` naming a commit fewer than two servers run, and a macOS
update downloaded for `fleet update` to install. `ship status` ends with the
server's keep (brain's `release/install-mini.sh`: the commit before, its binary
and an APFS clone of its data): its commit, age, and unshared size, what
deleting it would free, read from the volume (`server/private-size.c`, APFS's
private size of each file, built there on first use). `fleet status` and
`fleet health` call loud a keep over a quarter of the volume's free space (it
grows about 1.8 GiB an hour, so a fixed size would call normal keeps loud) or
of unknown size, a
second copy of the data beside it, and a server at prod's commit keeping
another than prod's previous, which fleet records at each flip
(`~/Library/Application Support/dots/prod`). A keep never expires: prod once
went back 1.6 days after a release.

Cloudflare emails when the shared `prod` tunnel goes down, comes
back, or degrades. Each server's own tunnel sends no email.
Their state, which shows a deliberate restart, a crash, a server down or Bitview
stuck behind the tip, is in Cloudflare's dashboard and in `fleet status` (see
the [server instructions](server/README.md#cloudflare-tunnels)).

## SSH over Tailscale

Every Mac runs Tailscale's daemon as root, from `shared/tailscale.sh` (the
workstation's `fleet init` runs it, a server's setup by hand), so the
servers' Tailscale names work everywhere: `ssh mini@m6-2`,
`rsync -avP mini@m6-1:/path/ dest/`, or Screen Sharing at `vnc://mini@m6-2`.
Tailscale SSH stays off: the servers take OpenSSH logins with your key alone.

PC setup also makes `trex` available on your PATH, and `rex`, the Rex app's
command-line tool, which the app keeps inside its bundle. Keep every server's
Rex reachable from the Rex app with `trex`, which also makes each server a host
of your Rex home, named after it, so the Rex app lists it and `rex -S SERVER`
reaches it:

```sh
trex         # forward every server in pc/fleet.conf
trex --stop  # stop them all until the next trex
```

The servers are those in `pc/fleet.conf`, by their Tailscale names. `trex`
checks a new one once and skips it unless it accepts your SSH key as `mini` and
runs a Rex server. Each server keeps the port it was first given, in
`~/Library/Application Support/trex/ports`, so its host stays valid; `fleet init`
runs `trex` after adding a server to `fleet.conf`. Each forward runs `ssh` as a
LaunchAgent that starts at login and reconnects on its own. The Rex app only
accepts http(s) hosts and Rex has no login on them, so any process on this Mac
can use the ports to act as the servers' users.
