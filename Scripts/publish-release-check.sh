#!/bin/bash
# Scripts/publish-release-check.sh: publish-release.sh reads CHANGELOG.md from the TAG, must not call gh
# when the tag's date is not today (Boise), calls `gh release edit v<ver> --draft=false` exactly when it
# is, and lets --date-mismatch-ok "<reason>" through only for a date mismatch, with a log line.
# Each case runs in a throwaway git repo with tags (the scripts are copied into it, so "the repo" is
# the temp one). gh is a stub on PATH that logs each argument in its own []; PATH is the stub dir plus
# system dirs, so a real gh can never run. "Now" is CHANGELOG_TODAY, honoured only with
# PUBLISH_RELEASE_TEST=1 (set only here).
#
#   Scripts/publish-release-check.sh [path/to/publish-release.sh]
set -u
here="$(cd "$(dirname "$0")" && pwd)"
pr=${1:-$here/publish-release.sh}
d=$(mktemp -d) || { echo "FAIL publish-release-check: mktemp -d failed" >&2; exit 1; }
[ -n "$d" ] && [ -d "$d" ] || { echo "FAIL publish-release-check: mktemp -d gave no directory ('$d')" >&2; exit 1; }
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/bin" || exit 1
cat > "$d/bin/gh" <<'STUB'
#!/bin/bash
{ printf '[%s]' "$@"; printf ' GH_REPO=[%s]\n' "${GH_REPO-}"; } >> "$GH_LOG"
exit "${GH_RC:-0}"
STUB
chmod +x "$d/bin/gh" || { echo "FAIL publish-release-check: could not make the gh stub executable" >&2; exit 1; }
SAFE_PATH="$d/bin:/usr/bin:/bin"
[ "$(PATH=$SAFE_PATH command -v gh)" = "$d/bin/gh" ] || { echo "FAIL publish-release-check: gh does not resolve to the stub" >&2; exit 1; }
bad=0
n=0
# mkrepo <name> <tag-date-of-0.9.14> [working-tree-date-of-0.9.14]
# The tagged CHANGELOG: 0.9.14 dated $2, 0.9.15 dated 2026-12-15, 0.9.16 dated 2026-12-16 (no 0.9.17 section).
mkrepo() {
    local r="$d/$1"
    mkdir -p "$r/Scripts" && cp "$pr" "$r/Scripts/publish-release.sh" && cp "$here/changelog-section.sh" "$r/Scripts/" || { echo "FAIL mkrepo $1" >&2; exit 1; }
    printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n\n## [0.9.15] - 2026-12-15\n\n- b\n\n## [0.9.16] - 2026-12-16\n\n- c\n' "$2" > "$r/CHANGELOG.md"
    ( cd "$r" && git init -q . && git config user.name "Rel Tester" && git config user.email rel@example.invalid \
        && git add -A && git commit -q -m base && git tag v0.9.14 && git tag -a -m rc v0.9.15-rc1 && git tag v0.9.16-rc1 && git tag v0.9.17 ) || { echo "FAIL mkrepo $1: git" >&2; exit 1; }
    if [ -n "${3:-}" ]; then
        printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n' "$3" > "$r/CHANGELOG.md"   # the working tree differs from the tag, uncommitted
    fi
    echo "$r"
}
GHA='[release][edit][v0.9.14][--draft=false] GH_REPO=[]'
# run <label> <want-rc> <want-gh-log ("" = never called)> <repo> <today> [env ...] -- <args...>
run() {
    local label=$1 wrc=$2 wlog=$3 repo=$4 today=$5; shift 5
    local envs=(); while [ "$1" != "--" ]; do envs+=("$1"); shift; done; shift
    : > "$d/gh.log"; rm -f "$repo/release-overrides.log"
    local out rc log
    out=$(env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" PUBLISH_RELEASE_TEST=1 CHANGELOG_TODAY="$today" ${envs[@]+"${envs[@]}"} bash "$repo/Scripts/publish-release.sh" "$@" 2>&1); rc=$?
    log=$(cat "$d/gh.log")
    if [ "$rc" = "$wrc" ] && [ "$log" = "$wlog" ]; then echo "ok   $label (exit $rc, gh: [${log:-never called}])"
    else echo "FAIL $label (exit $rc want $wrc; gh: [$log] want [$wlog]; output: $out)"; bad=$((bad + 1)); fi
}
nolog() { # label repo
    if [ ! -e "$2/release-overrides.log" ]; then echo "ok   $1: no override log written"; else echo "FAIL $1: a log line was written: $(cat "$2/release-overrides.log")"; bad=$((bad + 1)); fi
}

# --- the date gate, reading the tag
r1=$(mkrepo r1 2026-12-16)
run "tag dated 2026-12-16, published 2026-12-15: refused, gh never called" 1 "" "$r1" 2026-12-15 -- 0.9.14
nolog "refused" "$r1"
# (a) the tag has the wrong date, the working tree the right one: it reads the TAG
r2=$(mkrepo r2 2026-12-16 2026-12-15)
run "(a) tag says 2026-12-16, working tree says 2026-12-15: refused (reads the tag)" 1 "" "$r2" 2026-12-15 -- 0.9.14
# and the reverse: the tag is right, the working tree is wrong -> publishes
r3=$(mkrepo r3 2026-12-15 2026-12-16)
run "tag says 2026-12-15, working tree says 2026-12-16: publishes (reads the tag)" 0 "$GHA" "$r3" 2026-12-15 -- 0.9.14
# (d) a matching date writes no log line
nolog "(d) matching date" "$r3"
run "a leading v is dropped, same gh args" 0 "$GHA" "$r3" 2026-12-15 -- v0.9.14
run "rc tag whose base is dated today: publishes the rc tag" 0 '[release][edit][v0.9.15-rc1][--draft=false] GH_REPO=[]' "$r3" 2026-12-15 -- 0.9.15-rc1
run "rc tag whose base is dated tomorrow: refused, gh never called" 1 "" "$r3" 2026-12-15 -- 0.9.16-rc1
run "a missing tag: refused (1), gh never called" 1 "" "$r3" 2026-12-15 -- 0.9.99
run "a tag whose CHANGELOG has no heading for the version: refused (1)" 1 "" "$r3" 2026-12-15 -- 0.9.17
run "not a version: exit 2, gh never called" 2 "" "$r3" 2026-12-15 -- "0.9.14; rm"
run "trailing hyphen is not a version: exit 2" 2 "" "$r3" 2026-12-15 -- "0.9.14-"
run "rc suffix with another version: exit 2" 2 "" "$r3" 2026-12-15 -- "0.9.14-rc1-0.9.13"
run "gh failing fails the publish with gh's exit code" 3 "$GHA" "$r3" 2026-12-15 GH_RC=3 -- 0.9.14
run "an inherited GH_REPO is not passed to gh" 0 "$GHA" "$r3" 2026-12-15 GH_REPO=someone/else -- 0.9.14

# --- (b) the escape hatch
run "(b) mismatch with --date-mismatch-ok: gh called with the exact args" 0 "$GHA" "$r1" 2026-12-15 -- --date-mismatch-ok "HK-47 OK 2026-12-15: changelog date typo, tag stays" 0.9.14
# run() deletes the log first, so rerun once to inspect the line this call writes
: > "$d/gh.log"; rm -f "$r1/release-overrides.log"
env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" PUBLISH_RELEASE_TEST=1 CHANGELOG_TODAY=2026-12-15 bash "$r1/Scripts/publish-release.sh" --date-mismatch-ok "HK-47 OK 2026-12-15: changelog date typo, tag stays" 0.9.14 > "$d/ov.out" 2>&1
line=$(cat "$r1/release-overrides.log" 2>/dev/null); nl=$(grep -c . "$r1/release-overrides.log" 2>/dev/null)
re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z version=0\.9\.14 tag-date=2026-12-16 today=2026-12-15 reason="HK-47 OK 2026-12-15: changelog date typo, tag stays" user="Rel Tester"$'
if [ "$nl" = 1 ] && [[ $line =~ $re ]]; then echo "ok   (b) exactly one log line with time, version, tag date, today, reason and user: $line"
else echo "FAIL (b) log line wrong ($nl lines): [$line]"; bad=$((bad + 1)); fi
if grep -q "dates 0.9.14 2026-12-16\|DATE MISMATCH OVERRIDDEN" "$d/ov.out" && grep -q "2026-12-16" "$d/ov.out" && grep -q "2026-12-15" "$d/ov.out"; then echo "ok   (b) the mismatch is still printed (heading date vs today)"; else echo "FAIL (b) the mismatch was not printed: $(cat "$d/ov.out")"; bad=$((bad + 1)); fi
# (c) an empty reason
run "(c) --date-mismatch-ok with an empty reason: exit 2, gh never called" 2 "" "$r1" 2026-12-15 -- --date-mismatch-ok "" 0.9.14
nolog "(c) empty reason" "$r1"
run "(c) a blank (spaces) reason: exit 2, gh never called" 2 "" "$r1" 2026-12-15 -- --date-mismatch-ok "   " 0.9.14
nolog "(c) blank reason" "$r1"
run "(c) --date-mismatch-ok with no value: exit 2" 2 "" "$r1" 2026-12-15 -- 0.9.14 --date-mismatch-ok
nolog "(c) no value" "$r1"
run "a two-line reason: exit 2" 2 "" "$r1" 2026-12-15 -- --date-mismatch-ok $'a\nb' 0.9.14
# the hatch covers ONLY a date mismatch
run "--date-mismatch-ok does not bypass a missing tag" 1 "" "$r1" 2026-12-15 -- --date-mismatch-ok "x" 0.9.99
run "--date-mismatch-ok does not bypass a missing heading" 1 "" "$r1" 2026-12-15 -- --date-mismatch-ok "x" 0.9.17
nolog "missing heading with the flag" "$r1"
run "--date-mismatch-ok with a matching date: publishes, nothing to override" 0 "$GHA" "$r3" 2026-12-15 -- --date-mismatch-ok "x" 0.9.14
nolog "matching date with the flag" "$r3"
# CHANGELOG_TODAY is ignored in a real publish: the tag is dated tomorrow, the override says it is today
tomorrow=$(TZ=America/Boise date -v+1d +%F 2>/dev/null || TZ=America/Boise date -d tomorrow +%F)
r4=$(mkrepo r4 "$tomorrow")
: > "$d/gh.log"
env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" CHANGELOG_TODAY="$tomorrow" bash "$r4/Scripts/publish-release.sh" 0.9.14 >/dev/null 2>&1; rc=$?
if [ "$rc" = 1 ] && [ ! -s "$d/gh.log" ]; then echo "ok   CHANGELOG_TODAY is ignored in a real publish (refused, gh never called)"; else echo "FAIL a real publish honoured CHANGELOG_TODAY (exit $rc, gh: $(cat "$d/gh.log"))"; bad=$((bad + 1)); fi
[ "$bad" = 0 ] && echo "publish-release-check: all passed" || echo "publish-release-check: $bad FAILED" >&2
exit "$bad"
