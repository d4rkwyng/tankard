#!/bin/bash
# Real-launch smoke test: builds Tankard.app and launches it the way a user
# does (no TANKARD_DEMO, no TANKARD_SNAPSHOT), then checks it is still
# running after a while and left no new crash report. Run it before every
# release (release.sh does). Needs a logged-in GUI session.
#
#   Scripts/launch-check.sh [--no-build] [--app PATH] [--seconds N] [--runs N] [PATH.app]
#
#   PATH.app      an existing app to check, e.g. the notarized CI artifact
#                 (same as --app PATH; implies --no-build)
#   --no-build    use the existing app (default: build with bundle-app.sh)
#   --app PATH    the app to launch (default: dist/Tankard.app); no build
#   --seconds N   how long it must stay up (default: 15)
#   --runs N      launch it N times in a row (default: 3)
#   --lang L      launch it in language L (-AppleLanguages "(L)"), e.g. de
#   --allow-brew-update
#                 let the app run its background `brew update` (0.8+); by
#                 default the app is launched with HOMEBREW_NO_AUTO_UPDATE=1
#   --log DIR     keep each run's stdout/stderr as DIR/run-N.log, and the
#                 files the run wrote into its check home as DIR/home-N.txt
#   --allow-host  run on a Mac that is neither GitHub Actions nor a VM
#                 (see "Where it runs"); release.sh never passes it
#   --test-hooks  for its own tests only (never in a release run): honour
#                 LAUNCH_CHECK_TEST_PS and LAUNCH_CHECK_TEST_SYSCTL; without
#                 it they are dropped from the environment unused
#
# A run also fails when the app logs AppKit's "reentrant operation in its
# NSTableView delegate" warning (0.8.4: it is to become an assert).
#
# The check home (0.9.7). Each run launches the app with
# CFFIXED_USER_HOME set to a new private folder (mktemp -d, mode 700),
# seeded with copies of the user's Tankard folders: ~/Library/Caches/
# net.mindtricks.tankard (status.json, insights.json, api/), ~/Library/
# Application Support/net.mindtricks.tankard (history, auto-update log,
# restore points, replace backups), ~/Library/Logs/Tankard and AppKit's
# ~/Library/Saved Application State/net.mindtricks.tankard.savedState. So
# the app starts from the user's real state (0.3.0's crash needed a real
# launch), and everything it writes there lands in the copy. The real
# folders are only read (ditto from them): nothing is ever written back,
# restored, renamed or deleted under the real home. The copies are new
# files (ditto: plain copies, or APFS clones), never hard links, so no
# copy shares an inode with a real file. A copied symlink (0.9.7 review 2)
# could lead the app's writes out of the check home, into the real home
# say: every symlink in the check home is removed before the launch (each
# one listed), and a run is not launched while anything in the check home
# still resolves outside it. ditto itself never follows a symlink inside
# the folders it copies (it copies the link); only a real folder that is
# itself a link is read through. The check home is removed after its run,
# and the whole work folder at the end, both only when the path is the one
# mktemp made here.
# HOME stays the user's: the app's Foundation paths (NSHomeDirectory,
# FileManager's Caches and Application Support) follow CFFIXED_USER_HOME,
# HOME does not move them; brew, which the app runs, keeps the user's HOME
# and Homebrew. Crash reports are ReportCrash's, in the real ~/Library/Logs/
# DiagnosticReports, and are matched to the launched pid.
#
# Preferences stay live, by design. cfprefsd ignores both HOME and
# CFFIXED_USER_HOME: verified 2026-12-01 with a probe app on macOS 27.2.1
# (host) and 26.6.2 (VM), whose UserDefaults.standard read and wrote the
# real ~/Library/Preferences domain under either variable, and ignored a
# plist seeded in the temp home. So for its settings the check is a normal
# user launch: it reads the real net.mindtricks.tankard defaults, and what
# the app itself writes there (AppKit's window frame, say) stays, as after
# any launch. The check never writes them itself.
#
# Accepted residual (review 2026-12-01): the link scrub and containment
# check run once, before launch. A same-user process, or the app under test,
# could create a link inside the temp home after that and redirect a write.
# Out of scope: the app is trusted, and the check only runs in CI or a VM.
#
# Where it runs (0.9.7). It launches the real app with live preferences and
# the real Homebrew (the app reads brew's status, and with
# --allow-brew-update runs `brew update`). So it runs only where that is
# meant to happen: in GitHub Actions (GITHUB_ACTIONS=true and CI=true,
# both exactly, as Actions sets them: release.yml's release.sh run and
# tests.yml's release-config job; a CI=1 left in a shell profile is not
# enough, 0.9.7 review 2) or in a virtual
# machine (sysctl kern.hv_vmm_present is 1: a tart VM, a hosted runner).
# Anywhere else it stops before building or launching anything, unless
# given --allow-host. release.sh never passes it; on a Mac that is neither,
# run release.sh with --skip-launch-check and launch-check the app in a VM.
#
# It never installs, upgrades or removes anything. Since 0.8 a launch may
# run the background `brew update` a few seconds in (a fetch of Homebrew's
# metadata, which takes brew's lock and moves its FETCH_HEAD), so the app
# is launched with HOMEBREW_NO_AUTO_UPDATE=1 (it honours it) unless
# --allow-brew-update is given.
#
# Why it exists: 0.3.0 shipped a launch crash (App.body re-evaluated in a
# loop until the stack overflowed) that every demo and snapshot run hid.
# It also hid from local builds: it needed the release toolchain's
# @Observable (Swift 6.1, which notifies on equal writes) and showed up on
# about half of the launches of the Developer ID-signed app. So check the
# artifact you ship, not only a local build:
#
#   Scripts/launch-check.sh --runs 5 path/to/downloaded/Tankard.app
#
# release.sh runs it on the notarized, stapled app (0.9.4; the signed one
# with --skip-notarize), right before making Tankard.zip.
set -euo pipefail
cd "$(dirname "$0")/.."

# The test hooks (0.9.4): taken out of the environment before anything
# else, so nothing this script runs (the helper, the app) sees them. They
# are used only with --test-hooks, which release.sh never passes: a
# release run with them left over in its environment checks as without.
TEST_PS=${LAUNCH_CHECK_TEST_PS:-}
TEST_SYSCTL=${LAUNCH_CHECK_TEST_SYSCTL:-}
for v in $(env | sed -n 's/^\(LAUNCH_CHECK_TEST_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
unset LAUNCH_CHECK_TEST_PS LAUNCH_CHECK_TEST_SYSCTL LAUNCH_CHECK_TEST_HOOKS_ALLOWED
TEST_HOOKS=0

APP=dist/Tankard.app
SECONDS_UP=15
RUNS=3
LANG_ARGS=()
BUILD=1
ALLOW_UPDATE=0
ALLOW_HOST=0
LOG_DIR=
while [ $# -gt 0 ]; do
    case "$1" in
        --no-build) BUILD=0 ;;
        --app) APP=${2%/}; BUILD=0; shift ;;
        --seconds) SECONDS_UP=$2; shift ;;
        --runs) RUNS=$2; shift ;;
        --lang) LANG_ARGS=(-AppleLanguages "($2)"); shift ;;
        --allow-brew-update) ALLOW_UPDATE=1 ;;
        --allow-host) ALLOW_HOST=1 ;;
        --log) LOG_DIR=$2; shift ;;
        --test-hooks) TEST_HOOKS=1 ;;
        -h|--help) sed -n '2,/^set -euo pipefail$/p' "$0" | sed '$d'; exit 0 ;;
        *.app|*.app/) APP=${1%/}; BUILD=0 ;;
        *) echo "launch-check.sh: unknown option $1" >&2; exit 2 ;;
    esac
    shift
done
[ $TEST_HOOKS = 1 ] || { TEST_PS=; TEST_SYSCTL=; }
# Whole numbers from 1 up, checked before anything is built, copied or
# launched (0.9.4: `--runs 0` or `--runs abc` made `seq` print nothing, so
# no run happened and the check still exited 0).
for opt in "--runs:$RUNS" "--seconds:$SECONDS_UP"; do
    if ! [[ ${opt#*:} =~ ^[1-9][0-9]{0,5}$ ]]; then
        echo "launch-check.sh: ${opt%%:*} needs a whole number of at least 1, not '${opt#*:}'" >&2
        exit 2
    fi
done

# Where it runs (see the header): GitHub Actions, a VM, or --allow-host.
IN_CI=0
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${CI:-}" = true ] && IN_CI=1
VMM=$("${TEST_SYSCTL:-/usr/sbin/sysctl}" -n kern.hv_vmm_present 2>/dev/null || true)
if [ $IN_CI = 1 ]; then
    echo "launch-check: running in GitHub Actions (GITHUB_ACTIONS=true, CI=true)"
elif [ "$VMM" = 1 ]; then
    echo "launch-check: running in a virtual machine (kern.hv_vmm_present=1)"
elif [ $ALLOW_HOST = 1 ]; then
    echo "launch-check: running on this Mac (--allow-host)"
else
    echo "launch-check.sh: not run: this is not GitHub Actions (GITHUB_ACTIONS='${GITHUB_ACTIONS:-}', CI='${CI:-}': both must be exactly true) and not a virtual machine (kern.hv_vmm_present is '${VMM:-unreadable}', not 1). It launches the real app with this Mac's live Tankard preferences and its real Homebrew (the app runs brew), so it runs only in GitHub Actions or a VM. Run it in a VM (e.g. a tart clone), or pass --allow-host to run it here anyway; release.sh never passes that, so on this Mac use release.sh --skip-launch-check and launch-check the app in a VM. Nothing was built or launched." >&2
    exit 2
fi

[ $BUILD = 1 ] && Scripts/bundle-app.sh --out "$(dirname "$APP")"
BIN="$APP/Contents/MacOS/Tankard"
[ -x "$BIN" ] || { echo "launch-check.sh: no app at $APP ($BIN is not an executable file, or can't be reached)" >&2; exit 1; }

REAL_HOME=$HOME
REPORTS="$REAL_HOME/Library/Logs/DiagnosticReports"
crash_reports() { ls "$REPORTS" 2>/dev/null | grep -E '^Tankard[-_.]' || true; }
# New Tankard reports written for this PID (other Tankard runs on the same
# Mac, e.g. screenshot scripts, don't count).
reports_for() {
    local pid=$1 f
    for f in $(comm -13 <(echo "$2") <(crash_reports)); do
        grep -qE "\"pid\" *: *$pid,|^Process: .*\[$pid\]" "$REPORTS/$f" 2>/dev/null && echo "$REPORTS/$f"
    done
    return 0
}

# The demo/snapshot switches hid the 0.3.0 crash: launch without any of them.
ENV_CLEAN=(env)
for v in $(env | sed -n 's/^\(TANKARD_[A-Z_]*\)=.*/\1/p'); do ENV_CLEAN+=(-u "$v"); done
# No background `brew update` unless asked (see the header).
[ $ALLOW_UPDATE = 1 ] || ENV_CLEAN+=(HOMEBREW_NO_AUTO_UPDATE=1)

BIN_ABS=$(cd "$(dirname "$BIN")" && pwd)/Tankard
BIN_PHYS=$(cd "$(dirname "$BIN")" && pwd -P)/Tankard
HELPER="$PWD/Scripts/launch-check-helper.pl"
# The helper's process listing. With --test-hooks only, it gets the test's
# ps, and the one variable that lets it use it (set for that call alone).
running_tankard() {
    if [ $TEST_HOOKS = 1 ]; then
        LAUNCH_CHECK_TEST_HOOKS_ALLOWED=1 LAUNCH_CHECK_TEST_PS=$TEST_PS /usr/bin/perl "$HELPER" running "$BIN_ABS" "$BIN_PHYS"
    else
        /usr/bin/perl "$HELPER" running "$BIN_ABS" "$BIN_PHYS"
    fi
}
# Another Tankard of this user (this app, or any other build): the launch
# would hand over to it (see the helper's header).
refuse_others() {
    local others
    others=$(running_tankard) || { echo "launch-check.sh: could not list the running processes" >&2; exit 1; }
    if printf '%s\n' "$others" | awk -v a="$BIN_ABS" -v p="$BIN_PHYS" '{ sub(/^[0-9]+ /, "") } $0 == a || $0 == p { f = 1 } END { exit !f }'; then
        echo "launch-check.sh: $APP is already running; quit it first$1" >&2
        exit 1
    elif [ -n "$others" ]; then
        echo "launch-check.sh: another Tankard is running (pid $(printf '%s\n' "$others" | head -1)); a launch would hand over to it, so quit it first$1" >&2
        exit 1
    fi
}
refuse_others ""

# The Tankard folders a check home gets copies of (see the header).
ID=net.mindtricks.tankard
STATE_DIRS=("Library/Caches/$ID" "Library/Application Support/$ID" "Library/Logs/Tankard"
            "Library/Saved Application State/$ID.savedState")

[ -n "$LOG_DIR" ] && mkdir -p "$LOG_DIR"
# The work folder: absolute and physical, so the removal guard below
# compares like with like (a relative or linked TMPDIR).
TMPBASE=$(cd "${TMPDIR:-/tmp}" && pwd -P)
WORK=$(mktemp -d "$TMPBASE/tankard-launch-check.XXXXXX")
chmod 700 "$WORK"
TMP_LOG="$WORK/run.log"

# Removes $1 (the work folder or a check home in it), but only when it is
# exactly such a path made here, not a link, and still a folder: never
# anything under the real home.
remove_ours() {
    local p=$1
    case $p in
        "$TMPBASE"/tankard-launch-check.??????|"$TMPBASE"/tankard-launch-check.??????/home-[0-9]*) ;;
        *) echo "launch-check.sh: did not remove '$p': not a folder this check made" >&2; return 1 ;;
    esac
    case $p in *..*|*//*) echo "launch-check.sh: did not remove '$p': not a plain path" >&2; return 1 ;; esac
    case ${p#"$WORK"} in "$p") [ "$p" = "$WORK" ] || { echo "launch-check.sh: did not remove '$p': not in $WORK" >&2; return 1; } ;; esac
    [ -L "$p" ] && { echo "launch-check.sh: did not remove '$p': it is a link" >&2; return 1; }
    [ -d "$p" ] || return 0
    rm -rf -- "$p"
}

# A new check home for run $1: a private folder in the work folder, with
# copies of the real Tankard folders. The real ones are only read.
CHECK_HOME=
make_home() {
    CHECK_HOME="$WORK/home-$1"
    mkdir -m 700 "$CHECK_HOME"
    local d src
    for d in "${STATE_DIRS[@]}"; do
        src="$REAL_HOME/$d"
        mkdir -p "$CHECK_HOME/$(dirname "$d")"
        if [ -d "$src" ]; then
            ditto "$src/" "$CHECK_HOME/$d/" || { echo "launch-check.sh: could not copy $src into the check home; run $1/$RUNS was not launched" >&2; exit 1; }
        elif [ -e "$src" ] || [ -L "$src" ]; then
            echo "launch-check: $src is not a folder (or its link is broken); not copied, left as it is" >&2
        fi
    done
    # No symlink may lead the app's writes out of the check home.
    local links n
    links=$(cd "$CHECK_HOME" && find . -type l -print) || { echo "launch-check.sh: could not list the links in the check home; run $1/$RUNS was not launched" >&2; exit 1; }
    if [ -n "$links" ]; then
        n=$(printf '%s\n' "$links" | grep -c .)
        echo "launch-check: removed $n symlink(s) copied into the check home, so the app's writes can't follow them out of it:" >&2
        printf '%s\n' "$links" | sed 's/^/  /' >&2
        find "$CHECK_HOME" -type l -delete || { echo "launch-check.sh: could not remove the links in the check home; run $1/$RUNS was not launched" >&2; exit 1; }
    fi
    local outside
    if ! outside=$(/usr/bin/perl "$HELPER" contained "$CHECK_HOME"); then
        echo "launch-check.sh: something in the check home is a link or resolves outside it, so run $1/$RUNS was not launched:" >&2
        printf '%s\n' "$outside" | sed 's/^/  /' >&2
        exit 1
    fi
    : > "$WORK/seeded"
}

# sup: the helper supervising the current launch (bash's own child; bash
# only ever waits for it, never signals it). The helper alone launches,
# Quits and signals the app, and reaps it only once nothing more will be
# sent to it, so no Quit or signal can reach a reused pid (see its header).
# finish stops a launch by making $WORK/stop: the helper then SIGKILLs and
# reaps the app and exits. If this script dies without finish (SIGKILL),
# the helper sees its parent gone and does the same.
sup=""
finish() {
    local rc=$?
    trap '' INT TERM HUP
    trap - EXIT
    if [ -n "$sup" ]; then
        : > "$WORK/stop"
        wait "$sup" 2>/dev/null || true
        sup=""
    fi
    remove_ours "$WORK" || rc=1
    exit $rc
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
REENTRANT="reentrant operation in its NSTableView delegate"

failed=0
for run in $(seq 1 "$RUNS"); do
    # Again before every launch: one started since would take the launch.
    refuse_others " (run $run/$RUNS was not launched)"
    make_home "$run"
    before=$(crash_reports)
    rm -f "$WORK/result"
    # A normal launch, window restoration included: that is what users get.
    # Up SECONDS_UP, then Quit the way a user does (a Quit Apple event to
    # this pid only, so macOS doesn't offer to "reopen windows" next time);
    # SIGTERM, then SIGKILL, only if it is still up.
    /usr/bin/perl "$HELPER" supervise "$WORK/result" "$WORK/stop" "$SECONDS_UP" "$TMP_LOG" -- \
        "${ENV_CLEAN[@]}" CFFIXED_USER_HOME="$CHECK_HOME" "$BIN_ABS" ${LANG_ARGS[@]+"${LANG_ARGS[@]}"} &
    sup=$!
    # Returns early on INT/TERM/HUP (their traps exit, and finish stops it).
    sup_rc=0
    wait "$sup" || sup_rc=$?
    sup=""
    result=$(cat "$WORK/result" 2>/dev/null || true)
    launched_pid=$(printf '%s\n' "$result" | sed -n 's/^pid \([0-9][0-9]*\)$/\1/p')
    outcome=$(printf '%s\n' "$result" | sed -n '/^pid /!p' | tail -1)
    alive=0
    stopped_ok=1
    case "$outcome" in
        "exited "*) status="exited ${outcome#exited }" ;;
        "stopped "*)
            alive=1
            set -- $outcome
            # Told to quit, it must exit 0. After the fallback, the signal sent
            # (143 or 137) or 0 is expected; anything else is a failure too.
            case "$2:$3" in
                quit:0|TERM:0|TERM:143|KILL:137) status=running ;;
                quit:*) status="running, then exited $3 when told to quit"; stopped_ok=0 ;;
                TERM:*) status="running, then exited $3 after SIGTERM"; stopped_ok=0 ;;
                *) status="running, then exited $3 after SIGTERM and SIGKILL"; stopped_ok=0 ;;
            esac ;;
        *) status="not supervised to the end (helper exit $sup_rc)" ;;
    esac
    # What the launch wrote into its check home (files newer than the seed).
    wrote=$(cd "$CHECK_HOME" && find . -newer "$WORK/seeded" -type f 2>/dev/null | sort || true)
    nwrote=$(printf '%s' "$wrote" | grep -c . || true)
    [ -n "$LOG_DIR" ] && printf '%s\n' "$wrote" > "$LOG_DIR/home-$run.txt"
    # Crash reports are written a moment after the process dies.
    sleep 3
    new=""
    [ -z "$launched_pid" ] || new=$(reports_for "$launched_pid" "$before" | tr '\n' ' ')
    [ -n "$LOG_DIR" ] && cp "$TMP_LOG" "$LOG_DIR/run-$run.log"
    reentrant=$(grep -c "$REENTRANT" "$TMP_LOG" || true)
    remove_ours "$CHECK_HOME" || failed=1
    if [ $alive = 1 ] && [ $stopped_ok = 1 ] && [ -z "$new" ] && [ "$reentrant" = 0 ]; then
        echo "launch-check: run $run/$RUNS OK (up ${SECONDS_UP}s, no crash report, no NSTableView reentrancy warning; it wrote $nwrote files into its check home)"
    else
        echo "launch-check: run $run/$RUNS FAILED ($status${new:+, new report: $new}$([ "$reentrant" != 0 ] && echo ", NSTableView reentrancy warning x$reentrant"))" >&2
        failed=1
    fi
done
exit $failed
