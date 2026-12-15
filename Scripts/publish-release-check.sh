#!/bin/bash
# Scripts/publish-release-check.sh: publish-release.sh reads CHANGELOG.md from the
# tag's commit, refuses unless that heading is a real America/Boise today, and only
# then runs `gh release edit <tag> --repo d4rkwyng/tankard --draft=false` from the
# repo root. --date-mismatch-ok overrides only that real mismatch. No environment
# variable changes the date, the repo, or what is published.
# Each case runs in a throwaway git repo (the scripts are copied in). gh is a stub
# on PATH. "Today" is a stub date: +%F prints a fixed day, and every other invocation
# is /bin/date. PATH is the stub dir plus system dirs, so a real gh can never run.
#
#   Scripts/publish-release-check.sh [path/to/publish-release.sh]
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_CEILING_DIRECTORIES

require_safe_tmpdir() {
    local path=$1 phys base base_phys
    [ -n "$path" ] && [ -d "$path" ] || return 1
    [ -z "$(ls -A "$path")" ] || return 1
    phys=$(cd "$path" && pwd -P) || return 1
    base=${TMPDIR:-/tmp}
    [ -n "$base" ] && [ -d "$base" ] || return 1
    base_phys=$(cd "$base" && pwd -P) || return 1
    case "$phys/" in
        "$base_phys"/*) return 0 ;;
        *) return 1 ;;
    esac
}

here="$(cd "$(dirname "$0")" && pwd)"
pr=${1:-$here/publish-release.sh}
d=$(mktemp -d) || { echo "FAIL publish-release-check: mktemp -d failed" >&2; exit 1; }
require_safe_tmpdir "$d" || { echo "FAIL publish-release-check: mktemp -d gave an unsafe directory ('$d')" >&2; exit 1; }
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/bin" || exit 1
cat > "$d/bin/gh" <<'STUB'
#!/bin/bash
{
    printf '[%s]' "$@"
    printf ' GH_REPO=[%s]' "${GH_REPO-}"
    if [ "${GH_LOG_PWD:-}" = 1 ]; then printf ' CWD=[%s]' "$(pwd -P)"; fi
    printf '\n'
} >> "$GH_LOG"
exit "${GH_RC:-0}"
STUB
cat > "$d/bin/date" <<'STUB'
#!/bin/bash
# +%F is the fixed test day. -u fails when DATE_U_FAIL=1. Everything else is /bin/date.
if [ "${DATE_U_FAIL:-}" = 1 ]; then
    for a in "$@"; do
        if [ "$a" = "-u" ]; then exit 1; fi
    done
fi
for a in "$@"; do
    if [ "$a" = "+%F" ]; then
        if [ -n "${DATE_CALLS:-}" ]; then
            parent=$(ps -ww -o args= -p "$PPID" 2>/dev/null || echo missing)
            printf 'TZ=%s parent=%s\n' "${TZ-unset}" "$parent" >> "$DATE_CALLS"
        fi
        printf '%s\n' "${DATE_FIXED:-2026-12-15}"
        exit 0
    fi
done
exec /bin/date "$@"
STUB
chmod +x "$d/bin/gh" || { echo "FAIL publish-release-check: could not make the gh stub executable" >&2; exit 1; }
chmod +x "$d/bin/date" || { echo "FAIL publish-release-check: could not make the date stub executable" >&2; exit 1; }
SAFE_PATH="$d/bin:/usr/bin:/bin"
[ "$(PATH=$SAFE_PATH command -v gh)" = "$d/bin/gh" ] || { echo "FAIL publish-release-check: gh does not resolve to the stub" >&2; exit 1; }
[ "$(PATH=$SAFE_PATH command -v date)" = "$d/bin/date" ] || { echo "FAIL publish-release-check: date does not resolve to the stub" >&2; exit 1; }
bad=0
STUB_TODAY=2026-12-15
STUB_TOMORROW=$(/bin/date -j -f %Y-%m-%d -v+1d "$STUB_TODAY" +%Y-%m-%d) || { echo "FAIL publish-release-check: could not compute tomorrow" >&2; exit 1; }
# mkrepo <name> <tag-date-of-0.9.14> [working-tree-date-of-0.9.14]
# The tagged CHANGELOG: 0.9.14 dated $2, 0.9.15 dated the stub today, 0.9.16 dated the next day
# (no 0.9.17 section). A missing lib is not a copy failure: the unfixed wrapper does not source one.
mkrepo() {
    local r="$d/$1"
    mkdir -p "$r/Scripts" && cp "$pr" "$r/Scripts/publish-release.sh" && cp "$here/changelog-section.sh" "$r/Scripts/" || { echo "FAIL mkrepo $1" >&2; return 1; }
    if [ -f "$here/changelog-date-lib.sh" ]; then
        cp "$here/changelog-date-lib.sh" "$r/Scripts/changelog-date-lib.sh" || { echo "FAIL mkrepo $1: lib" >&2; return 1; }
    fi
    printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n\n## [0.9.15] - %s\n\n- b\n\n## [0.9.16] - %s\n\n- c\n' "$2" "$STUB_TODAY" "$STUB_TOMORROW" > "$r/CHANGELOG.md"
    ( cd "$r" && git init -q . && git config user.name "Rel Tester" && git config user.email rel@example.invalid \
        && git add -A && git commit -q -m base && git tag v0.9.14 && git tag -a -m rc v0.9.15-rc1 && git tag v0.9.16-rc1 && git tag v0.9.17 ) || { echo "FAIL mkrepo $1: git" >&2; return 1; }
    if [ -n "${3:-}" ]; then
        printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n' "$3" > "$r/CHANGELOG.md"
    fi
    printf '%s\n' "$r"
}
GHA='[release][edit][v0.9.14][--repo][d4rkwyng/tankard][--draft=false] GH_REPO=[]'
GHA_RC='[release][edit][v0.9.15-rc1][--repo][d4rkwyng/tankard][--draft=false] GH_REPO=[]'
# run <label> <want-rc> <want-gh-log ("" = never called)> <repo> [env ...] -- <args...>
run() {
    local label=$1 wrc=$2 wlog=$3 repo=$4; shift 4
    local envs=()
    while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
    [ "${1:-}" = "--" ] || { echo "FAIL $label (harness: missing --)"; bad=$((bad + 1)); return; }
    shift
    : > "$d/gh.log"
    rm -f "$repo/release-overrides.log"
    local out rc log
    out=$(env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" ${envs[@]+"${envs[@]}"} bash "$repo/Scripts/publish-release.sh" "$@" 2>&1); rc=$?
    log=$(cat "$d/gh.log" 2>/dev/null || true)
    if [ "$rc" = "$wrc" ] && [ "$log" = "$wlog" ]; then echo "ok   $label (exit $rc, gh: [${log:-never called}])"
    else echo "FAIL $label (exit $rc want $wrc; gh: [$log] want [$wlog]; output: $out)"; bad=$((bad + 1)); fi
}
nolog() { # label repo
    if [ ! -e "$2/release-overrides.log" ]; then echo "ok   $1: no override log written"
    else echo "FAIL $1: a log line was written: $(cat "$2/release-overrides.log")"; bad=$((bad + 1)); fi
}

# --- the date gate, reading the tag. The clock is the stub, not an env var. ---
r1=$(mkrepo r1 "$STUB_TOMORROW") || exit 1
run "tag dated $STUB_TOMORROW, clock $STUB_TODAY: refused, gh never called" 1 "" "$r1" -- 0.9.14
nolog "refused" "$r1"
r2=$(mkrepo r2 "$STUB_TOMORROW" "$STUB_TODAY") || exit 1
run "(a) tag says $STUB_TOMORROW, working tree says $STUB_TODAY: refused (reads the tag)" 1 "" "$r2" -- 0.9.14
r3=$(mkrepo r3 "$STUB_TODAY" "$STUB_TOMORROW") || exit 1
run "tag says $STUB_TODAY, working tree says $STUB_TOMORROW: publishes (reads the tag)" 0 "$GHA" "$r3" -- 0.9.14
nolog "(d) matching date" "$r3"
run "a leading v is dropped, same gh args" 0 "$GHA" "$r3" -- v0.9.14
run "rc tag whose base is dated today: publishes the rc tag" 0 "$GHA_RC" "$r3" -- 0.9.15-rc1
run "rc tag whose base is dated tomorrow: refused, gh never called" 1 "" "$r3" -- 0.9.16-rc1
run "a missing tag: refused (1), gh never called" 1 "" "$r3" -- 0.9.99
run "a tag whose CHANGELOG has no heading for the version: refused (1)" 1 "" "$r3" -- 0.9.17
run "not a version: exit 2, gh never called" 2 "" "$r3" -- "0.9.14; rm"
run "trailing hyphen is not a version: exit 2" 2 "" "$r3" -- "0.9.14-"
run "rc suffix with another version: exit 2" 2 "" "$r3" -- "0.9.14-rc1-0.9.13"
run "gh failing fails the publish with gh's exit code" 3 "$GHA" "$r3" GH_RC=3 -- 0.9.14

# --- T3 (--repo): explicit repo, and an inherited GH_REPO is not passed ---
run "T3 (--repo): gh log has --repo d4rkwyng/tankard and an inherited GH_REPO is not passed" 0 "$GHA" "$r3" GH_REPO=someone/else -- 0.9.14

# --- (b) the escape hatch ---
run "(b) mismatch with --date-mismatch-ok: gh called with the exact args" 0 "$GHA" "$r1" -- --date-mismatch-ok "HK-47 OK 2026-12-15: changelog date typo, tag stays" 0.9.14
: > "$d/gh.log"; rm -f "$r1/release-overrides.log"
env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" bash "$r1/Scripts/publish-release.sh" --date-mismatch-ok "HK-47 OK 2026-12-15: changelog date typo, tag stays" 0.9.14 > "$d/ov.out" 2>&1
line=$(cat "$r1/release-overrides.log" 2>/dev/null); nl=$(grep -c . "$r1/release-overrides.log" 2>/dev/null || true)
re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z version=0\.9\.14 tag-date=2026-12-16 today=2026-12-15 reason="HK-47 OK 2026-12-15: changelog date typo, tag stays" user="Rel Tester"$'
if [ "$nl" = 1 ] && [[ $line =~ $re ]]; then echo "ok   (b) exactly one log line with time, version, tag date, today, reason and user: $line"
else echo "FAIL (b) log line wrong ($nl lines): [$line]"; bad=$((bad + 1)); fi
if grep -q "dates 0.9.14 2026-12-16\|DATE MISMATCH OVERRIDDEN" "$d/ov.out" && grep -q "2026-12-16" "$d/ov.out" && grep -q "2026-12-15" "$d/ov.out"; then echo "ok   (b) the mismatch is still printed (heading date vs today)"; else echo "FAIL (b) the mismatch was not printed: $(cat "$d/ov.out")"; bad=$((bad + 1)); fi
run "(c) --date-mismatch-ok with an empty reason: exit 2, gh never called" 2 "" "$r1" -- --date-mismatch-ok "" 0.9.14
nolog "(c) empty reason" "$r1"
run "(c) a blank (spaces) reason: exit 2, gh never called" 2 "" "$r1" -- --date-mismatch-ok "   " 0.9.14
nolog "(c) blank reason" "$r1"
run "(c) --date-mismatch-ok with no value: exit 2" 2 "" "$r1" -- 0.9.14 --date-mismatch-ok
nolog "(c) no value" "$r1"
run "(c) --date-mismatch-ok alone: exit 2" 2 "" "$r1" -- --date-mismatch-ok
nolog "(c) alone" "$r1"
run "a two-line reason: exit 2" 2 "" "$r1" -- --date-mismatch-ok $'a\nb' 0.9.14
nolog "two-line reason" "$r1"
run "--date-mismatch-ok does not bypass a missing tag" 1 "" "$r1" -- --date-mismatch-ok "x" 0.9.99
nolog "missing tag with the flag" "$r1"
run "--date-mismatch-ok does not bypass a missing heading" 1 "" "$r1" -- --date-mismatch-ok "x" 0.9.17
nolog "missing heading with the flag" "$r1"
run "--date-mismatch-ok with a matching date: publishes, nothing to override" 0 "$GHA" "$r3" -- --date-mismatch-ok "x" 0.9.14
nolog "matching date with the flag" "$r3"

# A real leap day is a mismatch, so the override may publish it. An invalid date must not take this path.
rleap=$(mkrepo rleap 2028-02-29) || exit 1
run "2028-02-29 is a real mismatch and --date-mismatch-ok publishes" 0 "$GHA" "$rleap" -- --date-mismatch-ok "HK-47 OK leap-day heading stays" 0.9.14
if [ -f "$rleap/release-overrides.log" ] && grep -q 'tag-date=2028-02-29' "$rleap/release-overrides.log"; then
    echo "ok   2028-02-29 override logged the heading date"
else
    echo "FAIL 2028-02-29 override log: $(cat "$rleap/release-overrides.log" 2>/dev/null)"; bad=$((bad + 1))
fi

# --- T1 (seam gone): the old env seam must not publish a heading dated tomorrow ---
: > "$d/gh.log"; rm -f "$r1/release-overrides.log"
out=$(env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" CHANGELOG_TODAY="$STUB_TOMORROW" PUBLISH_RELEASE_TEST=1 bash "$r1/Scripts/publish-release.sh" 0.9.14 2>&1); rc=$?
if [ "$rc" != 0 ] && [ ! -s "$d/gh.log" ]; then
    echo "ok   T1 (seam gone): CHANGELOG_TODAY=$STUB_TOMORROW and PUBLISH_RELEASE_TEST=1 still refused, gh never called"
else
    echo "FAIL T1 (seam gone): exit $rc gh=[$(cat "$d/gh.log" 2>/dev/null)] output: $out"; bad=$((bad + 1))
fi
nolog "T1" "$r1"

# --- T2 (calendar): invalid headings stay exit 1 under --date-mismatch-ok ---
for sample in 2026-13-45 2026-02-30 2026-04-31 2026-00-10 2027-02-29; do
    rb=$(mkrepo "rbad-$sample" "$sample") || exit 1
    run "T2 (calendar): $sample with --date-mismatch-ok: exit 1, gh never called" 1 "" "$rb" -- --date-mismatch-ok "HK-47 OK calendar" 0.9.14
    nolog "T2 $sample" "$rb"
done

# --- T4 (cwd): gh's physical cwd is the wrapper's repo, not the caller's ---
other="$d/t4-other"
mkdir -p "$other" || exit 1
git init -q "$other" || exit 1
: > "$d/gh.log"
( cd "$other" && env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" GH_LOG_PWD=1 bash "$r3/Scripts/publish-release.sh" 0.9.14 ) >"$d/t4.out" 2>&1; rc=$?
want=$(cd "$r3" && pwd -P)
got=$(sed -n 's/.*CWD=\[\(.*\)\]/\1/p' "$d/gh.log")
if [ "$rc" = 0 ] && [ -n "$got" ] && [ "$got" = "$want" ]; then
    echo "ok   T4 (cwd): gh ran in the wrapper repo ($got)"
else
    echo "FAIL T4 (cwd): exit $rc cwd=[$got] want [$want] gh=[$(cat "$d/gh.log" 2>/dev/null)] output: $(cat "$d/t4.out")"; bad=$((bad + 1))
fi

# --- T6 (tag SHA): a plain ref must not hide the tag's commit ---
r6=$(mkrepo r6 "$STUB_TODAY") || exit 1
today_sha=$(git -C "$r6" rev-parse HEAD) || exit 1
printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n\n## [0.9.15] - %s\n\n- b\n\n## [0.9.16] - %s\n\n- c\n' "$STUB_TOMORROW" "$STUB_TODAY" "$STUB_TOMORROW" > "$r6/CHANGELOG.md"
git -C "$r6" add -A && git -C "$r6" commit -q -m tomorrow || exit 1
git -C "$r6" tag -f v0.9.14 || exit 1
git -C "$r6" update-ref refs/v0.9.14 "$today_sha" || exit 1
tag_sha=$(git -C "$r6" rev-parse 'refs/tags/v0.9.14^{commit}') || exit 1
plain_sha=$(git -C "$r6" rev-parse 'refs/v0.9.14') || exit 1
if [ "$tag_sha" = "$plain_sha" ]; then echo "FAIL T6 setup: tag and plain ref are the same commit"; bad=$((bad + 1)); fi
run "T6 (tag SHA): plain ref is today, tag is tomorrow: refused, gh never called" 1 "" "$r6" -- 0.9.14

# --- T7 (tmp guard): a mktemp that prints the checkout must not be used or deleted ---
r7=$(mkrepo r7 "$STUB_TODAY") || exit 1
cp "$r7/CHANGELOG.md" "$d/t7-before" || exit 1
mkdir -p "$d/bin-mktemp" || exit 1
cat > "$d/bin-mktemp/mktemp" <<EOF
#!/bin/bash
printf '%s\n' "$r7"
EOF
chmod +x "$d/bin-mktemp/mktemp" || exit 1
: > "$d/gh.log"
out=$(env PATH="$d/bin-mktemp:$SAFE_PATH" GH_LOG="$d/gh.log" bash "$r7/Scripts/publish-release.sh" 0.9.14 2>&1); rc=$?
if [ "$rc" != 0 ] && [ ! -s "$d/gh.log" ] && [ -f "$r7/CHANGELOG.md" ] && cmp -s "$r7/CHANGELOG.md" "$d/t7-before"; then
    echo "ok   T7 (tmp guard): mktemp of the checkout was refused, CHANGELOG.md unchanged, gh never called"
else
    echo "FAIL T7 (tmp guard): exit $rc gh=[$(cat "$d/gh.log" 2>/dev/null)] changelog-exists=$([ -f "$r7/CHANGELOG.md" ] && echo yes || echo no) output: $out"; bad=$((bad + 1))
fi

# --- T8 (no exec / cleanup): TMPDIR is empty after success and after refusal ---
# macOS `mktemp -d` ignores TMPDIR (it prefers _CS_DARWIN_USER_TEMP_DIR), so a
# stub creates the directory inside the harness TMPDIR and prints that path.
# `exec gh` skips the EXIT trap and leaves the directory behind.
mkdir -p "$d/bin-t8" || exit 1
cat > "$d/bin-t8/mktemp" <<'EOF'
#!/bin/bash
base=${TMPDIR:-/tmp}
created=$(/usr/bin/mktemp -d "$base/t8.XXXXXX") || exit 1
printf '%s\n' "$created"
EOF
chmod +x "$d/bin-t8/mktemp" || exit 1
t8_run() { # label owned want-rc repo args...
    local label=$1 owned=$2 wrc=$3 repo=$4; shift 4
    rm -rf "$owned"; mkdir -p "$owned" || return 1
    : > "$d/gh.log"
    local out rc left
    out=$(env PATH="$d/bin-t8:$SAFE_PATH" TMPDIR="$owned" GH_LOG="$d/gh.log" bash "$repo/Scripts/publish-release.sh" "$@" 2>&1); rc=$?
    left=$(ls -A "$owned")
    if [ "$rc" = "$wrc" ] && [ -z "$left" ] && { { [ "$wrc" = 0 ] && [ -s "$d/gh.log" ]; } || { [ "$wrc" != 0 ] && [ ! -s "$d/gh.log" ]; }; }; then
        echo "ok   T8 (no exec / cleanup): $label (exit $rc, TMPDIR empty)"
    else
        echo "FAIL T8 (no exec / cleanup): $label (exit $rc want $wrc; leftover=[$left]; gh=[$(cat "$d/gh.log" 2>/dev/null)]; output: $out)"; bad=$((bad + 1))
    fi
}
t8_run "after a successful publish" "$d/t8-ok" 0 "$r3" 0.9.14
t8_run "after a refusal" "$d/t8-no" 1 "$r1" 0.9.14

# --- T9 (name / reason / timestamp) ---
rname=$(mkrepo rname "$STUB_TOMORROW") || exit 1
git -C "$rname" config user.name "$(printf 'Rel\nTester')" || exit 1
: > "$d/gh.log"; rm -f "$rname/release-overrides.log"
out=$(env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" bash "$rname/Scripts/publish-release.sh" --date-mismatch-ok "HK-47 OK name has a newline" 0.9.14 2>&1); rc=$?
if [ "$rc" = 1 ] && [ ! -s "$d/gh.log" ] && [ ! -e "$rname/release-overrides.log" ]; then
    echo "ok   T9 (name/reason/timestamp): git user.name with a newline refused, nothing logged, gh never called"
else
    echo "FAIL T9 user.name newline (exit $rc gh=[$(cat "$d/gh.log" 2>/dev/null)] log=$(cat "$rname/release-overrides.log" 2>/dev/null) output: $out)"; bad=$((bad + 1))
fi
run "T9 (name/reason/timestamp): date -u failure refused, gh never called" 1 "" "$r1" DATE_U_FAIL=1 -- --date-mismatch-ok "HK-47 OK timestamp" 0.9.14
nolog "T9 date -u" "$r1"
run "T9 (name/reason/timestamp): a reason starting with - refused, gh never called" 2 "" "$r1" -- --date-mismatch-ok "-HK-47 OK" 0.9.14
nolog "T9 dash reason" "$r1"
run "T9 (name/reason/timestamp): a reason that is a version refused, gh never called" 2 "" "$r1" -- --date-mismatch-ok "0.9.14" 0.9.14
nolog "T9 version reason" "$r1"
run "T9 (name/reason/timestamp): a v-prefixed version reason refused, gh never called" 2 "" "$r1" -- --date-mismatch-ok "v0.9.14" 0.9.14
nolog "T9 v-version reason" "$r1"
run "T9 (name/reason/timestamp): --date-mismatch-ok twice refused, gh never called" 2 "" "$r1" -- --date-mismatch-ok "HK-47 OK one" --date-mismatch-ok "HK-47 OK two" 0.9.14
nolog "T9 doubled flag" "$r1"
run "T9 (name/reason/timestamp): a reason with a control character refused, gh never called" 2 "" "$r1" -- --date-mismatch-ok $'HK-47 OK\001more' 0.9.14
nolog "T9 control reason" "$r1"

# --- T10 (single clock read): the wrapper itself, once, TZ=America/Boise ---
: > "$d/calls"; : > "$d/gh.log"
env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" DATE_CALLS="$d/calls" bash "$r3/Scripts/publish-release.sh" 0.9.14 >/dev/null 2>&1; rc=$?
ncalls=$(grep -c . "$d/calls" 2>/dev/null || true)
call=$(cat "$d/calls" 2>/dev/null || true)
if [ "$rc" = 0 ] && [ "$ncalls" = 1 ] && printf '%s\n' "$call" | grep -q 'TZ=America/Boise' && printf '%s\n' "$call" | grep -q 'publish-release.sh'; then
    echo "ok   T10 (single clock read): one +%F call, TZ=America/Boise, from publish-release.sh"
else
    echo "FAIL T10 (single clock read): exit $rc calls=$ncalls log=[$call]"; bad=$((bad + 1))
fi

# The next two spawn this script. A child must not spawn them again.
if [ "${GATE_CHECK_CHILD:-}" != 1 ]; then
    # --- T5 (GIT_*): a hostile git environment must not add commits or tags to the decoy ---
    decoy="$d/t5-decoy"
    mkdir -p "$decoy" || exit 1
    git init -q "$decoy" || exit 1
    git -C "$decoy" config user.email decoy@example.invalid || exit 1
    git -C "$decoy" config user.name Decoy || exit 1
    echo decoy > "$decoy/file"
    git -C "$decoy" add -A && git -C "$decoy" commit -q -m one || exit 1
    env GIT_DIR="$decoy/.git" GIT_WORK_TREE="$decoy" GIT_INDEX_FILE="$decoy/.git/index" GATE_CHECK_CHILD=1 \
        bash "$here/publish-release-check.sh" >"$d/t5.out" 2>&1
    t5rc=$?
    n=$(git -C "$decoy" rev-list --count HEAD 2>/dev/null || echo missing)
    tags=$(git -C "$decoy" tag 2>/dev/null || true)
    # The child must also pass: without the unset it cannot build its fixtures (mkrepo fails) even when the decoy survives.
    if [ "$n" = 1 ] && [ -z "$tags" ] && [ "$t5rc" = 0 ] && grep -q 'publish-release-check: all passed' "$d/t5.out"; then
        echo "ok   T5 (GIT_*): decoy still has 1 commit and no tags, and the child run passed"
    else
        echo "FAIL T5 (GIT_*): commits=$n tags=[$tags] child exit $t5rc: $(tail -2 "$d/t5.out" | tr '\n' ' ')"; bad=$((bad + 1))
    fi

    # --- T11 (mkrepo failure): a git that cannot commit aborts; nothing at the filesystem root is touched ---
    realgit=$(command -v git) || { echo "FAIL T11: no git on PATH" >&2; exit 1; }
    mkdir -p "$d/bin-git" || exit 1
    cat > "$d/bin-git/git" <<'EOF'
#!/bin/bash
for a in "$@"; do
    if [ "$a" = "commit" ]; then
        echo "stub git: refusing commit" >&2
        exit 1
    fi
done
exec "$REALGIT" "$@"
EOF
    chmod +x "$d/bin-git/git" || exit 1
    had_log=0; [ -e /release-overrides.log ] && had_log=1
    had_scripts=0; [ -d /Scripts ] && had_scripts=1
    had_changelog=0; [ -e /CHANGELOG.md ] && had_changelog=1
    env GATE_CHECK_CHILD=1 REALGIT="$realgit" PATH="$d/bin-git:/usr/bin:/bin" \
        bash -x "$here/publish-release-check.sh" >"$d/t11.out" 2>&1; rc=$?
    touched=0
    if grep -E '(^|[[:space:]"'\''])/(release-overrides\.log|Scripts/|CHANGELOG\.md)' "$d/t11.out" >/dev/null; then touched=1; fi
    if [ "$had_log" = 0 ] && [ -e /release-overrides.log ]; then touched=1; fi
    if [ "$had_scripts" = 0 ] && [ -d /Scripts ]; then touched=1; fi
    if [ "$had_changelog" = 0 ] && [ -e /CHANGELOG.md ]; then touched=1; fi
    if [ "$rc" != 0 ] && grep -q 'FAIL mkrepo' "$d/t11.out" && [ "$touched" = 0 ]; then
        echo "ok   T11 (mkrepo failure): harness exited $rc with a FAIL line and did not touch the filesystem root"
    else
        echo "FAIL T11 (mkrepo failure): exit $rc touched=$touched output: $(grep -E 'FAIL mkrepo|release-overrides|/Scripts/|/CHANGELOG' "$d/t11.out" | head -n 20)"; bad=$((bad + 1))
    fi
fi

[ "$bad" = 0 ] && echo "publish-release-check: all passed" || echo "publish-release-check: $bad FAILED" >&2
exit "$bad"
