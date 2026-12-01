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
#   --log DIR     keep each run's stdout/stderr as DIR/run-N.log
#   --test-hooks  for its own tests only (never in a release run): honour
#                 LAUNCH_CHECK_TEST_PS, LAUNCH_CHECK_TEST_LSOF,
#                 LAUNCH_CHECK_TEST_CLEANUP_HOOK, LAUNCH_CHECK_TEST_HELPER_HOOK
#                 and LAUNCH_CHECK_TEST_READDIR_FAIL; without it they are
#                 dropped from the environment unused
#
# A run also fails when the app logs AppKit's "reentrant operation in its
# NSTableView delegate" warning (0.8.4: it is to become an assert).
#
# It reads the real settings and the real brew state, and quits the app
# afterwards; it never installs, upgrades or removes anything. A normal
# launch reads Homebrew's status, as every launch does. Since 0.8 a launch
# may also run the background `brew update` a few seconds in (a fetch of
# Homebrew's metadata, as `brew update` in Terminal), which takes brew's
# lock and moves its FETCH_HEAD. So launch-check sets
# HOMEBREW_NO_AUTO_UPDATE=1 (the app honours it and skips the update)
# unless --allow-brew-update is given. It puts the app's cache folder
# (~/Library/Caches/net.mindtricks.tankard: status.json and the caches next
# to it) back as it found it (0.9.4), so a check leaves no status cache
# for a later launch.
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
# with --skip-notarize), right before making Tankard.zip. In CI that is the
# runner's own Homebrew, read-only, never a user's.
set -euo pipefail
cd "$(dirname "$0")/.."

# The test hooks (0.9.4): taken out of the environment before anything
# else, so nothing this script runs (the helper, the app) sees them. They
# are used only with --test-hooks, which release.sh never passes: a
# release run with them left over in its environment checks as without.
TEST_PS=${LAUNCH_CHECK_TEST_PS:-}
TEST_LSOF=${LAUNCH_CHECK_TEST_LSOF:-}
TEST_CLEANUP_HOOK=${LAUNCH_CHECK_TEST_CLEANUP_HOOK:-}
TEST_HELPER_HOOK=${LAUNCH_CHECK_TEST_HELPER_HOOK:-}
TEST_READDIR_FAIL=${LAUNCH_CHECK_TEST_READDIR_FAIL:-}
for v in $(env | sed -n 's/^\(LAUNCH_CHECK_TEST_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
unset LAUNCH_CHECK_TEST_PS LAUNCH_CHECK_TEST_LSOF LAUNCH_CHECK_TEST_CLEANUP_HOOK LAUNCH_CHECK_TEST_HELPER_HOOK \
    LAUNCH_CHECK_TEST_READDIR_FAIL LAUNCH_CHECK_TEST_HOOKS_ALLOWED
TEST_HOOKS=0

APP=dist/Tankard.app
SECONDS_UP=15
RUNS=3
LANG_ARGS=()
BUILD=1
ALLOW_UPDATE=0
LOG_DIR=
while [ $# -gt 0 ]; do
    case "$1" in
        --no-build) BUILD=0 ;;
        --app) APP=${2%/}; BUILD=0; shift ;;
        --seconds) SECONDS_UP=$2; shift ;;
        --runs) RUNS=$2; shift ;;
        --lang) LANG_ARGS=(-AppleLanguages "($2)"); shift ;;
        --allow-brew-update) ALLOW_UPDATE=1 ;;
        --log) LOG_DIR=$2; shift ;;
        --test-hooks) TEST_HOOKS=1 ;;
        -h|--help) sed -n '2,39p' "$0"; exit 0 ;;
        *.app|*.app/) APP=${1%/}; BUILD=0 ;;
        *) echo "launch-check.sh: unknown option $1" >&2; exit 2 ;;
    esac
    shift
done
[ $TEST_HOOKS = 1 ] || { TEST_PS=; TEST_LSOF=; TEST_CLEANUP_HOOK=; TEST_HELPER_HOOK=; TEST_READDIR_FAIL=; }
# Whole numbers from 1 up, checked before anything is built, copied or
# launched (0.9.4: `--runs 0` or `--runs abc` made `seq` print nothing, so
# no run happened and the check still exited 0).
for opt in "--runs:$RUNS" "--seconds:$SECONDS_UP"; do
    if ! [[ ${opt#*:} =~ ^[1-9][0-9]{0,5}$ ]]; then
        echo "launch-check.sh: ${opt%%:*} needs a whole number of at least 1, not '${opt#*:}'" >&2
        exit 2
    fi
done

[ $BUILD = 1 ] && Scripts/bundle-app.sh --out "$(dirname "$APP")"
BIN="$APP/Contents/MacOS/Tankard"
[ -x "$BIN" ] || { echo "launch-check.sh: no app at $APP ($BIN is not an executable file, or can't be reached)" >&2; exit 1; }

REPORTS=~/Library/Logs/DiagnosticReports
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
# The process checks, the cache folder's making and the launches
# themselves (see the helper's header).
HELPER="$PWD/Scripts/launch-check-helper.pl"
# Every running Tankard that shares this user's cache folder, "pid path"
# per line: this app (either spelling of its path) and any other build
# (any …/Contents/MacOS/Tankard: all builds read and write the same
# ~/Library/Caches/net.mindtricks.tankard, so one running would write into
# what the check puts back). An exact path compare and a name compare,
# not a prefix: Build1app/…/Tankard-helper is someone else's.
# The helper, for everything but supervise (whose app must never see a
# test hook). With --test-hooks only, it gets the test's ps, lsof, cleanup
# and helper hooks and readdir failure, and the one variable that lets it
# use them (set for that call alone).
helper() {
    if [ $TEST_HOOKS = 1 ]; then
        LAUNCH_CHECK_TEST_HOOKS_ALLOWED=1 LAUNCH_CHECK_TEST_PS=$TEST_PS LAUNCH_CHECK_TEST_LSOF=$TEST_LSOF \
            LAUNCH_CHECK_TEST_CLEANUP_HOOK=$TEST_CLEANUP_HOOK LAUNCH_CHECK_TEST_HELPER_HOOK=$TEST_HELPER_HOOK \
            LAUNCH_CHECK_TEST_READDIR_FAIL=$TEST_READDIR_FAIL /usr/bin/perl "$HELPER" "$@"
    else
        /usr/bin/perl "$HELPER" "$@"
    fi
}
running_tankard() { helper running "$BIN_ABS" "$BIN_PHYS"; }
others=$(running_tankard) || { echo "launch-check.sh: could not list the running processes" >&2; exit 1; }
if printf '%s\n' "$others" | awk -v a="$BIN_ABS" -v p="$BIN_PHYS" '{ sub(/^[0-9]+ /, "") } $0 == a || $0 == p { f = 1 } END { exit !f }'; then
    echo "launch-check.sh: $APP is already running; quit it first" >&2
    exit 1
elif [ -n "$others" ]; then
    echo "launch-check.sh: another Tankard is running (pid $(printf '%s\n' "$others" | head -1)), and is taken to share $HOME/Library/Caches/net.mindtricks.tankard (every Tankard of this user does); quit it first" >&2
    exit 1
fi

[ -n "$LOG_DIR" ] && mkdir -p "$LOG_DIR"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/tankard-launch-check.XXXXXX")
# Absolute (a relative TMPDIR gives a relative path): restore_cache works
# from inside the cache folder, where a relative $WORK/cache is not the copy.
WORK=$(cd "$WORK" && pwd)
TMP_LOG="$WORK/run.log"

# 0.9.4: the app's cache folder (status.json, insights.json, the build-time
# cache) is copied before the first launch and put back as it was on every
# exit. The app still reads the real cache
# and real brew, as a user's launch does; it just leaves nothing behind.
# Before 0.9.4, release.sh's run on the CI runner left a status.json that
# release.yml's later smoke step (Scripts/smoke-launch.sh) then showed.
# The folder itself is never removed or replaced when it was there: it may
# be a symlink (to another volume, say), and that link stays. Its contents
# are copied through it and put back through it, and only into the same
# folder: if the folder (or where its link points) is a different one by
# the end, nothing in it is touched and the copy is kept.
# When there was no folder, the check makes an empty one before the first
# launch (the app writes into it, as it would into one it made itself) and
# removes it on exit, but only that folder: if another one (a link, or a
# folder that is not the one made here) is in its place by then, it is left
# as it is and the check fails.
# Every build of Tankard shares this folder, so no other Tankard may run:
# one found before the copy, or before a launch, stops the check; one found
# at the end (it started meanwhile), or one that wrote into the folder
# after the launched app was gone (even if it has exited since), leaves
# the folder as it is (nothing in it deleted, the copy kept) and fails the
# check (see restore_cache).
CACHE_DIR="$HOME/Library/Caches/net.mindtricks.tankard"
CACHE_SAVED=0
CACHE_MADE=0     # 1: there was none; the folder at CACHE_ID was made here
CACHE_LINK=      # the link's text, when the folder is a symlink
CACHE_ID=        # device:inode of the folder (through the link)
cache_id() { stat -L -f '%d:%i' "$CACHE_DIR" 2>/dev/null; }
if [ -e "$CACHE_DIR" ] || [ -L "$CACHE_DIR" ]; then
    if [ ! -d "$CACHE_DIR" ]; then
        rm -rf "$WORK"
        echo "launch-check.sh: $CACHE_DIR is not a folder (or its link is broken); nothing was launched (something is at that name, and it could not be read as a folder)" >&2
        exit 1
    fi
    [ -L "$CACHE_DIR" ] && CACHE_LINK=$(readlink "$CACHE_DIR")
    CACHE_ID=$(cache_id) || CACHE_ID=
    mkdir "$WORK/cache"
    ditto "$CACHE_DIR/" "$WORK/cache/" || { rm -rf "$WORK"; echo "launch-check.sh: could not copy $CACHE_DIR; nothing was launched" >&2; exit 1; }
    if [ -z "$CACHE_ID" ] || [ "$(cache_id)" != "$CACHE_ID" ]; then
        rm -rf "$WORK"
        echo "launch-check.sh: $CACHE_DIR changed while it was copied (its device:inode after the copy, '$(cache_id || true)', is not the one before, '$CACHE_ID', or could not be read); nothing was launched" >&2
        exit 1
    fi
    CACHE_SAVED=1
else
    # One step (the helper's mkcache): CACHE_ID is the folder made here,
    # taken from its open handle, and nothing that appears at CACHE_DIR
    # meanwhile (a folder, a link) can be taken for it.
    mkdir -p "$(dirname "$CACHE_DIR")" && CACHE_ID=$(/usr/bin/perl "$HELPER" mkcache "$CACHE_DIR") && [ -n "$CACHE_ID" ] || {
        rm -rf "$WORK"
        echo "launch-check.sh: could not make $CACHE_DIR (the reason is above); nothing was launched" >&2
        exit 1
    }
    mkdir "$WORK/cache"
    CACHE_MADE=1
fi

# The folder's contents as the check last left them (the helper's
# manifest): taken now, and again the moment each launched app is gone
# (before the wait for its crash report, so nothing another Tankard
# writes in that wait is taken for the launch's). Before each launch, and
# at the cleanup, the folder must still be just that; if not, another
# Tankard wrote to it while no launched app was up, and nothing in it is
# deleted. (While a launched app is up, its writes and another Tankard's
# can't be told apart: so none may be running then, see above.)
BASELINE=
BASELINE_OK=0
take_baseline() {
    if BASELINE=$(/usr/bin/perl "$HELPER" manifest "$CACHE_DIR"); then BASELINE_OK=1; else BASELINE=; BASELINE_OK=0; fi
}
take_baseline
NEED_BASELINE=0  # 1: a launch is under way; take the baseline once it is gone

# Puts the copy back into the folder it came from (0.9.4). Return codes,
# for finish's messages:
#   0  done
#   3  that folder is not the one at $CACHE_DIR any more (a plain folder
#      that became a link or the other way round, a link that now says
#      something else, or another folder, device:inode, in its place):
#      nothing deleted
#   4  another Tankard is running (OTHERS), wrote into the folder after
#      the launched app was gone (OTHER_WROTE=1), or a process has a handle
#      in the folder once it is set aside (HOLDERS): nothing deleted, the
#      folder is where it was
#   5  another folder appeared at the folder's place while it was set
#      aside (another Tankard made it): that one is left as it is; the
#      checked folder is at $HELD (unless CACHE_MADE and already removed)
#   6  the folder could not be read or set aside: nothing deleted
#   7  the helper found (by a lookup) that the set-aside folder, or the
#      folder it is in, was moved or replaced before it was put back: it
#      did not go back, and nothing at its old name was written into
#      (what took its place may have been at $CACHE_DIR for a moment: the
#      helper's `Putting back`); with PUTBACK_REFUSED=1, it was being put
#      back untouched after one of the refusals above, and nothing in it
#      was deleted; otherwise the helper says what restore had done to it
#      by then.
#      PUTBACK_WHERE: the helper's line (its `What a message may say`):
#      where the checked folder is, what is at the folder's place, what
#      happened, and the lookups behind each (`[facts: …]`)
#   8  the same, but what took its place was moved to the cache folder's
#      name (in the folder the helper has open as its parent) by the
#      rename and could not be moved off it again; nothing in what took
#      its place was deleted. What is at $CACHE_DIR itself is what
#      finish's own lookup finds, not assumed
#   9  (PUTBACK_REFUSED=1 only) putting it back did not finish for another
#      reason (the helper's message says why: a failed rename, or a lookup
#      that failed, so nothing is known); nothing in it deleted, and
#      PUTBACK_WHERE (when the helper got that far) says where things are
#   10 the folder was gone at the end and making it again from the copy
#      did not finish (the helper's recreate, and its message)
#   other: emptying it or copying back failed (PUTBACK_WHERE says how far
#      it got)
#
# What finish's messages say about where things are is only what a lookup
# made for that message found (look_at, the helper's look): the checked
# folder "is at" a path only when the lookup of that path found $CACHE_ID;
# "nothing is at" it only when the lookup said there is nothing (ENOENT);
# a lookup that failed any other way is said as such, with its error, and
# the message then says to look before deleting anything. Each message
# ends with those lookups (`[facts: …]`).
# A folder that is simply gone is made again (nothing to lose there: made
# privately next to it and renamed into place exclusively, the helper's
# recreate, so nothing that appears there meanwhile is written into), or,
# when it was made here (CACHE_MADE), left gone.
#
# Every Tankard build writes into this folder, and a process listing is
# only a moment: one can start right after it, or write and exit before
# the next. So nothing is deleted on a listing alone. The folder's
# contents were recorded (BASELINE) the moment the launched app was gone;
# then the last listing; then the folder is moved aside (the
# helper's detach: an exclusive rename of this same inode to a hidden name
# next to it), so a Tankard starting from then on makes a new folder at
# the old place and writes there, never into the one being emptied. Then
# a new folder at the old place, a Tankard running (one more listing), a
# process with a handle on anything in the set-aside folder (the helper's
# holders: a file it opened before the move can still be written through
# after it, and a folder or working directory there can be opened from;
# with none, nothing can reach the folder any more but by its hidden
# name; a listing that is not known to be complete counts as a holder),
# or any change to the contents since they were recorded (a
# Tankard that wrote and exited in between; read after the handle check,
# so a writer that closed its handle before it is seen there) means
# another writer: nothing is deleted. The set-aside folder then goes back
# untouched (put_back_held), anchored to the folder itself as below: if its
# hidden name, or the folder it is in, is not that folder any more,
# nothing is moved into the old place (return 7).
# Only then is the set-aside folder emptied and refilled with the copy (or,
# when made here, removed), and renamed back, exclusively: if a folder has
# appeared at the old place by then, both are left as they are. All of it
# is the helper's restore, anchored to the folder itself (opened and
# entered through its handle, its device:inode checked), not to its name:
# a name, or the folder it is in, replaced meanwhile is never written
# into, emptied or removed (return 7). A folder made here is removed with
# rmdir, which removes only an empty folder.
#
# For tests only, with --test-hooks: LAUNCH_CHECK_TEST_CLEANUP_HOOK, when
# set, is run with `after-exit` right after each launched app is gone and
# the baseline taken, with `after-scan` right after the last listing
# before the folder is set aside, with `before-delete` right before it is
# emptied, and (by the helper, inside it) with `after-empty` right after;
# when a gone folder is made again, with `after-fill` right before it is
# renamed into place. LAUNCH_CHECK_TEST_HELPER_HOOK and
# LAUNCH_CHECK_TEST_READDIR_FAIL go to the helper (see its header). Without
# the flag none of them is ever run or used.
OTHERS=        # the last listing's other Tankards
OTHER_WROTE=0  # 1: the folder changed after the launched app was gone
HOLDERS=       # processes with a handle in the set-aside folder
HELD=          # where the folder is while it is set aside
cache_hook() { [ -z "$TEST_CLEANUP_HOOK" ] || "$TEST_CLEANUP_HOOK" "$1" || true; }
# True when another Tankard is running, or the listing failed (then it
# may be): nothing is deleted either way.
others_running() {
    OTHERS=$(running_tankard) || OTHERS="(could not list the running processes)"
    [ -n "$OTHERS" ]
}
something_at() { [ -e "$1" ] || [ -L "$1" ]; }
# What a lookup finds at $1 now, against the checked folder $CACHE_ID (the
# helper's look: lstat, a link looked through once). Sets AT_STATE: checked
# (it is that folder), folder (another folder), other (not a folder),
# absent (the lookup said nothing is there) or unknown (the lookup failed
# another way); AT_TEXT, a clause that says just that; AT_FACT, the lookup
# and its result, for the message's facts.
AT_STATE=unknown
AT_TEXT=
AT_FACT=
look_at() {
    local out state= detail= fact=
    out=$(/usr/bin/perl "$HELPER" look "$CACHE_ID" "$1" 2>/dev/null) || out=
    IFS=$'\t' read -r state detail fact <<<"$out" || true
    case $state in
        checked) AT_TEXT="the checked folder is at $1" ;;
        folder|other) AT_TEXT="what is at $1 now is not the checked folder (it is $detail)" ;;
        absent) AT_TEXT="nothing is at $1 now" ;;
        *)
            state=unknown
            AT_TEXT="what is at $1 now, if anything, could not be told (the lookup failed: ${detail:-it could not be run})"
            [ -n "$fact" ] || fact="lstat $1 = unknown (the lookup could not be run)" ;;
    esac
    AT_STATE=$state
    AT_FACT=$fact
}
# Puts the set-aside folder back at $1 untouched, when the cleanup stops
# before anything is deleted (the helper's putback: anchored to the folder
# itself, as restore is, so it must still be $CACHE_ID at $HELD in the
# same parent folder; renamed, then checked, so whatever took its name
# just before is moved straight off $1 again). Returns restore_cache's
# code: 4 when put back; 5 when a folder appeared at $1 (both are left as
# they are); with PUTBACK_REFUSED=1, 7 when what is at $HELD (or the
# folder it is in) is not that folder any more, so it was not put back
# and nothing was left at $1 (or, right after the rename, $1's name held
# something else, which was moved off again); 8 when, right after the
# rename, a lookup found something that is not that folder under $1's
# name and it could not be moved off it; 9 when it could not be put back
# otherwise (a lookup that failed, ELOOP included, among them). PUTBACK_WHERE: the helper's line on where each folder is
# (empty when it stopped before it could tell).
PUTBACK_REFUSED=0
# 1 once restore emptied the checked folder (and refilled it from the copy,
# or removed it, for the folder the check made): a code 5 after that must not
# say nothing in it was deleted.
EMPTIED=0
# 1 when the helper's explicit status line (its first line, "[unfinished]")
# said the emptying or refilling did not finish; the line is then dropped
# from PUTBACK_WHERE.
PUTBACK_UNFINISHED=0
unfinished_status() {
    case $PUTBACK_WHERE in
        "[unfinished]"$'\n'*) PUTBACK_UNFINISHED=1; PUTBACK_WHERE=${PUTBACK_WHERE#*$'\n'} ;;
    esac
}
PUTBACK_WHERE=
# With 5: the path at which something appeared (the one the exclusive
# rename went to, or a lookup found taken): the folder itself, where a
# cache link led, not the link's own name. With 3: what was seen that is
# not the folder that was copied (or made), and THREE_LINK=1 when that is
# only the link's text.
COLLIDED=
THREE_SEEN=
THREE_LINK=0
put_back_held() {
    local rc=0
    PUTBACK_WHERE=$(helper putback "$HELD" "$1" "$CACHE_ID") || rc=$?
    unfinished_status
    case $rc in
        0) HELD=; return 4 ;;
        4) COLLIDED=$1; return 5 ;;
        7) PUTBACK_REFUSED=1; return 7 ;;
        8) PUTBACK_REFUSED=1; return 8 ;;
        *) PUTBACK_REFUSED=1; return 9 ;;
    esac
}
restore_cache() {
    local place before after
    # Gone only when a lookup says so: one that fails another way (the
    # folder it is in can't be searched, say) tells nothing, and then
    # nothing is made, removed or reported as gone.
    look_at "$CACHE_DIR"
    [ $AT_STATE != unknown ] || return 6
    if [ $AT_STATE = absent ] && [ -z "$CACHE_LINK" ]; then
        others_running && return 4
        [ $CACHE_MADE = 1 ] && return 0
        local rc=0
        helper recreate "$WORK/cache" "$CACHE_DIR" || rc=$?
        [ $rc = 0 ] && return 0
        [ $rc = 4 ] && { COLLIDED=$CACHE_DIR; return 5; }
        return 10
    fi
    # Not the folder: only what a lookup (or the link's text) showed.
    case $AT_STATE in
        absent) THREE_SEEN="a lookup found nothing there"; return 3 ;;
        folder|other) THREE_SEEN="a lookup found something else there"; return 3 ;;
    esac
    if [ -n "$CACHE_LINK" ]; then
        if [ ! -L "$CACHE_DIR" ]; then THREE_SEEN="it was a link, and a lookup finds that it is not one now"; return 3; fi
        local text
        # A link whose text can't be read now is a failed lookup (6), not a
        # known change.
        text=$(readlink "$CACHE_DIR") || return 6
        if [ "$text" != "$CACHE_LINK" ]; then
            THREE_SEEN="it reads '$text' now, not '$CACHE_LINK'"
            THREE_LINK=1
            return 3
        fi
    elif [ -L "$CACHE_DIR" ]; then
        THREE_SEEN="it was not a link, and a lookup finds that it is one now"
        return 3
    fi
    # The folder itself (where a link points): that is what is set aside.
    # Not reached (cd: no search permission on it, say) tells nothing.
    place=$(cd "$CACHE_DIR" && pwd -P) || return 6
    # A stat that fails (no search permission on the folder it is in, say)
    # tells nothing (6); only one that answers with another folder is 3.
    local place_id
    place_id=$(stat -f '%d:%i' "$place" 2>/dev/null) || return 6
    if [ "$place_id" != "$CACHE_ID" ]; then
        THREE_SEEN="a lookup of $place found another folder ($place_id)"
        return 3
    fi
    [ $BASELINE_OK = 1 ] || return 6
    before=$BASELINE
    others_running && return 4
    cache_hook after-scan
    local rc=0
    HELD=$(/usr/bin/perl "$HELPER" detach "$place" "$CACHE_ID") || rc=$?
    if [ $rc != 0 ]; then
        HELD=
        [ $rc = 3 ] && { THREE_SEEN="setting it aside found something else there, or nothing (the helper's message is above)"; return 3; }
        return 6
    fi
    # Made again at the old place: another Tankard's folder.
    something_at "$place" && { COLLIDED=$place; return 5; }
    if others_running; then
        put_back_held "$place"
        return
    fi
    rc=0
    HOLDERS=$(helper holders "$HELD" "$CACHE_ID") || rc=$?
    if [ $rc != 0 ]; then
        [ -n "$HOLDERS" ] || HOLDERS="(could not list the open files)"
        put_back_held "$place"
        return
    fi
    after=$(/usr/bin/perl "$HELPER" manifest "$HELD") || after="(could not be read)"
    if [ "$after" != "$before" ]; then
        OTHER_WROTE=1
        put_back_held "$place"
        return
    fi
    cache_hook before-delete
    rc=0
    if [ $CACHE_MADE = 1 ]; then
        PUTBACK_WHERE=$(helper restore "$HELD" "$place" "$CACHE_ID") || rc=$?
        unfinished_status
        [ $rc = 0 ] || return $rc
        HELD=
        EMPTIED=1
        something_at "$place" && { COLLIDED=$place; return 5; }
        return 0
    fi
    PUTBACK_WHERE=$(helper restore "$HELD" "$place" "$CACHE_ID" "$WORK/cache") || rc=$?
    unfinished_status
    [ $rc = 0 ] && { HELD=; return 0; }
    [ $rc = 4 ] && { EMPTIED=1; COLLIDED=$place; return 5; }
    return $rc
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
    # Not interruptible: a second Ctrl-C (or a cancelled job's follow-up
    # signal) must not land between emptying the folder and refilling it.
    trap '' INT TERM HUP
    trap - EXIT
    # The launched app must be gone before the cache goes back (an
    # interrupted run can leave it up).
    if [ -n "$sup" ]; then
        : > "$WORK/stop"
        wait "$sup" 2>/dev/null || true
        sup=""
    fi
    [ $NEED_BASELINE = 0 ] || { take_baseline; NEED_BASELINE=0; }
    # Another Tankard (it would not be refused before the launch) writes
    # into this same folder: nothing it wrote is deleted (restore_cache).
    local restored=0 other_msg why=
    restore_cache || restored=$?
    # Why nothing was deleted: what was seen, and what is taken from it.
    if [ -n "$HOLDERS" ]; then
        case $HOLDERS in
            "("*) other_msg="the files open in it could not be listed, so another process may still write to it" ;;
            *) other_msg="a process (pid ${HOLDERS%% *}) has a file open in it, and could write to it later" ;;
        esac
    elif [ $OTHER_WROTE = 1 ]; then
        other_msg="another Tankard wrote to it after the launched app had quit (seen: its contents are not the ones recorded when the launched app was gone, or could not be read; that a Tankard wrote them is taken from that)"
    else
        case $OTHERS in
            "("*) other_msg="the running processes could not be listed, so another Tankard may be running" ;;
            *) other_msg="another Tankard is running (pid $(printf '%s\n' "$OTHERS" | head -1)) and is taken to share it" ;;
        esac
    fi
    # Why it was being put back untouched (8 is also restore's).
    [ $PUTBACK_REFUSED = 1 ] && why="$other_msg, and "
    if [ $restored != 0 ]; then
        # Where things are, for the message: only what is looked up now
        # (look_at), and the helper's own line when it printed one.
        local at facts cache_state unsure=0 held_note= held_clause= where copy_note collided collision
        look_at "$CACHE_DIR"
        at=$AT_TEXT
        facts=$AT_FACT
        cache_state=$AT_STATE
        # A lookup that failed, or the checked folder found at its place
        # after a cleanup that says it is not there: nothing to rely on.
        case $cache_state:$restored in unknown:*|checked:3|checked:5|checked:7|checked:8|checked:10) unsure=1 ;; esac
        # 5: where the collision was, said by that path. With a cache
        # link, that is where the link led (the folder itself), not the
        # link's own name, and it gets its own lookup; without one it is
        # the cache folder's own name (its parent's path resolved).
        if [ $restored = 5 ]; then
            # Without a link, the collision's path is the cache folder's own
            # place when the cache folder's parent still resolves to the
            # path it did (/var and /private/var are one place); if an
            # ancestor was replaced since, it is named on its own.
            if [ -z "$CACHE_LINK" ] && [ -n "$COLLIDED" ] && [ "$COLLIDED" != "$CACHE_DIR" ] \
                && [ "$(cd "$(dirname "$CACHE_DIR")" 2>/dev/null && pwd -P)/$(basename "$CACHE_DIR")" = "$COLLIDED" ]; then
                COLLIDED=$CACHE_DIR
            fi
            collided=$CACHE_DIR
            local coll_state=$cache_state where_led=
            if [ -n "$COLLIDED" ] && [ "$COLLIDED" != "$CACHE_DIR" ]; then
                collided=$COLLIDED
                if [ -n "$CACHE_LINK" ]; then
                    where_led=" (where its link led when the cleanup began)"
                else
                    where_led=" (the cache folder's name in its parent's path as resolved when the cleanup began)"
                fi
                look_at "$collided"
                at="$at; $AT_TEXT"
                facts="$facts; $AT_FACT"
                coll_state=$AT_STATE
                case $coll_state in unknown|checked) unsure=1 ;; esac
            fi
            if [ $coll_state = folder ] && [ "$collided" = "$CACHE_DIR" ]; then
                collision="another folder appeared there during the cleanup (another Tankard may have made it)"
            elif [ $coll_state = folder ]; then
                collision="another folder appeared at $collided$where_led during the cleanup (another Tankard may have made it)"
            elif [ $coll_state = absent ] || [ $coll_state = unknown ]; then
                # The exclusive rename (made through the folder's handle) was
                # refused, but a lookup of the path finds nothing there, or
                # fails: the path is not said to be where it happened.
                collision="the exclusive rename back to the cache folder's name was refused because something was already under that name in the folder it was renamed in; $AT_TEXT, so this path is not said to be where it was seen"
            else
                collision="something appeared at $collided$where_led during the cleanup (the exclusive rename back, or a lookup, found it)"
            fi
        fi
        # The hidden name, when the message goes by it (5, or no line from
        # the helper); otherwise the helper's line says where things are.
        if [ -n "$HELD" ] && { [ $restored = 5 ] || [ -z "$PUTBACK_WHERE" ]; }; then
            look_at "$HELD"
            facts="$facts; $AT_FACT"
            held_clause=$AT_TEXT
            if [ $AT_STATE = checked ]; then
                held_note=" The checked folder is in $HELD."
            else
                held_note=" The checked folder was set aside as $HELD, but $AT_TEXT."
                unsure=1
            fi
        fi
        # The helper's line on where things are; without one, what the
        # lookups above found.
        where=${PUTBACK_WHERE:-the helper printed nothing on where things are${held_clause:+; $held_clause}}
        at="$at$([ $unsure = 0 ] || echo "; look at each of these before deleting anything") [facts: the checked folder = $CACHE_ID; $facts]"
        if [ -d "$WORK/cache" ]; then
            copy_note="The copy from before the check is in $WORK/cache"
        else
            copy_note="The copy from before the check was in $WORK/cache, which is not a folder now"
        fi
    fi
    # 8: the helper's own words are only what it found after the rename
    # (what the rename moved, and when that came there, is not known).
    local RENAMED_OFF="right after that rename a lookup found something that is not the checked folder under the cache folder's name, and it could not be moved off that name again (what the rename moved, and when what is there now came there, is not known)"
    # The fallback: "partly" only when the helper's line says the emptying
    # or the refilling did not finish, as the helper's own status line says
# (never read from the words of its line, which can carry any path).
    # Code 5: what was done to the checked folder before the collision was
    # found (restore had emptied it, and refilled it from the copy or removed
    # it) is told apart from what happened to the entry that collided.
    local deleted_5="nothing in it was deleted"
    if [ $EMPTIED = 1 ]; then
        if [ $CACHE_MADE = 1 ]; then deleted_5="the folder made for the check was emptied and removed before the collision was found (the collision itself was not touched)"
        else deleted_5="the checked folder was emptied and refilled from the copy before the collision was found (the collision itself was not touched)"; fi
    fi
    local partly=
    if [ $PUTBACK_UNFINISHED = 1 ]; then
        if [ $CACHE_MADE = 1 ]; then partly="; it may be partly emptied"; else partly=yes; fi
    fi
    if [ $CACHE_MADE = 1 ]; then
        # No copy to keep: the folder was empty when the check made it.
        [ $restored = 0 ] || rm -rf "$WORK"
        case $restored in
            0) ;;
            3) echo "launch-check.sh: did not remove $CACHE_DIR: there was none before the check, and what the cleanup found there was not the folder the check made (${THREE_SEEN:-a check of it failed}); nothing in it was deleted: $at" >&2 ;;
            4) echo "launch-check.sh: did not remove $CACHE_DIR: $other_msg; nothing in it was deleted: $at" >&2 ;;
            5) echo "launch-check.sh: did not remove $CACHE_DIR: $collision; $deleted_5.$held_note Now: $at" >&2 ;;
            6) echo "launch-check.sh: did not remove $CACHE_DIR, made for the check: it could not be read or set aside; nothing in it was deleted: $at" >&2 ;;
            7) if [ $PUTBACK_REFUSED = 1 ]; then echo "launch-check.sh: did not remove $CACHE_DIR: $other_msg, and once set aside as $HELD it was moved or replaced (or the folder it is in was): putting it back found something else, or nothing, where it should have been (the helper's line says which, and when); nothing in it was deleted: $where; $at" >&2; else
               echo "launch-check.sh: did not remove the folder made for the check: once set aside as $HELD it was moved or replaced (or the folder it is in was), so nothing at that name was removed: $where; $at" >&2; fi ;;
            8) echo "launch-check.sh: did not remove $CACHE_DIR: ${why}once set aside as $HELD, that name was renamed back to the cache folder's name, but $RENAMED_OFF; nothing in it was deleted, nor in what is under that name: $where; $at" >&2 ;;
            9) echo "launch-check.sh: did not remove $CACHE_DIR: $other_msg, and putting it back from $HELD did not finish (the helper's message is above); nothing in it was deleted: $where; $at" >&2 ;;
            *) echo "launch-check.sh: could not remove $CACHE_DIR, made for the check (there was none before; the helper's message is above)$partly: $where; $at" >&2 ;;
        esac
        [ $restored = 0 ] || exit 1
    else
        case $restored in
            0) ;;
            3) if [ $THREE_LINK = 1 ]; then echo "launch-check.sh: did not put back $CACHE_DIR: its link changed during the check ($THREE_SEEN), so it was left as it is; nothing in it was deleted: $at. $copy_note" >&2; else
               echo "launch-check.sh: did not put back $CACHE_DIR: what the cleanup found there was not the folder that was copied (${THREE_SEEN:-a check of it failed}); nothing in it was deleted: $at. $copy_note" >&2; fi ;;
            4) echo "launch-check.sh: did not put back $CACHE_DIR: $other_msg; nothing in it was deleted: $at. $copy_note" >&2 ;;
            5) echo "launch-check.sh: did not put back $CACHE_DIR: $collision; $deleted_5.$held_note Now: $at. $copy_note" >&2 ;;
            6) echo "launch-check.sh: did not put back $CACHE_DIR: it could not be read or set aside; nothing in it was deleted: $at. $copy_note" >&2 ;;
            7) if [ $PUTBACK_REFUSED = 1 ]; then echo "launch-check.sh: did not put back $CACHE_DIR: $other_msg, and once set aside as $HELD the checked folder was moved or replaced (or the folder it is in was): putting it back found something else, or nothing, where it should have been (the helper's line says which, and when); nothing in it was deleted: $where; $at. $copy_note" >&2; else
               echo "launch-check.sh: did not put back $CACHE_DIR: once set aside as $HELD the checked folder was moved or replaced (or the folder it is in was): a lookup found something else, or nothing, where it should have been (the helper's line says which, when, and what was done to the checked folder by then); nothing else was written into: $where; $at. $copy_note" >&2; fi ;;
            8) if [ $PUTBACK_REFUSED = 1 ]; then echo "launch-check.sh: did not put back $CACHE_DIR: ${why}once set aside as $HELD, that name was renamed back to the cache folder's name, but $RENAMED_OFF; nothing in it was deleted, nor in what is under that name: $where; $at. $copy_note" >&2; else
               echo "launch-check.sh: did not put back $CACHE_DIR: once set aside as $HELD, that name was renamed back to the cache folder's name, but $RENAMED_OFF; nothing in what is under that name was deleted: $where; $at. $copy_note" >&2; fi ;;
            9) echo "launch-check.sh: did not put back $CACHE_DIR: $other_msg, and putting it back from $HELD did not finish (the helper's message is above); nothing in it was deleted: $where; $at. $copy_note" >&2 ;;
            10) echo "launch-check.sh: did not make $CACHE_DIR again: it was gone at the end of the check (a lookup found nothing there), and making it again from the copy did not finish (the helper's message is above): $at. $copy_note" >&2 ;;
            *) if [ -n "$partly" ]; then echo "launch-check.sh: could not put back $CACHE_DIR (the helper's message is above; it may be empty or partly restored): $where; $at. $copy_note" >&2; else
               echo "launch-check.sh: could not put back $CACHE_DIR (the helper's message is above): $where; $at. $copy_note" >&2; fi ;;
        esac
        [ $restored = 0 ] || exit 1
    fi
    rm -rf "$WORK"
    exit $rc
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
REENTRANT="reentrant operation in its NSTableView delegate"

failed=0
for run in $(seq 1 "$RUNS"); do
    # Again before every launch: a Tankard started since the first check
    # (while the cache was copied, or during the last run) would share it.
    others=$(running_tankard) || { echo "launch-check.sh: could not list the running processes" >&2; exit 1; }
    if [ -n "$others" ]; then
        echo "launch-check.sh: another Tankard is running (pid $(printf '%s\n' "$others" | head -1)), and is taken to share $CACHE_DIR (every Tankard of this user does); quit it first (run $run/$RUNS was not launched)" >&2
        exit 1
    fi
    # Nothing written since the check last left the folder (the copy, or
    # the last launch): a Tankard that wrote and exited in between (in the
    # crash-report wait, say) would have its writes taken for the launch's.
    now=$(/usr/bin/perl "$HELPER" manifest "$CACHE_DIR" 2>/dev/null) || now="(could not be read)"
    if [ $BASELINE_OK != 1 ] || [ "$now" = "(could not be read)" ]; then
        echo "launch-check.sh: $CACHE_DIR could not be read (now, or when the check last left it), so whether it changed while no launched app was up is not known; run $run/$RUNS was not launched" >&2
        exit 1
    fi
    if [ "$now" != "$BASELINE" ]; then
        echo "launch-check.sh: $CACHE_DIR changed while no launched app was up (another Tankard wrote to it); run $run/$RUNS was not launched. (Seen: its contents are not the ones recorded when the check last left it; that a Tankard wrote them is taken from that.)" >&2
        exit 1
    fi
    before=$(crash_reports)
    rm -f "$WORK/result"
    # A normal launch, window restoration included: that is what users get.
    # Up SECONDS_UP, then Quit the way a user does (a Quit Apple event to
    # this pid only, so macOS doesn't offer to "reopen windows" next time);
    # SIGTERM, then SIGKILL, only if it is still up.
    /usr/bin/perl "$HELPER" supervise "$WORK/result" "$WORK/stop" "$SECONDS_UP" "$TMP_LOG" -- \
        "${ENV_CLEAN[@]}" "$BIN_ABS" ${LANG_ARGS[@]+"${LANG_ARGS[@]}"} &
    sup=$!
    NEED_BASELINE=1
    # Returns early on INT/TERM/HUP (their traps exit, and finish stops it).
    sup_rc=0
    wait "$sup" || sup_rc=$?
    # The launched app is gone (the helper reaps it before it exits): what
    # is in the folder now is the launch's, and from now on anything new is
    # another Tankard's.
    take_baseline
    NEED_BASELINE=0
    sup=""
    cache_hook after-exit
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
    # Crash reports are written a moment after the process dies.
    sleep 3
    new=""
    [ -z "$launched_pid" ] || new=$(reports_for "$launched_pid" "$before" | tr '\n' ' ')
    [ -n "$LOG_DIR" ] && cp "$TMP_LOG" "$LOG_DIR/run-$run.log"
    reentrant=$(grep -c "$REENTRANT" "$TMP_LOG" || true)
    if [ $alive = 1 ] && [ $stopped_ok = 1 ] && [ -z "$new" ] && [ "$reentrant" = 0 ]; then
        echo "launch-check: run $run/$RUNS OK (up ${SECONDS_UP}s, no crash report, no NSTableView reentrancy warning)"
    else
        echo "launch-check: run $run/$RUNS FAILED ($status${new:+, new report: $new}$([ "$reentrant" != 0 ] && echo ", NSTableView reentrancy warning x$reentrant"))" >&2
        failed=1
    fi
done
exit $failed
