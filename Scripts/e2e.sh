#!/bin/bash
# Scripted real-run tests: drives the REAL app (no demo) through user flows
# against the REAL brew, with a step script per phase (TANKARD_E2E=1 +
# TANKARD_SCRIPT; see Sources/TankardApp/ScriptLaunch.swift and
# Sources/TankardAppModel/ScriptRunner.swift for the step vocabulary).
#
#   Scripts/e2e.sh [--no-build] [--app PATH] [--out DIR] [--wait] SCENARIO...
#   Scripts/e2e.sh all                 every scenario below
#   Scripts/e2e.sh --list              the scenarios
#   Scripts/e2e.sh --steps             the step vocabulary
#
# Scenarios:
#   welcome    no brew → the welcome screen; then a first launch with fresh
#              settings and no cache reads brew live, Refresh (runs brew
#              update), Discover search
#   formula    install `hello` from Discover, pin, unpin, uninstall
#   pinned     install `hello`, pin it; Uninstall is blocked (brew would
#              refuse a pinned formula and still exit 0); Unpin and Uninstall
#   orphans    install `luarocks` (needs `lua`, not installed beforehand),
#              uninstall with "Also remove these" on: both gone; again
#              with it off: lua stays, and `brew autoremove --dry-run` lists
#              exactly what the sheet listed; then uninstall lua
#   autoreview (not in `all`; E2E_AUTOREVIEW_OK=1, for a VM) Uninstall asks brew uninstall
#              --dry-run: lists what brew would also remove; Cancel removes nothing; an
#              unreadable list refuses; confirming removes exactly the list (see the
#              scenario for E2E_AUTOREVIEW_ENV/FILE/MODE)
#   oldbrew    (not in `all`; E2E_OLDBREW_OK=1, brew < 7.0.13) Uninstall on an old brew: the
#              "Homebrew is too old" alert; nothing is uninstalled, the Cellar is unchanged
#   cask       install the font cask `font-press-start-2p` from Discover
#              (no app in /Applications), uninstall (App Management explainer)
#   security   Scan for Vulnerabilities (real brew vulns), then no leftover
#              `brew vulns` process, in the app or after it quit
#   settings   every Settings toggle on, relaunch: still on; off again
#   restore    a throwaway local tap (file:// git repo, made here): Add Tap,
#              Trust, Untrust, Trust, a probe formula 1.0 → 1.1 upgrade through the app,
#              post-install notes, a manual restore point, a real rollback to
#              1.0, pin/unpin, uninstall, Remove Tap
#   adopt      Adopt Apps: AnyBar 0.2.3 (cask anybar), downloaded from the
#              cask's own URL and sha256-checked, copied to /Applications by
#              hand; the scan, adopt it (brew install --cask --adopt), the
#              self-update choice, then uninstall the cask: the app is gone
#   progress   download progress in the sheet: install the font cask
#              `font-inter` (~34 MB zip, no app) with its cached download
#              removed first, so brew really downloads it; the sheet must
#              show "Downloading font-inter… x of y MB (n%)" (captured as
#              NN-install-mid-download.png); then uninstall. curl is held to
#              5 MB/s (a brew.env of the run's own, through XDG_CONFIG_HOME;
#              yours isn't read or changed): at full speed the download can
#              end before its size is known, and there is nothing to show
#   prefetch   0.8.3 parallel downloads: a throwaway local tap (file:// git)
#              with two casks whose zips come from a local, throttled HTTP
#              server on 127.0.0.1 (6 MB at ~3 MB/s each); 1.0 installed from
#              the shell, both upgraded to 1.1 in one session: one
#              `brew fetch --cask` downloads both at once (combined progress
#              captured as NN-...-prefetch.png), then the two upgrades pour
#              from the cache; then uninstall, untrust, untap
#   background the throttled background `brew update` on the real brew (a
#              seconds interval in the run's suite; FETCH_HEAD only read):
#              due -> exactly one update; a relaunch inside the interval
#              runs none; HOMEBREW_NO_AUTO_UPDATE=1 runs none; Upgrade on a
#              throwaway tap's probe (1.0 -> 1.1) clicked during an update:
#              the sheet says it waits for brew update, then upgrades
#
# Each phase writes OUT/<scenario>/<phase>/: NN-step.png per step,
# results.jsonl (one JSON line per step: pass/fail, checks, model state),
# summary.json and app.log. The summary at the end says PASS/FAIL per phase.
#
# Isolation: settings go to a defaults suite of this run's own,
# `net.mindtricks.tankard.e2e.<pid>` (emptied at the start of each scenario:
# a first launch; deleted at the end), Tankard's files to
# OUT/<scenario>/state: the status and insights caches, Discover's
# formulae.brew.sh cache (state/api), History, restore points, logs. Your
# own settings, caches, History and restore points are not read or written.
# 0.8.4: AppKit and SwiftUI keep their own keys in the app's domain (the
# window frame, the menu-bar item's visibility, ...), not in that suite, so
# the run launches a copy of the app re-signed ad hoc with a bundle
# identifier of its own, net.mindtricks.tankard.e2e.app.<pid>: whatever
# they write lands in that throwaway domain (deleted at the end, with the
# copy). The run then checks that net.mindtricks.tankard (the plist's md5)
# is unchanged and fails if not. --real-id runs the app as given instead
# (its own signature and identity, e.g. for a notarized build's App
# Management grant); the check still runs.
#
# One run at a time on this Mac: the scenarios share the real brew (and its
# packages), so a run holds the lock /tmp/net.mindtricks.tankard.e2e.lock
# (a directory with the holder's pid; a dead holder's lock is taken over).
# A second run refuses with the holder's pid, or with --wait waits for it.
#
# What it changes on this Mac: it installs and removes the scenario's own
# throwaway packages (hello, luarocks + lua, font-press-start-2p, font-inter, tankard-e2e-probe,
# tankard-e2e-pfetch-a/-b) and adds/removes its own taps (tankard-e2e/probe,
# tankard-e2e-pfetch/probe). Safety checks first:
#   - a scenario is skipped if its package is already installed (it would
#     uninstall yours) or its tap already exists;
#   - Tankard's uninstall sets HOMEBREW_NO_AUTOREMOVE=1 (only what the
#     sheet lists goes), but a scenario still refuses to start when
#     `brew autoremove --dry-run` already lists something: the orphans
#     cross-check needs a clean baseline, and a stray autoremove (an older
#     build, a manual brew uninstall meanwhile) would take your packages;
#   - installs run with "Keep the previous version" on, so brew's periodic
#     `brew cleanup` (which an install can trigger) doesn't run.
# Never runs brew upgrade/cleanup/autoremove on anything else. The welcome
# scenario's Refresh runs `brew update` (as the button does).
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)

APP=dist/Tankard.app
OUT=dist/e2e
BUILD=1
PHASE_TIMEOUT=${E2E_PHASE_TIMEOUT:-1200}
SCENARIOS=()
ALL=(welcome formula pinned orphans cask progress security settings restore adopt prefetch background)
while [ $# -gt 0 ]; do
    case "$1" in
        --no-build) BUILD=0 ;;
        --app) APP=${2%/}; BUILD=0; shift ;;
        --out) OUT=$2; shift ;;
        --wait) WAIT_LOCK=1 ;;
        --real-id) REAL_ID=1 ;;
        --list) printf '%s\n' "${ALL[@]}"; exit 0 ;;
        --steps) STEPS_HELP=1 ;;
        -h|--help) sed -n '2,100p' "$0"; exit 0 ;;
        all) SCENARIOS+=("${ALL[@]}") ;;
        -*) echo "e2e.sh: unknown option $1" >&2; exit 2 ;;
        *) SCENARIOS+=("$1") ;;
    esac
    shift
done

[ $BUILD = 1 ] && { Scripts/bundle-app.sh --out "$(dirname "$APP")" || exit 1; }
BIN="$APP/Contents/MacOS/Tankard"
[ -x "$BIN" ] || { echo "e2e.sh: no app at $APP" >&2; exit 1; }
BIN=$(cd "$(dirname "$BIN")" && pwd)/Tankard
mkdir -p "$OUT" || { echo "e2e.sh: cannot create the output dir $OUT" >&2; exit 1; }
OUT=$(cd "$OUT" && pwd) || { echo "e2e.sh: cannot enter the output dir $OUT" >&2; exit 1; }
[ -d "$OUT" ] && [ -w "$OUT" ] || { echo "e2e.sh: the output dir $OUT is not writable" >&2; exit 1; }

if [ "${STEPS_HELP:-0}" = 1 ]; then
    # The vocabulary, from the app itself (an unknown verb lists it).
    tmp=$(mktemp -d) && [ -d "$tmp" ] || { echo "e2e.sh: mktemp -d failed" >&2; exit 1; }
    echo "help" > "$tmp/s"
    # Its own suite, deleted after (without one the app falls back to the
    # shared net.mindtricks.tankard.e2e, which then stays behind).
    TANKARD_E2E=1 TANKARD_E2E_SUITE=net.mindtricks.tankard.e2e.$$ TANKARD_SCRIPT="$tmp/s" TANKARD_SCRIPT_OUT="$tmp/o" TANKARD_DEMO=intelbrew "$BIN" -ApplePersistenceIgnoreState YES 2>&1 >/dev/null | sed 's/^e2e: //'
    defaults delete net.mindtricks.tankard.e2e.$$ >/dev/null 2>&1
    rm -f ~/Library/Preferences/net.mindtricks.tankard.e2e.$$.plist
    rm -rf "$tmp"
    exit 0
fi
[ ${#SCENARIOS[@]} -gt 0 ] || { echo "e2e.sh: name a scenario (--list), or all" >&2; exit 2; }

# MARK: one run at a time (machine-wide)

LOCK=/tmp/net.mindtricks.tankard.e2e.lock
lock_holder() { cat "$LOCK/pid" 2>/dev/null; }
release_lock() { [ "$(lock_holder)" = "$$" ] && rm -rf "$LOCK"; }
take_lock() {
    local waited=0 holder empty=0
    while ! mkdir "$LOCK" 2>/dev/null; do
        holder=$(lock_holder)
        if [ -z "$holder" ]; then
            # Another run made it a moment ago and is writing its pid; or a
            # crash left it empty. Take it over after a few seconds.
            empty=$((empty + 1))
            [ $empty -ge 5 ] && rm -rf "$LOCK"
            sleep 1
            continue
        fi
        empty=0
        if ! kill -0 "$holder" 2>/dev/null; then
            echo "e2e.sh: taking over a stale lock (pid $holder is gone)" >&2
            rm -rf "$LOCK"
        elif [ "${WAIT_LOCK:-0}" != 1 ]; then
            echo "e2e.sh: another e2e run (pid $holder, in $(cat "$LOCK/where" 2>/dev/null || echo '?')) is using brew and the app." >&2
            echo "        Wait for it to finish, or pass --wait to queue behind it. (Lock: $LOCK)" >&2
            exit 3
        else
            [ $((waited % 60)) = 0 ] && echo "e2e.sh: waiting for the e2e run pid $holder to finish ($LOCK)" >&2
            sleep 5
            waited=$((waited + 5))
        fi
    done
    echo $$ > "$LOCK/pid"
    echo "$ROOT" > "$LOCK/where"
    trap 'release_lock' EXIT
    trap 'release_lock; exit 130' INT TERM
}
take_lock

# This run's own settings suite (ScriptLaunch.swift accepts only names under
# net.mindtricks.tankard.e2e.), so even a stray parallel launch can't empty it.
SUITE=net.mindtricks.tankard.e2e.$$
delete_suite() {
    defaults delete "$SUITE" >/dev/null 2>&1 || true
    rm -f ~/Library/Preferences/"$SUITE".plist
}
# Also on any exit (a failed check's exit 1, ^C, a kill), not just after the
# last scenario: before 0.8.4 an interrupted run left its suite behind.
trap 'delete_suite; release_lock' EXIT
trap 'delete_suite; release_lock; exit 130' INT TERM

# 0.8.4: the app's own defaults domain. AppKit/SwiftUI write keys there that
# no suite catches (NSWindow Frame main-AppWindow-1, NSStatusItem VisibleCC
# Item-0); a re-signed copy with its own bundle identifier makes that domain
# a throwaway one. The real domain is fingerprinted first and checked at the end.
REAL_DOMAIN=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || echo net.mindtricks.tankard)
REAL_PLIST=~/Library/Preferences/$REAL_DOMAIN.plist
real_fingerprint() { if [ -f "$REAL_PLIST" ]; then /sbin/md5 -q "$REAL_PLIST"; else echo absent; fi; }
real_keys() { defaults export "$REAL_DOMAIN" - 2>/dev/null | plutil -convert json -o - - 2>/dev/null \
    | /usr/bin/python3 -c 'import json,sys; print("\n".join(sorted(json.load(sys.stdin))))' 2>/dev/null; }
REAL_MD5=$(real_fingerprint)
REAL_KEYS=$(real_keys)
# Another Tankard (yours) may write its own domain meanwhile: then the
# check can't tell, and says so.
OTHER_TANKARD=$(pgrep -x Tankard | tr '\n' ' ')
COPY_DIR= COPY_ID=
delete_copy() {
    [ -n "$COPY_ID" ] || return 0
    defaults delete "$COPY_ID" >/dev/null 2>&1 || true
    rm -f ~/Library/Preferences/"$COPY_ID".plist
    rm -rf ~/Library/"Saved Application State"/"$COPY_ID".savedState
    [ -d "$COPY_DIR/Tankard.app" ] && /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$COPY_DIR/Tankard.app" >/dev/null 2>&1
    rm -rf "$COPY_DIR"
}
# The autoreview scenario changes a brew.env and wraps brew (below). Both are
# put back on every way out (the EXIT and INT/TERM traps call
# autoreview_restore), and only what this run changed is touched.
AR_FILE="" AR_HAD_FILE=0 AR_SHIM=""
autoreview_unshim() {
    [ -n "$AR_SHIM" ] || return 0
    [ ! -e "$AR_SHIM.real" ] || mv -f "$AR_SHIM.real" "$AR_SHIM" || { echo "    brew is still at $AR_SHIM.real: move it back to $AR_SHIM" >&2; return 1; }
    AR_SHIM=""
}
autoreview_restore() {
    autoreview_unshim
    [ -n "$AR_FILE" ] || return 0
    if [ "$AR_HAD_FILE" = 1 ]; then
        mv -f "$AR_FILE.e2e-backup" "$AR_FILE" || { echo "    your brew.env is still at $AR_FILE.e2e-backup" >&2; return 1; }
    else rm -f "$AR_FILE"; fi
    AR_FILE=""
}
# autoreview_set_env FILE LINES: FILE is replaced by LINES, its old text kept.
# Refuses a link, or a backup an earlier run left (it may be the only copy).
autoreview_set_env() {
    [ ! -L "$1" ] || { echo "    $1 is a link" >&2; return 1; }
    [ ! -e "$1.e2e-backup" ] && [ ! -L "$1.e2e-backup" ] || { echo "    $1.e2e-backup is already there" >&2; return 1; }
    mkdir -p "$(dirname "$1")" || return 1
    AR_HAD_FILE=0
    if [ -e "$1" ]; then
        { cp -p "$1" "$1.e2e-backup" && cmp -s "$1" "$1.e2e-backup"; } || { rm -f "$1.e2e-backup"; echo "    can't back up $1" >&2; return 1; }
        AR_HAD_FILE=1
    fi
    AR_FILE=$1
    printf '%b\n' "$2" > "$1"
}
# autoreview_shim_brew BREW: the wrapper (on stdin, never through a pipe: a
# subshell would forget AR_SHIM) takes BREW's place.
autoreview_shim_brew() {
    [ ! -e "$1.real" ] && [ ! -L "$1.real" ] || { echo "    $1.real is already there" >&2; return 1; }
    cat > "$1.shim" && chmod +x "$1.shim" || { rm -f "$1.shim"; return 1; }
    AR_SHIM=$1
    mv "$1" "$1.real" && mv "$1.shim" "$1" && return 0
    rm -f "$1.shim"
    return 1
}
trap 'autoreview_restore; delete_suite; delete_copy; release_lock' EXIT
trap 'autoreview_restore; delete_suite; delete_copy; release_lock; exit 130' INT TERM
ORIG_BIN=$BIN
if [ "${REAL_ID:-0}" != 1 ]; then
    COPY_DIR=$(mktemp -d -t tankard-e2e-app) && [ -d "$COPY_DIR" ] || { echo "e2e.sh: mktemp -d failed" >&2; exit 1; }
    COPY_ID=net.mindtricks.tankard.e2e.app.$$
    ditto "$APP" "$COPY_DIR/Tankard.app" \
        && /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $COPY_ID" "$COPY_DIR/Tankard.app/Contents/Info.plist" \
        && codesign --force --deep --sign - "$COPY_DIR/Tankard.app" 2>/dev/null \
        || { echo "e2e.sh: could not make the re-signed copy of $APP in $COPY_DIR" >&2; exit 1; }
    BIN=$COPY_DIR/Tankard.app/Contents/MacOS/Tankard
    echo "e2e.sh: running a copy with its own defaults domain ($COPY_ID); --real-id runs $APP as is"
fi

BREW=$(command -v brew || true)
[ -n "$BREW" ] || { echo "e2e.sh: no brew on PATH" >&2; exit 1; }
# The shell's own brew calls: never update, never clean up, never autoremove.
qbrew() { HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_AUTOREMOVE=1 HOMEBREW_NO_ENV_HINTS=1 "$BREW" "$@"; }

RESULTS=()
record() { RESULTS+=("$1"); echo "==> $1"; }

fresh_state() { # scenario
    delete_suite
    # An earlier run's folder is moved aside, not deleted: someone may have
    # kept notes or screenshots in it.
    if [ -e "${OUT:?}/$1" ]; then
        local old
        old="$OUT/$1.earlier-$(date +%Y%m%d-%H%M%S)-$$"
        [ ! -e "$old" ] && mv "$OUT/$1" "$old" || { record "$1: FAIL (cannot move $OUT/$1 aside)"; return 1; }
    fi
    # Fail closed: without the state dir the app cannot run; say so, and let the
    # scenario stop (callers: `fresh_state x || return`) instead of going on to record a pass.
    mkdir -p "$OUT/$1/state" || { record "$1: FAIL (cannot create $OUT/$1/state; is the output dir writable?)"; return 1; }
}

# run_phase SCENARIO PHASE [VAR=value...] <<'STEPS'
run_phase() {
    local sc=$1 ph=$2
    shift 2
    local dir="$OUT/$sc/$ph"
    mkdir -p "$dir" || { record "$sc/$ph: FAIL (cannot create $dir)"; return 1; }
    cat > "$dir/steps.txt" || { record "$sc/$ph: FAIL (cannot write $dir/steps.txt)"; return 1; }
    if pgrep -f "^$BIN" >/dev/null || pgrep -f "^$ORIG_BIN" >/dev/null; then
        record "$sc/$ph: FAIL (another $APP is running; quit it first)"
        return 1
    fi
    env "$@" TANKARD_E2E=1 TANKARD_E2E_SUITE="$SUITE" TANKARD_SCRIPT="$dir/steps.txt" TANKARD_SCRIPT_OUT="$dir" \
        TANKARD_E2E_STATE="$OUT/$sc/state" "$BIN" -ApplePersistenceIgnoreState YES >"$dir/app.log" 2>&1 &
    local pid=$! waited=0
    while kill -0 "$pid" 2>/dev/null && [ $waited -lt "$PHASE_TIMEOUT" ]; do
        # WATCH_RE: note this app's own matching descendants (security's
        # leftover check after quit looks only at these pids).
        [ -n "${WATCH_RE:-}" ] && descendants_matching "$pid" "$WATCH_RE" >> "$dir/watched-procs.txt"
        sleep 1; waited=$((waited + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null; sleep 2; kill -9 "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        record "$sc/$ph: FAIL (timed out after ${PHASE_TIMEOUT}s; see $dir/app.log)"
        return 1
    fi
    wait "$pid"
    local code=$?
    local line
    line=$(grep -h "^e2e: script" "$dir/app.log" | tail -1 | sed 's/^e2e: script [^:]*: //')
    # Fail closed: exit 0 alone is not a pass. The app prints its completion line
    # ("e2e: script <name>: N passed, 0 failed, M skipped", ScriptRunner.swift) as the last thing
    # the script does; an early normal exit or a run that never reached the steps has none.
    local done_re='^[0-9]+ passed, 0 failed, [0-9]+ skipped$'
    if [ $code = 0 ] && [[ $line =~ $done_re ]]; then
        record "$sc/$ph: PASS ($line)"
    elif [ $code = 0 ]; then
        record "$sc/$ph: FAIL (exit 0 but no completion line with '0 failed': ${line:-no summary}; see $dir/app.log)"
        return 1
    else
        record "$sc/$ph: FAIL (exit $code; ${line:-no summary}; see $dir/app.log)"
        grep -h "FAIL" "$dir/app.log" | head -5 | sed 's/^/      /'
        return 1
    fi
}

need_absent() { # kind name
    if qbrew list "--$1" "$2" >/dev/null 2>&1; then
        echo "    $2 is already installed: skipping (the scenario would uninstall it)" >&2
        return 1
    fi
}

autoremove_clean() {
    local would
    would=$(qbrew autoremove --dry-run 2>&1 | grep -v '^$' || true)
    if [ -n "$would" ]; then
        echo "    brew autoremove --dry-run already lists something; an uninstall would remove it:" >&2
        echo "$would" | sed 's/^/      /' >&2
        return 1
    fi
}

VULNS_RE='brew(\.rb)?[^|]* vulns'
vulns_procs() { ps -axww -o pid=,command= | grep -E "$VULNS_RE" | grep -v grep || true; }

# "pid command" of ROOT's descendants whose command matches the ERE.
descendants_matching() { # root regex
    ps -axww -o pid=,ppid=,command= | awk -v root="$1" -v re="$2" '
        { pid = $1; par[pid] = $2; $1 = ""; $2 = ""; sub(/^ +/, ""); cmd[pid] = $0 }
        END {
            for (p in par) {
                q = par[p]; n = 0
                while (q != root && (q in par) && q > 1 && n < 64) { q = par[q]; n++ }
                if (q == root && cmd[p] ~ re && cmd[p] !~ /awk -v root/) print p, cmd[p]
            }
        }'
}

# Of the pids noted in FILE, those still running a matching command.
still_running() { # file regex
    [ -f "$1" ] || return 0
    local p
    for p in $(cut -d' ' -f1 "$1" | sort -u); do
        ps -p "$p" -o pid=,command= 2>/dev/null | grep -E "$2" || true
    done
}

# MARK: scenarios

scenario_welcome() {
    fresh_state welcome || return
    run_phase welcome 1-no-brew TANKARD_BREW=/nonexistent/tankard-e2e/bin/brew <<'STEPS'
expect-welcome
check-again
expect-welcome
STEPS
    run_phase welcome 2-first-launch <<'STEPS'
expect-fresh
expect-ready
refresh manual
expect no-error
discover hello formulae
tab installed
STEPS
}

scenario_formula() {
    need_absent formula hello || { record "formula: SKIP (hello already installed)"; return; }
    autoremove_clean || { record "formula: SKIP (autoremove would remove something)"; return; }
    fresh_state formula || return
    run_phase formula 1-hello <<'STEPS'
expect-ready
set keepPreviousVersion on
install formula hello
expect installed hello
pin hello
expect pinned hello
unpin hello
expect not-pinned hello
always uninstall formula hello
expect not-installed hello
STEPS
    qbrew list --formula hello >/dev/null 2>&1 && { echo "    cleanup: hello still installed, removing" >&2; qbrew uninstall --formula hello; }
}

scenario_pinned() {
    need_absent formula hello || { record "pinned: SKIP (hello already installed)"; return; }
    autoremove_clean || { record "pinned: SKIP (autoremove would remove something)"; return; }
    fresh_state pinned || return
    run_phase pinned 1-hello <<'STEPS'
expect-ready
set keepPreviousVersion on
install formula hello
pin hello
expect pinned hello
uninstall-blocked formula hello pinned
expect installed hello
expect pinned hello
unpin-uninstall formula hello
expect not-installed hello
always expect no-error
STEPS
    if qbrew list --formula hello >/dev/null 2>&1; then
        echo "    cleanup: hello still installed, unpinning and removing" >&2
        qbrew unpin hello >/dev/null 2>&1; qbrew uninstall --formula hello
    fi
}

scenario_orphans() {
    local f=luarocks d=lua
    need_absent formula $f || { record "orphans: SKIP ($f already installed)"; return; }
    need_absent formula $d || { record "orphans: SKIP ($d already installed: it wouldn't be an unneeded dependency)"; return; }
    autoremove_clean || { record "orphans: SKIP (autoremove would remove something)"; return; }
    fresh_state orphans || return
    run_phase orphans 1-remove-deps <<STEPS
expect-ready
set keepPreviousVersion on
install formula $f
expect installed $d
uninstall formula $f deps on $d
expect not-installed $f
expect not-installed $d
STEPS
    run_phase orphans 2-keep-deps <<STEPS
expect-ready cached
refresh
install formula $f
uninstall formula $f deps off $d
expect not-installed $f
expect installed $d
STEPS
    # Cross-check: what brew itself would now autoremove is exactly what
    # the sheet listed.
    local would
    would=$(qbrew autoremove --dry-run 2>/dev/null | grep -v '^==>' | tr -s ' \n' '\n' | grep -v '^$' | sort | tr '\n' ' ')
    if [ "$would" = "$d " ]; then record "orphans/autoremove-dry-run: PASS (brew would remove: $would)"
    else record "orphans/autoremove-dry-run: FAIL (brew would remove: '${would}', the sheet listed: $d)"; fi
    run_phase orphans 3-cleanup <<STEPS
expect-ready cached
refresh
uninstall formula $d
expect not-installed $d
STEPS
    for x in $f $d; do
        qbrew list --formula $x >/dev/null 2>&1 && { echo "    cleanup: $x still installed, removing" >&2; qbrew uninstall --formula $x; }
    done
}

# 0.9.15: the Uninstall confirmation. NOT in `all`: it writes a
# brew.env (backed up and put back) and, for the refusal, swaps a wrapper in for
# brew in the prefix's bin; so it runs only when E2E_AUTOREVIEW_OK=1 is set, meant
# for a throwaway VM. Every Uninstall asks `brew uninstall --dry-run` (Tankard's
# env) and shows the sheet when brew lists anything beyond the selection.
#   E2E_AUTOREVIEW_ENV   the brew.env lines (default HOMEBREW_NO_AUTOREMOVE=0, which
#                        turns autoremove on over Tankard's HOMEBREW_NO_AUTOREMOVE=1)
#   E2E_AUTOREVIEW_FILE  user (default, ~/.homebrew/brew.env) or prefix (<prefix>/etc/homebrew/brew.env)
#   E2E_AUTOREVIEW_MODE  sheet (default: the list shows lua, Cancel/refusal/confirm) or
#                        none (the lines leave autoremove off: no sheet; the step is `deps off`, since Tankard's own
#                        'Also remove these' dependency step would remove lua too; only luarocks goes)
scenario_autoreview() {
    local f=luarocks d=lua dir="$OUT/autoreview"
    [ "${E2E_AUTOREVIEW_OK:-0}" = 1 ] || { record "autoreview: SKIP (E2E_AUTOREVIEW_OK=1 not set: it rewrites a brew.env and wraps brew; use a VM)"; return; }
    need_absent formula $f || { record "autoreview: SKIP ($f already installed)"; return; }
    need_absent formula $d || { record "autoreview: SKIP ($d already installed)"; return; }
    autoremove_clean || { record "autoreview: SKIP (autoremove would remove something)"; return; }
    fresh_state autoreview || return
    local cellar; cellar="$(qbrew --prefix)/Cellar"
    local mode=${E2E_AUTOREVIEW_MODE:-sheet} lines=${E2E_AUTOREVIEW_ENV:-HOMEBREW_NO_AUTOREMOVE=0}
    case "${E2E_AUTOREVIEW_FILE:-user}" in
        prefix) AR_FILE="$(qbrew --prefix)/etc/homebrew/brew.env" ;;
        *) AR_FILE="$HOME/.homebrew/brew.env" ;;
    esac
    local env_file=$AR_FILE other
    AR_FILE=""   # nothing to put back yet
    # brew reads the system, prefix and user files: a line in another one could decide instead.
    for other in /etc/homebrew/brew.env "$(qbrew --prefix)/etc/homebrew/brew.env" "$HOME/.homebrew/brew.env"; do
        [ "$other" = "$env_file" ] || ! grep -qs HOMEBREW_NO_AUTOREMOVE "$other" \
            || { record "autoreview: SKIP ($other has a HOMEBREW_NO_AUTOREMOVE line too)"; return; }
    done
    qbrew install "$f" > "$dir/install.log" 2>&1 || { record "autoreview: FAIL (brew install $f; see $dir/install.log)"; return; }
    LC_ALL=C ls "$cellar" > "$dir/cellar-before.txt"
    autoreview_set_env "$env_file" "$lines" || { record "autoreview: FAIL (can't set up $env_file)"; autoreview_restore; return; }
    { echo "file: $AR_FILE   mode: $mode"; cat "$AR_FILE"; } > "$dir/brew-env-used.txt"
    # What brew itself says the uninstall would also remove (Tankard's env: HOMEBREW_NO_AUTOREMOVE=1 first).
    qbrew uninstall --dry-run --formula "$f" > "$dir/brew-dry-run.txt" 2>&1
    local dry=$?
    if [ "$dry" != 0 ] || ! grep -q "^Would uninstall .*$f" "$dir/brew-dry-run.txt"; then
        record "autoreview: FAIL (brew's dry run exited $dry or does not name $f; see $dir/brew-dry-run.txt)"
        autoreview_restore; return
    fi
    echo "    brew.env ($AR_FILE, mode $mode):"; sed 's/^/      /' "$AR_FILE"
    echo "    brew's own dry run:"; sed 's/^/      /' "$dir/brew-dry-run.txt"
    if [ "$mode" = none ]; then
        if grep -q "Would autoremove" "$dir/brew-dry-run.txt"; then record "autoreview/none-dry-run: FAIL (brew lists an autoremove set although this brew.env leaves it off; see $dir/brew-dry-run.txt)"
        else record "autoreview/none-dry-run: PASS (brew lists no autoremove set)"; fi
        run_phase autoreview 1-uninstall-no-sheet <<STEPS
expect-ready
uninstall formula $f deps off
expect not-installed $f
expect installed $d
STEPS
        LC_ALL=C ls "$cellar" > "$dir/cellar-after-confirm.txt"
        echo $f > "$dir/expected-removed.txt"
        LC_ALL=C comm -23 "$dir/cellar-before.txt" "$dir/cellar-after-confirm.txt" | LC_ALL=C sort > "$dir/actually-removed.txt"
        if cmp -s "$dir/expected-removed.txt" "$dir/actually-removed.txt"; then record "autoreview/none-cellar: PASS (removed exactly: $(tr '\n' ' ' < "$dir/actually-removed.txt"))"
        else record "autoreview/none-cellar: FAIL (expected: $f; removed: $(tr '\n' ' ' < "$dir/actually-removed.txt"))"; fi
        autoreview_restore
        for x in $f $d; do
            qbrew list --formula $x >/dev/null 2>&1 && { echo "    cleanup: $x still installed, removing" >&2; qbrew uninstall --formula $x; }
        done
        return
    fi
    # (a) the list in the sheet, (b) Cancel removes nothing
    run_phase autoreview 1-list-and-cancel <<STEPS
expect-ready
uninstall-review formula $f $d
uninstall-review-cancel
expect installed $f
STEPS
    LC_ALL=C ls "$cellar" > "$dir/cellar-after-cancel.txt"
    if diff "$dir/cellar-before.txt" "$dir/cellar-after-cancel.txt" > "$dir/cellar-cancel.diff"; then record "autoreview/cancel-cellar: PASS (Cellar unchanged)"
    else record "autoreview/cancel-cellar: FAIL (Cellar changed; see $dir/cellar-cancel.diff)"; fi
    # (d) a dry run that can't be read: a wrapper answers `uninstall --dry-run` with text that is no list.
    local bindir; bindir=$(dirname "$BREW")
    autoreview_shim_brew "$bindir/brew" <<'SHIM' || { record "autoreview: FAIL (cannot put the wrapper in for brew)"; autoreview_restore; return; }
#!/bin/bash
if [ "$1" = uninstall ]; then for a in "$@"; do [ "$a" = --dry-run ] && { echo "this brew does not print what it would remove"; exit 0; }; done; fi
exec "$(dirname "$0")/brew.real" "$@"
SHIM
    run_phase autoreview 2-unreadable-list <<STEPS
expect-ready cached
refresh
uninstall-review-refused formula $f
expect installed $f
STEPS
    autoreview_unshim || { record "autoreview: FAIL (cannot put brew back)"; return; }
    LC_ALL=C ls "$cellar" > "$dir/cellar-after-refusal.txt"
    if diff "$dir/cellar-before.txt" "$dir/cellar-after-refusal.txt" > "$dir/cellar-refusal.diff"; then record "autoreview/refusal-cellar: PASS (Cellar unchanged)"
    else record "autoreview/refusal-cellar: FAIL (Cellar changed; see $dir/cellar-refusal.diff)"; fi
    # (c) confirming removes exactly the listed set (plus the package itself)
    run_phase autoreview 3-confirm <<STEPS
expect-ready cached
refresh
uninstall-review formula $f $d
uninstall-review-confirm
expect not-installed $f
expect not-installed $d
STEPS
    LC_ALL=C ls "$cellar" > "$dir/cellar-after-confirm.txt"
    { echo $f; cat "$dir/3-confirm/uninstall-review.txt" 2>/dev/null; } | grep -v '^$' | LC_ALL=C sort > "$dir/expected-removed.txt"
    LC_ALL=C comm -23 "$dir/cellar-before.txt" "$dir/cellar-after-confirm.txt" | LC_ALL=C sort > "$dir/actually-removed.txt"
    LC_ALL=C comm -13 "$dir/cellar-before.txt" "$dir/cellar-after-confirm.txt" > "$dir/newly-added.txt"
    local want got
    want=$(tr '\n' ' ' < "$dir/expected-removed.txt")
    got=$(tr '\n' ' ' < "$dir/actually-removed.txt")
    if cmp -s "$dir/expected-removed.txt" "$dir/actually-removed.txt" && [ ! -s "$dir/newly-added.txt" ]; then
        record "autoreview/confirm-cellar: PASS (removed exactly: $got)"
    else record "autoreview/confirm-cellar: FAIL (expected: $want; removed: $got; see $dir)"; fi
    autoreview_restore
    for x in $f $d; do
        qbrew list --formula $x >/dev/null 2>&1 && { echo "    cleanup: $x still installed, removing" >&2; qbrew uninstall --formula $x; }
    done
}

# 0.9.15: the Uninstall alert on a Homebrew older than 7.0.13 (no
# `uninstall --dry-run`). Not in `all`; E2E_OLDBREW_OK=1 and a brew < 7.0.13 (else SKIP).
# Whether brew is old is asked of brew itself (its uninstall --help), not worked out from the
# version: a git checkout between two releases can have the option already.
# It uninstalls nothing: the app asks `brew uninstall --dry-run`, brew answers "invalid option",
# the alert offers Update Homebrew (not clicked), and the Cellar is the same before and after.
# HOMEBREW_NO_AUTO_UPDATE=1 keeps brew from updating itself; the brew version is recorded twice.
cellar_versions() { ( cd "$1" && LC_ALL=C ls -d ./*/* ); }   # name/version, one a line
scenario_oldbrew() {
    local f=${E2E_OLDBREW_FORMULA:-jq} dir="$OUT/oldbrew"
    [ "${E2E_OLDBREW_OK:-0}" = 1 ] || { record "oldbrew: SKIP (E2E_OLDBREW_OK=1 not set)"; return; }
    local v0; v0=$(HOMEBREW_NO_AUTO_UPDATE=1 "$BREW" --version | head -1); v0=${v0#Homebrew }
    local usage; usage=$(qbrew uninstall --help 2>/dev/null)
    grep -q -- --force <<<"$usage" || { record "oldbrew: SKIP (can't read brew uninstall --help)"; return; }
    ! grep -q -- --dry-run <<<"$usage" || { record "oldbrew: SKIP (brew $v0 has uninstall --dry-run)"; return; }
    qbrew list --formula "$f" >/dev/null 2>&1 || { record "oldbrew: SKIP ($f is not installed)"; return; }
    fresh_state oldbrew || return
    local cellar; cellar="$(qbrew --prefix)/Cellar"
    cellar_versions "$cellar" > "$dir/cellar-before.txt"
    echo "brew $v0" > "$dir/brew-version-before.txt"
    run_phase oldbrew 1-alert HOMEBREW_NO_AUTO_UPDATE=1 <<STEPS
expect-ready
uninstall-old-brew formula $f
STEPS
    cellar_versions "$cellar" > "$dir/cellar-after.txt"
    local v1; v1=$(HOMEBREW_NO_AUTO_UPDATE=1 "$BREW" --version | head -1); v1=${v1#Homebrew }; echo "brew $v1" > "$dir/brew-version-after.txt"
    if [ "$v0" != "$v1" ]; then record "oldbrew/version: FAIL (brew changed from $v0 to $v1 during the run)"; fi
    if diff "$dir/cellar-before.txt" "$dir/cellar-after.txt" > "$dir/cellar.diff"; then record "oldbrew/cellar: PASS (Cellar unchanged, brew $v0 before, $v1 after)"
    else record "oldbrew/cellar: FAIL (the Cellar changed; see $dir/cellar.diff)"; fi
}

scenario_cask() {
    local c=font-press-start-2p
    need_absent cask $c || { record "cask: SKIP ($c already installed)"; return; }
    autoremove_clean || { record "cask: SKIP (autoremove would remove something)"; return; }
    fresh_state cask || return
    run_phase cask 1-font <<STEPS
expect-ready
set keepPreviousVersion on
install cask $c
expect installed $c
always uninstall cask $c
expect not-installed $c
STEPS
    qbrew list --cask $c >/dev/null 2>&1 && { echo "    cleanup: $c still installed, removing" >&2; qbrew uninstall --cask $c; }
}

scenario_progress() {
    local c=font-inter
    need_absent cask $c || { record "progress: SKIP ($c already installed)"; return; }
    autoremove_clean || { record "progress: SKIP (autoremove would remove something)"; return; }
    # Only this cask's own cached download (brew --cache names it), so the
    # install has something to download. Nothing else in the cache is touched.
    local cached
    cached=$(qbrew --cache --cask $c 2>/dev/null)
    case "$cached" in
        */downloads/*) rm -f "$cached" "$cached.incomplete" ;;
    esac
    fresh_state progress || return
    local conf="$OUT/progress/config"
    # brew.env is read as is (no quotes), and curl's --config wants an absolute path.
    { mkdir -p "$conf/homebrew" && conf=$(cd "$conf" && pwd) \
        && echo 'limit-rate = "5M"' > "$conf/curlrc" \
        && echo "HOMEBREW_CURLRC=$conf/curlrc" > "$conf/homebrew/brew.env"; } \
        || { record "progress: FAIL (cannot write $conf)"; return; }
    run_phase progress 1-download XDG_CONFIG_HOME="$conf" <<STEPS
expect-ready
set keepPreviousVersion on
watch-downloads on
install cask $c
expect installed $c
watch-downloads off
always uninstall cask $c
expect not-installed $c
STEPS
    qbrew list --cask $c >/dev/null 2>&1 && { echo "    cleanup: $c still installed, removing" >&2; qbrew uninstall --cask $c; }
}

scenario_security() {
    fresh_state security || return
    local before
    before=$(vulns_procs)
    [ -n "$before" ] && echo "    note: brew vulns already running before the test (not ours, not counted): $before" >&2
    WATCH_RE=$VULNS_RE run_phase security 1-scan <<'STEPS'
expect-ready
scan-vulns
expect no-process " vulns --json"
set scanVulnerabilitiesOnRefresh on
refresh
sleep 2
snapshot scan-on-refresh
scan-vulns
expect no-process " vulns --json"
STEPS
    sleep 3
    # Only the scans this run's app started (seen under its pid while it
    # ran): another run's or the user's own `brew vulns` isn't ours.
    local f="$OUT/security/1-scan/watched-procs.txt" after seen=0 others
    [ -f "$f" ] && seen=$(cut -d' ' -f1 "$f" | sort -u | wc -l | tr -d ' ')
    after=$(still_running "$f" "$VULNS_RE")
    if [ -n "$after" ]; then record "security/after-quit: FAIL (the app's brew vulns still running: $after)"
    elif [ "$seen" = 0 ]; then record "security/after-quit: FAIL (no brew vulns process seen under the app: did the scans run?)"
    else record "security/after-quit: PASS (none of the app's $seen brew vulns processes left)"; fi
    others=$(vulns_procs)
    [ -n "$others" ] && echo "    note: other brew vulns processes on this Mac (not this run's): $others" >&2
}

scenario_settings() {
    fresh_state settings || return
    local s names=(keepPreviousVersion scanVulnerabilitiesOnRefresh includeSelfUpdatingApps dontQuitAppsDuringUpgrade notifyNewVulnerabilities notifyNewUpgrades appManagementExplained)
    # Not `{ ...; } | run_phase`: a pipe would run it in a subshell and lose its result.
    local f="$OUT/settings/steps.tmp"
    { echo "expect-fresh"; echo "expect-ready"; for s in "${names[@]}"; do echo "set $s on"; done; echo "set showMenuBarIcon off"; } > "$f" \
        || { record "settings: FAIL (cannot write $f)"; return; }
    run_phase settings 1-on < "$f"
    # The relaunch is inside the status cache's hour: it shows the cache.
    { echo "expect-ready cached"; for s in "${names[@]}"; do echo "expect setting $s on"; echo "set $s off"; done
      echo "expect setting showMenuBarIcon off"; echo "set showMenuBarIcon on"; } > "$f" \
        || { record "settings: FAIL (cannot write $f)"; return; }
    run_phase settings 2-relaunch < "$f"
    rm -f "$f"
}

scenario_restore() {
    local tap=tankard-e2e/probe f=tankard-e2e-probe
    local taps_dir
    taps_dir="$(qbrew --repository)/Library/Taps"
    if [ -e "$taps_dir/tankard-e2e" ]; then record "restore: SKIP ($taps_dir/tankard-e2e exists)"; return; fi
    need_absent formula $f || { record "restore: SKIP ($f installed)"; return; }
    autoremove_clean || { record "restore: SKIP (autoremove would remove something)"; return; }
    fresh_state restore || return
    local work="$OUT/restore/work"
    mkdir -p "$work/src" "$work/tap/Formula"
    # Two tarballs of a one-line script, and a tap (a local git repo) with
    # the formula at 1.0.
    for v in 1.0 1.1; do
        mkdir -p "$work/src/$f-$v"
        printf '#!/bin/sh\necho "tankard e2e probe %s"\n' "$v" > "$work/src/$f-$v/$f"
        chmod +x "$work/src/$f-$v/$f"
        tar -C "$work/src" -czf "$work/$f-$v.tar.gz" "$f-$v"
    done
    formula() { # version
        cat <<RUBY
class TankardE2eProbe < Formula
  desc "Throwaway formula for Tankard's e2e tests"
  homepage "https://github.com/d4rkwyng/tankard"
  url "file://$work/$f-$1.tar.gz"
  sha256 "$(shasum -a 256 "$work/$f-$1.tar.gz" | cut -d' ' -f1)"
  license "MIT"

  def install
    bin.install "$f"
  end

  def caveats
    "Tankard e2e probe $1: nothing to do."
  end

  test do
    system bin/"$f"
  end
end
RUBY
    }
    formula 1.0 > "$work/tap/Formula/$f.rb"
    git -C "$work/tap" init -q -b main && git -C "$work/tap" add -A \
        && git -C "$work/tap" -c user.name=e2e -c user.email=e2e@localhost commit -qm "probe 1.0"

    run_phase restore 1-tap <<STEPS
expect-ready
set keepPreviousVersion on
tap-add $tap file://$work/tap
expect tap $tap
expect tap-trusted $tap off
tap-trust $tap on
tap-trust $tap off
tap-trust $tap on
STEPS
    local ok=$?
    if [ $ok = 0 ]; then
        # The 1.0 install isn't something Discover can do here (formulae.brew.sh
        # lists only official taps), so it is set up from the shell; then the
        # tap moves to 1.1, as a `brew update` would bring it.
        if qbrew install "$tap/$f" >"$OUT/restore/install-1.0.log" 2>&1; then
            formula 1.1 > "$taps_dir/tankard-e2e/homebrew-probe/Formula/$f.rb"
            git -C "$taps_dir/tankard-e2e/homebrew-probe" -c user.name=e2e -c user.email=e2e@localhost commit -qam "probe 1.1"
            # The shell install changed brew after the cache was written, so
            # 0.8.6's change detection re-reads brew at launch (no cache);
            # refresh anyway so the step doesn't depend on that.
            run_phase restore 2-upgrade-rollback <<STEPS
expect-ready
refresh
expect installed $f 1.0
save-restore-point
upgrade $f
notes $f
expect installed $f 1.1
expect kegs $f 2
restore latest rollback $f
expect installed $f 1.0
expect kegs $f 1
expect pinned $f
unpin $f
expect not-pinned $f
pin $f
expect pinned $f
unpin $f
always uninstall formula $f
always tap-trust $tap off
always tap-remove $tap
expect no-tap $tap
STEPS
        else
            record "restore/setup: FAIL (brew install $tap/$f; see $OUT/restore/install-1.0.log)"
        fi
    fi
    # Leave nothing behind, whatever happened.
    qbrew list --formula "$f" >/dev/null 2>&1 && { echo "    cleanup: removing $f" >&2; qbrew uninstall --force --formula "$f"; }
    # Untrust first: brew keeps a trust entry after untap, and `untrust --tap`
    # needs the tap to exist.
    [ -e "$taps_dir/tankard-e2e/homebrew-probe" ] && qbrew untrust --tap "$tap" >/dev/null 2>&1
    [ -e "$taps_dir/tankard-e2e/homebrew-probe" ] && { echo "    cleanup: untapping $tap" >&2; qbrew untap "$tap"; }
    grep -q "tankard-e2e" ~/.homebrew/trust.json 2>/dev/null && echo "    note: ~/.homebrew/trust.json still names tankard-e2e" >&2
}

scenario_adopt() {
    local c=anybar app=/Applications/AnyBar.app
    need_absent cask $c || { record "adopt: SKIP ($c already installed)"; return; }
    if [ -e "$app" ]; then record "adopt: SKIP ($app exists and isn't ours)"; return; fi
    autoremove_clean || { record "adopt: SKIP (autoremove would remove something)"; return; }
    fresh_state adopt || return
    local work="$OUT/adopt/work" url sha
    mkdir -p "$work"
    read -r url sha < <(qbrew info --cask --json=v2 $c | python3 -c 'import json,sys; k=json.load(sys.stdin)["casks"][0]; print(k["url"], k["sha256"])')
    if ! curl -fsSL -o "$work/anybar.zip" "$url" || [ "$(shasum -a 256 "$work/anybar.zip" | cut -d' ' -f1)" != "$sha" ]; then
        record "adopt/setup: FAIL (download of $url failed or sha256 isn't the cask's $sha)"
        return
    fi
    ditto -x -k "$work/anybar.zip" "$work/unzipped" && ditto "$work/unzipped/AnyBar.app" "$app" \
        || { record "adopt/setup: FAIL (couldn't place $app)"; return; }
    run_phase adopt 1-adopt <<STEPS
expect-ready
set keepPreviousVersion on
adopt-scan
adopt $app app
expect installed $c
self-update $c homebrew
self-update $c app
expect-app present $app
always uninstall cask $c
expect not-installed $c
expect-app absent $app
STEPS
    # Leave nothing behind: the cask if still installed, else our own copy
    # of the app (moved to the Trash, never deleted outright).
    if qbrew list --cask $c >/dev/null 2>&1; then echo "    cleanup: uninstalling $c" >&2; qbrew uninstall --cask $c
    elif [ -e "$app" ]; then echo "    cleanup: moving our $app to the Trash" >&2; mv "$app" ~/.Trash/AnyBar-e2e-$$.app; fi
}

# The throttled background `brew update` (0.8), on the real brew. The
# interval is seconds here (the run's suite: e2eBackgroundUpdateInterval),
# never brew's FETCH_HEAD: the shell only reads its mtime.
scenario_prefetch() {
    local tap=tankard-e2e-pfetch/probe taps_dir c
    taps_dir="$(qbrew --repository)/Library/Taps"
    if [ -e "$taps_dir/tankard-e2e-pfetch" ]; then record "prefetch: SKIP ($taps_dir/tankard-e2e-pfetch exists)"; return; fi
    for c in tankard-e2e-pfetch-a tankard-e2e-pfetch-b; do
        need_absent cask $c || { record "prefetch: SKIP ($c installed)"; return; }
    done
    fresh_state prefetch || return
    local work="$OUT/prefetch/work" port pid
    mkdir -p "$work/www" "$work/tap/Casks" "$work/bin" "$work/installed"
    # A file server that sends ~3 MB/s per download (Content-Length, HEAD,
    # 404 for anything else), so brew's downloads take a visible while.
    cat > "$work/bin/serve.py" <<'PY'
import http.server, os, sys, time
root, rate = sys.argv[2], float(sys.argv[3])
class H(http.server.BaseHTTPRequestHandler):
    def head(self):
        p = os.path.join(root, os.path.basename(self.path))
        if not os.path.isfile(p):
            self.send_error(404); return None
        self.send_response(200)
        self.send_header("Content-Length", str(os.path.getsize(p)))
        self.send_header("Content-Type", "application/zip")
        self.end_headers()
        return p
    def do_HEAD(self): self.head()
    def do_GET(self):
        p = self.head()
        if not p: return
        with open(p, "rb") as f:
            while chunk := f.read(65536):
                self.wfile.write(chunk); time.sleep(len(chunk) / rate)
    def log_message(self, *a): pass
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(s.server_address[1]))
s.serve_forever()
PY
    python3 -I "$work/bin/serve.py" "$work/port" "$work/www" 3000000 >"$work/serve.log" 2>&1 &
    pid=$!
    local waited=0
    while [ ! -s "$work/port" ] && [ $waited -lt 50 ]; do sleep 0.1; waited=$((waited + 1)); done
    port=$(cat "$work/port" 2>/dev/null)
    if [ -z "$port" ]; then kill "$pid" 2>/dev/null; record "prefetch/setup: FAIL (no local HTTP server)"; return; fi
    # Two versions of each cask: a zip of 6 MB of random bytes.
    cask() { # name version
        local z="$work/www/$1-$2.zip"
        if [ ! -f "$z" ]; then
            head -c 6000000 /dev/urandom > "$work/payload.bin"
            (cd "$work" && zip -q "$z" payload.bin)
        fi
        cat <<RUBY
cask "$1" do
  version "$2"
  sha256 "$(shasum -a 256 "$z" | cut -d' ' -f1)"

  url "http://127.0.0.1:$port/$1-$2.zip"
  name "$1"
  desc "Throwaway cask for Tankard's e2e tests"
  homepage "https://github.com/d4rkwyng/tankard"

  artifact "payload.bin", target: "$work/installed/$1.bin"
end
RUBY
    }
    for c in tankard-e2e-pfetch-a tankard-e2e-pfetch-b; do cask $c 1.0 > "$work/tap/Casks/$c.rb"; done
    git -C "$work/tap" init -q -b main && git -C "$work/tap" add -A \
        && git -C "$work/tap" -c user.name=e2e -c user.email=e2e@localhost commit -qm "probes 1.0"
    if qbrew tap "$tap" "file://$work/tap" >"$OUT/prefetch/setup.log" 2>&1 \
        && qbrew trust --tap "$tap" >>"$OUT/prefetch/setup.log" 2>&1 \
        && qbrew install --cask "$tap/tankard-e2e-pfetch-a" "$tap/tankard-e2e-pfetch-b" >>"$OUT/prefetch/setup.log" 2>&1; then
        for c in tankard-e2e-pfetch-a tankard-e2e-pfetch-b; do cask $c 1.1 > "$work/tap/Casks/$c.rb"; done
        git -C "$work/tap" -c user.name=e2e -c user.email=e2e@localhost commit -qam "probes 1.1"
        git -C "$taps_dir/tankard-e2e-pfetch/homebrew-probe" pull -q --ff-only
        run_phase prefetch 1-upgrade <<STEPS
expect-ready
expect installed tankard-e2e-pfetch-a 1.0
expect installed tankard-e2e-pfetch-b 1.0
set keepPreviousVersion on
watch-downloads on
upgrade tankard-e2e-pfetch-a tankard-e2e-pfetch-b
watch-downloads off
expect installed tankard-e2e-pfetch-a 1.1
expect installed tankard-e2e-pfetch-b 1.1
always uninstall cask tankard-e2e-pfetch-a
always uninstall cask tankard-e2e-pfetch-b
expect not-installed tankard-e2e-pfetch-a
expect not-installed tankard-e2e-pfetch-b
STEPS
        # The upgrade log: one fetch, then each upgrade found its file in the cache.
        local ul="$OUT/prefetch/state/upgrade.log"
        if [ -f "$ul" ] && grep -q '^=== .* \$ brew fetch --cask' "$ul"; then
            record "prefetch/log: PASS ($(grep -c '^=== .* \$ brew fetch' "$ul") fetch, $(grep -c '^=== .* brew upgrade' "$ul") upgrades in $ul)"
        else
            record "prefetch/log: FAIL (no brew fetch in $ul)"
        fi
    else
        record "prefetch/setup: FAIL (tap/trust/install of the probes; see $OUT/prefetch/setup.log)"
    fi
    for c in tankard-e2e-pfetch-a tankard-e2e-pfetch-b; do
        qbrew list --cask "$c" >/dev/null 2>&1 && { echo "    cleanup: removing $c" >&2; qbrew uninstall --cask "$tap/$c"; }
    done
    # Only these casks' own downloads ("<sha256>--tankard-e2e-pfetch-a-1.0.zip").
    local dl
    dl="$(qbrew --cache)/downloads"
    find "$dl" -maxdepth 1 -name '*--tankard-e2e-pfetch-[ab]-1.[01].zip*' -delete 2>/dev/null
    [ -e "$taps_dir/tankard-e2e-pfetch/homebrew-probe" ] && qbrew untrust --tap "$tap" >/dev/null 2>&1
    [ -e "$taps_dir/tankard-e2e-pfetch/homebrew-probe" ] && { echo "    cleanup: untapping $tap" >&2; qbrew untap "$tap"; }
    kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
}

scenario_background() {
    local repo fh tap=tankard-e2e/probe f=tankard-e2e-probe taps_dir
    repo=$(qbrew --repository); fh="$repo/.git/FETCH_HEAD"
    taps_dir="$repo/Library/Taps"
    fetched() { stat -f %m "$fh" 2>/dev/null || echo 0; }
    fresh_state background || return
    # 1: due (brew's last fetch is older than the interval): exactly one
    # real `brew update`, and FETCH_HEAD moves. If someone fetched in the
    # last 2 minutes, wait until that is older than the interval.
    local iv=120 age m0 m1 m2 m3
    age=$(( $(date +%s) - $(fetched) ))
    if [ $age -lt $iv ]; then
        echo "    brew fetched ${age}s ago: waiting $((iv - age + 2))s so the update is due" >&2
        sleep $((iv - age + 2))
    fi
    defaults write "$SUITE" e2eBackgroundUpdateInterval -float $iv
    m0=$(fetched)
    run_phase background 1-due TANKARD_E2E_BACKGROUND=1 <<'STEPS'
expect-ready
wait-background-update
expect-background-updates 1 after 8
expect-background-decision not-due
STEPS
    m1=$(fetched)
    if [ "$m1" -gt "$m0" ]; then record "background/fetch-head: PASS (brew update fetched: FETCH_HEAD $(date -r "$m0" +%T) -> $(date -r "$m1" +%T))"
    else record "background/fetch-head: FAIL (FETCH_HEAD didn't move: no real brew update ran)"; fi
    # 2: a second launch inside the interval runs none.
    run_phase background 2-again TANKARD_E2E_BACKGROUND=1 <<'STEPS'
expect-ready cached
expect-background-updates 0 after 15
expect-background-decision not-due
STEPS
    m2=$(fetched)
    if [ "$m2" = "$m1" ]; then record "background/two-launches: PASS (exactly one brew update across both launches)"
    else record "background/two-launches: FAIL (FETCH_HEAD moved again: $(date -r "$m1" +%T) -> $(date -r "$m2" +%T))"; fi
    # 3: HOMEBREW_NO_AUTO_UPDATE=1 set: none, even with the update due.
    defaults write "$SUITE" e2eBackgroundUpdateInterval -float 5
    sleep 6
    run_phase background 3-opted-out TANKARD_E2E_BACKGROUND=1 HOMEBREW_NO_AUTO_UPDATE=1 <<'STEPS'
expect-ready cached
expect-background-decision opted-out
expect-background-updates 0 after 15
STEPS
    m3=$(fetched)
    if [ "$m3" = "$m2" ]; then record "background/opted-out: PASS (HOMEBREW_NO_AUTO_UPDATE=1: FETCH_HEAD untouched)"
    else record "background/opted-out: FAIL (FETCH_HEAD moved with HOMEBREW_NO_AUTO_UPDATE=1)"; fi

    # 4: Upgrade clicked while the update runs: a throwaway local tap's probe
    # 1.0 -> 1.1 (as in restore), the sheet waits for the update.
    if [ -e "$taps_dir/tankard-e2e" ]; then record "background/upgrade: SKIP ($taps_dir/tankard-e2e exists)"; return; fi
    need_absent formula $f || { record "background/upgrade: SKIP ($f installed)"; return; }
    autoremove_clean || { record "background/upgrade: SKIP (autoremove would remove something)"; return; }
    local work="$OUT/background/work"
    mkdir -p "$work/src" "$work/tap/Formula"
    for v in 1.0 1.1; do
        mkdir -p "$work/src/$f-$v"
        printf '#!/bin/sh\necho "tankard e2e probe %s"\n' "$v" > "$work/src/$f-$v/$f"
        chmod +x "$work/src/$f-$v/$f"
        tar -C "$work/src" -czf "$work/$f-$v.tar.gz" "$f-$v"
    done
    probe() { # version
        cat <<RUBY
class TankardE2eProbe < Formula
  desc "Throwaway formula for Tankard's e2e tests"
  homepage "https://github.com/d4rkwyng/tankard"
  url "file://$work/$f-$1.tar.gz"
  sha256 "$(shasum -a 256 "$work/$f-$1.tar.gz" | cut -d' ' -f1)"
  license "MIT"

  def install
    bin.install "$f"
  end
end
RUBY
    }
    probe 1.0 > "$work/tap/Formula/$f.rb"
    git -C "$work/tap" init -q -b main && git -C "$work/tap" add -A \
        && git -C "$work/tap" -c user.name=e2e -c user.email=e2e@localhost commit -qm "probe 1.0"
    if qbrew tap "$tap" "file://$work/tap" >"$OUT/background/setup.log" 2>&1 \
        && qbrew trust --tap "$tap" >>"$OUT/background/setup.log" 2>&1 \
        && qbrew install "$tap/$f" >>"$OUT/background/setup.log" 2>&1; then
        # 1.1 in the tap's origin, pulled into the tap: the update that
        # runs in the phase then finds nothing new there.
        probe 1.1 > "$work/tap/Formula/$f.rb"
        git -C "$work/tap" -c user.name=e2e -c user.email=e2e@localhost commit -qam "probe 1.1"
        git -C "$taps_dir/tankard-e2e/homebrew-probe" pull -q --ff-only
        # The shell install changed brew after the cache was written, so
        # the launch reads brew live (0.8.6 change detection, no cache); the
        # second update is the one clicked into.
        # The step then checks that no update is running. With phase 3's 5 s
        # a third one can start as soon as the upgrade ends and fail that
        # check. 40 s after a 45 s wait: the first is due at launch, the
        # second 40 s later, and no third before the check.
        defaults write "$SUITE" e2eBackgroundUpdateInterval -float 40
        sleep 45
        run_phase background 4-upgrade-during-update TANKARD_E2E_BACKGROUND=1 <<STEPS
expect-ready
wait-background-update
expect installed $f 1.0
upgrade-during-update $f
expect installed $f 1.1
always uninstall formula $f
expect not-installed $f
STEPS
    else
        record "background/setup: FAIL (tap/trust/install of the probe; see $OUT/background/setup.log)"
    fi
    qbrew list --formula "$f" >/dev/null 2>&1 && { echo "    cleanup: removing $f" >&2; qbrew uninstall --force --formula "$f"; }
    [ -e "$taps_dir/tankard-e2e/homebrew-probe" ] && qbrew untrust --tap "$tap" >/dev/null 2>&1
    [ -e "$taps_dir/tankard-e2e/homebrew-probe" ] && { echo "    cleanup: untapping $tap" >&2; qbrew untap "$tap"; }
    grep -q "tankard-e2e" ~/.homebrew/trust.json 2>/dev/null && echo "    note: ~/.homebrew/trust.json still names tankard-e2e" >&2
}

for sc in "${SCENARIOS[@]}"; do
    if declare -f "scenario_$sc" >/dev/null; then
        echo "== $sc"
        "scenario_$sc"
    else
        record "$sc: FAIL (no such scenario; --list)"
    fi
done
delete_suite
delete_copy

# The real domain: byte for byte what it was before the run.
after_md5=$(real_fingerprint)
if [ "$after_md5" = "$REAL_MD5" ]; then
    record "isolation/real-defaults: PASS ($REAL_DOMAIN unchanged, md5 $REAL_MD5)"
elif [ -n "$OTHER_TANKARD" ]; then
    record "isolation/real-defaults: SKIP ($REAL_DOMAIN changed, but another Tankard was running: pid $OTHER_TANKARD)"
else
    record "isolation/real-defaults: FAIL ($REAL_DOMAIN changed: md5 $REAL_MD5 -> $after_md5)"
    diff <(echo "$REAL_KEYS") <(real_keys) | sed 's/^/      keys /'
    echo "      (keys unchanged above means a value changed; restore with defaults import from a backup)"
fi

echo
echo "e2e summary ($OUT):"
printf '  %s\n' "${RESULTS[@]}"
# Fail closed: no results is a failure (nothing ran), and the FAIL test reads
# a here-string, not a pipe: under pipefail, `printf ... | grep -q` is
# status 141 (SIGPIPE to printf) once grep -q exits on an early FAIL line and
# the output is large, and the `&& exit 1` was skipped: a failing run exited 0.
[ "${#RESULTS[@]}" -gt 0 ] || { echo "e2e: no results recorded: nothing ran" >&2; exit 1; }
# The isolation check at the end passes whenever nothing touched the real defaults,
# including when the app never ran, and a scenario that only SKIPs never ran it either. At least one
# scenario result must be a PASS besides the isolation check.
scenario_passes=0
for r in "${RESULTS[@]}"; do case "$r" in isolation/*) ;; *": PASS"*) scenario_passes=$((scenario_passes + 1)) ;; esac; done
[ "$scenario_passes" -gt 0 ] || { echo "e2e: no scenario PASS recorded (only skips and the isolation check): the app never ran" >&2; exit 1; }
if grep -q ": FAIL" <<<"$(printf '%s\n' "${RESULTS[@]}")"; then exit 1; fi
exit 0
