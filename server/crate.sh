# Sourced by the scripts that install Bitview's crates or follow its mode. A
# mode is release (crates.io), prod, next or another branch of the official repository,
# or local (~/Developer/mono, which fleet copies from the workstation). Builds
# take their native-CPU flags from shared/home/.cargo/config.toml, linked
# during setup.

# The mode the build installed was built in, followed by the version of the
# last build of bitviewd: a crates.io release in release, a commit on a branch.
# ship install writes it once built, and removes it before building another
# mode, so it never names a mode the build installed lacks.
MODE_FILE="$HOME/.config/dots/mode"

# The mode and build each of Bitview's workloads runs, as build_record() named
# them when its supervisor started it, one file per crate. ship apply restarts
# a workload whose record differs from the one it would write now, and fleet
# reads them for what each server runs and in which mode. The tunnels keep
# their state there too (tunnels.sh).
RUNNING_DIR="$HOME/.config/dots/running"

# Each workload's failing exits, one line each, and beside it the end of its
# output then, which its block loses when start replaces it. ship status shows
# the last week's.
CRASH_LOG="$HOME/Library/Logs/dots/crashes.log"

# Where Bitview's builds from git come from, as cargo's records name it.
REPOSITORY=https://github.com/bitvieworg/bitview

# The mode the build installed was built in, MODE_FILE's first word: empty
# when none is, as while a build changes the mode.
built_mode() {
    awk '{ print $1; exit }' "$MODE_FILE" 2>/dev/null || true
}

# The build of CRATE installed, as cargo lists it: its version and, from git,
# its commit. A local build lists no change, so its binary's digest instead.
# ship status compares it with what a start recorded.
installed_build() {
    local line digest
    line="$(cargo install --list | awk -v crate="$1" '$1 == crate { print; exit }')"
    case "$line" in
        *" (/"*)
            digest="$(shasum < "$HOME/.cargo/bin/$1")" || return 1
            echo "$1 ${digest%% *}"
            ;;
        *) echo "$line" ;;
    esac
}

# What a start of CRATE records in RUNNING_DIR: the mode of the builds
# installed, on a line of its own, then installed_build. Bitview also records
# its cache-affecting arguments. fleet's current() reads the mode lines.
build_record() {
    local key
    echo "mode $(built_mode)"
    installed_build "$1" || return 1
    if [ "$1" = bitviewd ]; then
        key="$("$SERVER_DIR/bitview.sh" --cache-key)" || return 1
        echo "cache $key"
    fi
}

# The mode bitviewd was installed in, by its source. Empty when cargo did not
# install bitviewd.
bitview_mode() {
    cargo install --list | awk '
        $1 == "bitviewd" {
            if (NF == 2) print "release"
            else if ($3 ~ /^\(\//) print "local"
            else if ($3 ~ /[?&]branch=/) {
                sub(/.*[?&]branch=/, "", $3)
                sub(/[#&)].*/, "", $3)
                print $3
            }
            exit
        }'
}

# install_crate CRATE MODE [PIN] installs the PIN version, or the newest, and
# leaves one already installed. Only the binary named after CRATE: cargo takes
# an install as current only when it has every binary the package declares,
# so one behind a feature, as bitviewd 0.12.2's bitview-bindgen, would have
# it build the package again on every install.
install_crate() {
    local crate="$1" mode="$2" pin="${3:-}"
    case "$mode" in
        release)
            cargo install --locked "$crate" --bin "$crate" ${pin:+--version "$pin"}
            ;;
        local)
            # Build apart from the checkout's own target directory, so an
            # install neither replaces the binaries there nor makes the next
            # build there start over with other flags.
            cargo install --locked --path "$HOME/Developer/mono/crates/$crate" \
                --target-dir "$HOME/Library/Caches/bitview-build/install-target"
            ;;
        *)
            if [ -n "$pin" ]; then
                cargo install --locked --git "$REPOSITORY" --rev "$pin" "$crate" --bin "$crate"
            else
                cargo install --locked --git "$REPOSITORY" --branch "$mode" "$crate" --bin "$crate"
            fi
            ;;
    esac
}

# keep REV clones what the stopped Bitview of commit REV leaves: `plugins`, the
# data it made from the chain, and its bitviewd, for the way back from a build
# that changes that data, which REV then can't read. The mempool's audits and
# the logs stay out of it, as going back must not lose what they gained since.
# In scratch, whose folders brain's mini-disks sweeps once they are 2 days old.
# One that is there stays: an install cut off after it may have changed the data
# since.
keep() {
    local from="$EXTERNAL_VOLUME/bitview/plugins" kept="$EXTERNAL_VOLUME/scratch/bitview-$1" table
    [ ! -d "$kept/plugins" ] || return 0
    # The next build may write all of it again, on Bitcoin Core's disk.
    [ "$(df -k "$from" | awk 'END { print $4 }')" -gt "$(du -sk "$from" | cut -f 1)" ] || {
        echo "No room on $EXTERNAL_VOLUME to keep Bitview's data beside the next build's." >&2
        return 1
    }
    rm -rf "${kept:?}.new" "${kept:?}" && mkdir -p "$kept.new" && cp -Rc "$from" "$kept.new/plugins" || return 1
    # Written, not cloned: a clone made just after a stop can show an old disk
    # block in a table of regions, and Bitview then makes that plugin again.
    while read -r table; do
        cat "$from/$table" > "$kept.new/plugins/$table" || return 1
    done < <(cd "$from" && find . -name regions)
    cp "$HOME/.cargo/bin/bitviewd" "$kept.new/" && mv "$kept.new" "$kept"
}

# install_binary FILE REV moves FILE, a bitviewd built elsewhere from commit
# REV, into the place of the installed build, as a release does, with the
# records a build of it here would have left. Bitview stops first, its
# tunnels down before it, their requests finished (tunnels.sh down), then
# starts, and they come back once it answers. In between, with SHIP_KEEP=OLD, the
# commit it runs, that build and its data are kept (keep), or nothing changes;
# and data kept of REV takes the place of the newer build's.
install_binary() {
    local file="$1" rev="$2" version build mode records plugins kept
    source "$SERVER_DIR/external.sh"
    plugins="$EXTERNAL_VOLUME/bitview/plugins" kept="$EXTERNAL_VOLUME/scratch/bitview-$rev"
    # The version it says it is, read before anything stops, so a file this
    # mini cannot start fails here.
    version="$("$file" --version)"
    version="${version##* }"
    # Without the commit it may name (0.14.0+1a2b3c4): cargo lists the version alone.
    version="${version%%+*}"
    [[ $version == [0-9]* ]] || {
        echo "$file gives no version to --version." >&2
        return 1
    }
    # As cargo would list it.
    build="bitviewd $version (git+$REPOSITORY?rev=$rev#$rev)"
    read -r mode _ < "$MODE_FILE"
    "$SERVER_DIR/workloads.sh" stop bitviewd
    if [ -n "${SHIP_KEEP:-}" ] && ! keep "$SHIP_KEEP"; then
        "$SERVER_DIR/workloads.sh" start
        return 1
    fi
    # The binary, its data, then the records, and FILE goes last: cut off
    # anywhere, the same install again ends it, and no newer build starts on
    # the data put back.
    cp "$file" "$HOME/.cargo/bin/bitviewd.new"
    mv -f "$HOME/.cargo/bin/bitviewd.new" "$HOME/.cargo/bin/bitviewd"
    if [ -d "$kept/plugins" ]; then
        [ ! -d "$plugins" ] || mv "$plugins" "$kept/newer"
        mv "$kept/plugins" "$plugins"
    fi
    echo "$mode $rev" > "$MODE_FILE"
    # cargo's two records, .crates.toml last: its commit is what a start
    # records, so a stop midway (a reboot) leaves a record that Bitview's own
    # /version contradicts, and the release installs again.
    for records in "$HOME/.cargo/.crates2.json" "$HOME/.cargo/.crates.toml"; do
        sed "s|\"bitviewd [0-9][^\"]*\"|\"$build\"|" "$records" > "$records.new"
        grep -F "\"$build\"" "$records.new" >/dev/null
        mv -f "$records.new" "$records"
    done
    "$SERVER_DIR/workloads.sh" start
    rm -rf "${kept:?}" "${file:?}"
}

# build_binary REV PROFILE TOOLCHAIN builds bitviewd here from commit REV, in
# cargo's PROFILE and with TOOLCHAIN (REV's rust-toolchain.toml names it, which
# an install from git never reads), for this mini's own CPU like every build
# here, then installs it as install_binary does. A release runs it only once it
# has taken this mini out of prod, as a build beside a serving Bitview stalls
# it. The build's folder goes before and after: a killed build leaves only it.
# Clippy and rustfmt come too: the seats' checks and generators on a borrowed
# mini use the same toolchain.
build_binary() {
    local rev="$1" profile="$2" toolchain="$3" dir="$HOME/Library/Caches/bitview-build/release"
    rm -rf "${dir:?}"
    rustup toolchain install "$toolchain" --profile minimal --component clippy,rustfmt
    RUSTUP_TOOLCHAIN="$toolchain" cargo install --locked --git "$REPOSITORY" --rev "$rev" bitviewd --bin bitviewd \
        --profile "$profile" --root "$dir" --target-dir "$dir/target"
    install_binary "$dir/bin/bitviewd" "$rev"
    rm -rf "${dir:?}"
}
