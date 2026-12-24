#!/bin/bash
# Scripts/publish-release-check.sh: publish-release.sh reads CHANGELOG.md from the
# tag's commit (no temp directory, no replace refs), refuses unless that heading is
# a real America/Boise today, and only then runs
# `gh release edit <tag> --repo github.com/d4rkwyng/tankard --draft=false` from the
# repo root. --date-mismatch-ok overrides only that real mismatch.
# No environment variable changes today's date, the repository, or the host gh uses.
# The clock is /bin/date. An operator who edits the script or the lib is out of scope.
# Each case runs in a throwaway git repo (the scripts are copied in). gh is a stub
# on PATH. Tags are dated from the real America/Boise clock this harness reads.
# PATH is the stub dir plus system dirs, so a real gh can never run.
#
#   Scripts/publish-release-check.sh [path/to/publish-release.sh]
set -u
# A child run (its own first argument, not an inherited variable) does not spawn another child.
child=0
if [ "${1:-}" = --child ]; then child=1; shift; fi
# Every inherited GIT_* (config, dir, object store, namespace) is dropped, then the
# harness pins the config its own git calls read.
while IFS= read -r v; do
    case $v in GIT_*[!A-Za-z0-9_]*) ;; GIT_*) unset "$v" ;; esac   # an exported name can hold spaces or "-"
done < <(compgen -e)
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
# Assigned again only by the case that needs them. DATE_FIXED and DATE_U_FAIL are no longer read
# (the wrapper clock is /bin/date and cannot be stubbed); they are still cleared.
unset GH_LOG GH_RC GH_LOG_PWD DATE_CALLS DATE_FIXED DATE_U_FAIL DATE_FAIL_F DATE_EMPTY_F CHANGELOG_TODAY PUBLISH_RELEASE_TEST
# An inherited name must not select a directory for cleanup.
unset gate_tmp_unguarded
d=
bad=0
die() { echo "FAIL $*" >&2; exit 1; }

here="$(cd "$(dirname "$0")" && pwd)"
pr=${1:-$here/publish-release.sh}
if [ -f "$here/check-tmp-lib.sh" ]; then
    # shellcheck source=check-tmp-lib.sh
    . "$here/check-tmp-lib.sh"
else
    echo "FAIL check_tmp_guard: $here/check-tmp-lib.sh does not exist"
    bad=$((bad + 1))
fi
d=$(mktemp -d "${TMPDIR:-/tmp}/publish-release-check.XXXXXX") || die "publish-release-check: mktemp -d failed"
if declare -F check_tmp_guard >/dev/null 2>&1 && check_tmp_guard "$d"; then
    trap 'rm -rf "$d"' EXIT
else
    echo "FAIL publish-release-check: tmp guard did not pass for '$d' (no EXIT trap installed)" >&2
    exit 1
fi
mkdir -p "$d/bin" || die "publish-release-check: mkdir bin"
cat > "$d/bin/gh" <<'STUB'
#!/bin/bash
{
    printf '[%s]' "$@"
    printf ' GH_REPO=[%s]' "${GH_REPO-}"
    printf ' GH_HOST=[%s]' "${GH_HOST-}"
    if [ "${GH_LOG_PWD:-}" = 1 ]; then printf ' CWD=[%s]' "$(pwd -P)"; fi
    printf '\n'
} >> "$GH_LOG"
exit "${GH_RC:-0}"
STUB
chmod +x "$d/bin/gh" || die "publish-release-check: could not make the gh stub executable"
SAFE_PATH="$d/bin:/usr/bin:/bin"
[ "$(PATH=$SAFE_PATH command -v gh)" = "$d/bin/gh" ] || die "publish-release-check: gh does not resolve to the stub"
# Real Boise clock. Re-read after the run; if the day changed, the results are skipped.
today=$(TZ=America/Boise /bin/date +%F) || die "publish-release-check: could not read America/Boise date"
tomorrow=$(TZ=America/Boise /bin/date -j -f %Y-%m-%d -v+1d "$today" +%Y-%m-%d) || die "publish-release-check: could not compute tomorrow"
yesterday=$(TZ=America/Boise /bin/date -j -f %Y-%m-%d -v-1d "$today" +%Y-%m-%d) || die "publish-release-check: could not compute yesterday"
# mkrepo <name> <tag-date-of-0.9.14> [working-tree-date-of-0.9.14]
# The tagged CHANGELOG: 0.9.14 dated $2, 0.9.15 dated today, 0.9.16 dated tomorrow
# (no 0.9.17 section). Setup failures exit; callers use `|| exit 1` because this
# runs inside a command substitution. A missing lib is not a copy failure: the
# wrapper sources it when it is present.
mkrepo() {
    local r="$d/$1"
    mkdir -p "$r/Scripts" || { echo "FAIL mkrepo $1: mkdir" >&2; exit 1; }
    cp "$pr" "$r/Scripts/publish-release.sh" || { echo "FAIL mkrepo $1: copy publish-release.sh" >&2; exit 1; }
    cp "$here/changelog-section.sh" "$r/Scripts/changelog-section.sh" || { echo "FAIL mkrepo $1: copy changelog-section.sh" >&2; exit 1; }
    if [ -f "$here/changelog-date-lib.sh" ]; then
        cp "$here/changelog-date-lib.sh" "$r/Scripts/changelog-date-lib.sh" || { echo "FAIL mkrepo $1: copy changelog-date-lib.sh" >&2; exit 1; }
    fi
    printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n\n## [0.9.15] - %s\n\n- b\n\n## [0.9.16] - %s\n\n- c\n' "$2" "$today" "$tomorrow" > "$r/CHANGELOG.md" || { echo "FAIL mkrepo $1: changelog" >&2; exit 1; }
    (
        cd "$r" || exit 1
        git init -q . || exit 1
        git config user.email rel@example.invalid || exit 1
        git config user.name "Rel Tester" || exit 1
        git add -A || exit 1
        git commit -q -m base || exit 1
        git tag v0.9.14 || exit 1
        git tag -a -m rc v0.9.15-rc1 || exit 1
        git tag v0.9.16-rc1 || exit 1
        git tag v0.9.17 || exit 1
    ) || { echo "FAIL mkrepo $1: git" >&2; exit 1; }
    if [ -n "${3:-}" ]; then
        printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n' "$3" > "$r/CHANGELOG.md" || { echo "FAIL mkrepo $1: working tree" >&2; exit 1; }
    fi
    printf '%s\n' "$r"
}
GHA='[release][edit][v0.9.14][--repo][github.com/d4rkwyng/tankard][--draft=false] GH_REPO=[] GH_HOST=[]'
GHA_RC='[release][edit][v0.9.15-rc1][--repo][github.com/d4rkwyng/tankard][--draft=false] GH_REPO=[] GH_HOST=[]'
# run <label> <want-rc> <want-gh-log ("" = never called)> <repo> [env ...] -- <args...>
run() {
    local label=$1 wrc=$2 wlog=$3 repo=$4; shift 4
    local envs=()
    while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
    [ "${1:-}" = "--" ] || { echo "FAIL $label (harness: missing --)"; bad=$((bad + 1)); return; }
    shift
    : > "$d/gh.log" || die "publish-release-check: gh log"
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

# --- the date gate, reading the tag. The clock is the real Boise day. ---
r1=$(mkrepo r1 "$tomorrow") || exit 1
run "tag dated $tomorrow, clock $today: refused, gh never called" 1 "" "$r1" -- 0.9.14
nolog "refused" "$r1"
rpast=$(mkrepo rpast "$yesterday") || exit 1
run "tag dated $yesterday: refused, gh never called" 1 "" "$rpast" -- 0.9.14
nolog "yesterday" "$rpast"
r2=$(mkrepo r2 "$tomorrow" "$today") || exit 1
run "(a) tag says $tomorrow, working tree says $today: refused (reads the tag)" 1 "" "$r2" -- 0.9.14
r3=$(mkrepo r3 "$today" "$tomorrow") || exit 1
run "tag says $today, working tree says $tomorrow: publishes (reads the tag)" 0 "$GHA" "$r3" -- 0.9.14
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

# --- T3 (--repo and GH_HOST): explicit host in --repo, inherited GH_REPO and GH_HOST cleared ---
run "T3 (--repo and GH_HOST): gh log has --repo github.com/d4rkwyng/tankard, GH_REPO empty, GH_HOST empty" 0 "$GHA" "$r3" GH_REPO=someone/else GH_HOST=ghe.example.com -- 0.9.14

# --- (b) the escape hatch ---
run "(b) mismatch with --date-mismatch-ok: gh called with the exact args" 0 "$GHA" "$r1" -- --date-mismatch-ok "maintainer OK 2026-12-15: changelog date typo, tag stays" 0.9.14
: > "$d/gh.log" || die "publish-release-check: gh log"
rm -f "$r1/release-overrides.log"
env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" bash "$r1/Scripts/publish-release.sh" --date-mismatch-ok "maintainer OK 2026-12-15: changelog date typo, tag stays" 0.9.14 > "$d/ov.out" 2>&1
line=$(cat "$r1/release-overrides.log" 2>/dev/null); nl=$(grep -c . "$r1/release-overrides.log" 2>/dev/null || true)
re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z version=0\.9\.14 tag-date='"$tomorrow"' today='"$today"' reason="maintainer OK 2026-12-15: changelog date typo, tag stays" user="Rel Tester"$'
if [ "$nl" = 1 ] && [[ $line =~ $re ]]; then echo "ok   (b) exactly one log line with time, version, tag date, today, reason and user: $line"
else echo "FAIL (b) log line wrong ($nl lines): [$line]"; bad=$((bad + 1)); fi
if grep -q "DATE MISMATCH OVERRIDDEN" "$d/ov.out" && grep -q "$tomorrow" "$d/ov.out" && grep -q "$today" "$d/ov.out"; then echo "ok   (b) the mismatch is still printed (heading date vs today)"; else echo "FAIL (b) the mismatch was not printed: $(cat "$d/ov.out")"; bad=$((bad + 1)); fi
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
rleap=$(mkrepo rleap 2024-02-29) || exit 1
run "2024-02-29 is a real mismatch and --date-mismatch-ok publishes" 0 "$GHA" "$rleap" -- --date-mismatch-ok "maintainer OK leap-day heading stays" 0.9.14
if [ -f "$rleap/release-overrides.log" ] && grep -q 'tag-date=2024-02-29' "$rleap/release-overrides.log"; then
    echo "ok   2024-02-29 override logged the heading date"
else
    echo "FAIL 2024-02-29 override log: $(cat "$rleap/release-overrides.log" 2>/dev/null)"; bad=$((bad + 1))
fi

# --- T1 (seam gone): the old env seam must not publish a heading dated tomorrow ---
: > "$d/gh.log" || die "publish-release-check: gh log"
rm -f "$r1/release-overrides.log"
out=$(env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" CHANGELOG_TODAY="$tomorrow" PUBLISH_RELEASE_TEST=1 bash "$r1/Scripts/publish-release.sh" 0.9.14 2>&1); rc=$?
if [ "$rc" != 0 ] && [ ! -s "$d/gh.log" ]; then
    echo "ok   T1 (seam gone): CHANGELOG_TODAY=$tomorrow and PUBLISH_RELEASE_TEST=1 still refused, gh never called"
else
    echo "FAIL T1 (seam gone): exit $rc gh=[$(cat "$d/gh.log" 2>/dev/null)] output: $out"; bad=$((bad + 1))
fi
nolog "T1" "$r1"

# --- T2 (calendar): invalid headings stay exit 1 under --date-mismatch-ok ---
for sample in 2026-13-45 2026-02-30 2026-04-31 2026-00-10 2027-02-29; do
    rb=$(mkrepo "rbad-$sample" "$sample") || exit 1
    run "T2 (calendar): $sample with --date-mismatch-ok: exit 1, gh never called" 1 "" "$rb" -- --date-mismatch-ok "maintainer OK calendar" 0.9.14
    nolog "T2 $sample" "$rb"
done

# --- T4 (cwd): gh's physical cwd is the wrapper's repo, not the caller's ---
other="$d/t4-other"
mkdir -p "$other" || die "T4 setup: mkdir"
git init -q "$other" || die "T4 setup: git init"
: > "$d/gh.log" || die "publish-release-check: gh log"
( cd "$other" && env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" GH_LOG_PWD=1 bash "$r3/Scripts/publish-release.sh" 0.9.14 ) >"$d/t4.out" 2>&1; rc=$?
want=$(cd "$r3" && pwd -P) || die "T4 setup: pwd"
got=$(sed -n 's/.*CWD=\[\(.*\)\]/\1/p' "$d/gh.log")
if [ "$rc" = 0 ] && [ -n "$got" ] && [ "$got" = "$want" ]; then
    echo "ok   T4 (cwd): gh ran in the wrapper repo ($got)"
else
    echo "FAIL T4 (cwd): exit $rc cwd=[$got] want [$want] gh=[$(cat "$d/gh.log" 2>/dev/null)] output: $(cat "$d/t4.out")"; bad=$((bad + 1))
fi

# --- T6 (tag SHA): a plain ref must not hide the tag's commit ---
r6=$(mkrepo r6 "$today") || exit 1
today_sha=$(git -C "$r6" rev-parse HEAD) || die "T6 setup: HEAD"
printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n\n## [0.9.15] - %s\n\n- b\n\n## [0.9.16] - %s\n\n- c\n' "$tomorrow" "$today" "$tomorrow" > "$r6/CHANGELOG.md" || die "T6 setup: changelog"
git -C "$r6" add -A || die "T6 setup: add"
git -C "$r6" commit -q -m tomorrow || die "T6 setup: commit"
git -C "$r6" tag -f v0.9.14 || die "T6 setup: tag"
git -C "$r6" update-ref refs/v0.9.14 "$today_sha" || die "T6 setup: update-ref"
tag_sha=$(git -C "$r6" rev-parse 'refs/tags/v0.9.14^{commit}') || die "T6 setup: tag sha"
plain_sha=$(git -C "$r6" rev-parse 'refs/v0.9.14') || die "T6 setup: plain ref"
if [ "$tag_sha" = "$plain_sha" ]; then die "T6 setup: tag and plain ref are the same commit"; fi
run "T6 (tag SHA): plain ref is today, tag is tomorrow: refused, gh never called" 1 "" "$r6" -- 0.9.14

# --- S9 / no temp dir (replaces T7 and T8): the wrapper never calls mktemp ---
mkdir -p "$d/bin-mktemp" || die "S9 setup: mkdir"
cat > "$d/bin-mktemp/mktemp" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >> "$d/mktemp-record"
exit 0
EOF
chmod +x "$d/bin-mktemp/mktemp" || die "S9 setup: chmod"
s9_run() { # label want-rc repo args...
    local label=$1 wrc=$2 repo=$3; shift 3
    : > "$d/mktemp-record" || die "S9 setup: record"
    : > "$d/gh.log" || die "publish-release-check: gh log"
    local out rc
    out=$(env PATH="$d/bin-mktemp:$SAFE_PATH" GH_LOG="$d/gh.log" bash "$repo/Scripts/publish-release.sh" "$@" 2>&1); rc=$?
    if [ "$rc" = "$wrc" ] && [ ! -s "$d/mktemp-record" ] && { { [ "$wrc" = 0 ] && [ -s "$d/gh.log" ]; } || { [ "$wrc" != 0 ] && [ ! -s "$d/gh.log" ]; }; }; then
        echo "ok   S9 (no mktemp): $label (exit $rc, record empty)"
    else
        echo "FAIL S9 (no mktemp): $label (exit $rc want $wrc; record=[$(cat "$d/mktemp-record" 2>/dev/null)]; gh=[$(cat "$d/gh.log" 2>/dev/null)]; output: $out)"; bad=$((bad + 1))
    fi
}
s9_run "after a successful publish" 0 "$r3" 0.9.14
s9_run "after a refusal" 1 "$r1" 0.9.14
s9_hits=$(grep -nE 'mktemp|rm -rf|trap ' "$pr" || true)
if [ -z "$s9_hits" ]; then
    echo "ok   S9: publish-release.sh has no mktemp, rm -rf, or trap"
else
    echo "FAIL S9: publish-release.sh still has mktemp, rm -rf, or trap: $s9_hits"; bad=$((bad + 1))
fi

# --- T9 (name / reason). date -u cannot be stubbed: /bin/date ignores PATH. Code check below. ---
rname=$(mkrepo rname "$tomorrow") || exit 1
git -C "$rname" config user.name "$(printf 'Rel\nTester')" || die "T9 setup: user.name"
: > "$d/gh.log" || die "publish-release-check: gh log"
rm -f "$rname/release-overrides.log"
out=$(env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" bash "$rname/Scripts/publish-release.sh" --date-mismatch-ok "maintainer OK name has a newline" 0.9.14 2>&1); rc=$?
if [ "$rc" = 1 ] && [ ! -s "$d/gh.log" ] && [ ! -e "$rname/release-overrides.log" ]; then
    echo "ok   T9 (name/reason/timestamp): git user.name with a newline refused, nothing logged, gh never called"
else
    echo "FAIL T9 user.name newline (exit $rc gh=[$(cat "$d/gh.log" 2>/dev/null)] log=$(cat "$rname/release-overrides.log" 2>/dev/null) output: $out)"; bad=$((bad + 1))
fi
# S8: a trailing newline. git config strips one on set, so the value is written as a quoted \n.
# Command substitution hides it; the wrapper must not.
rtrail=$(mkrepo rtrail "$tomorrow") || exit 1
awk 'BEGIN{done=0} {
    if (!done && $0 ~ /^[[:space:]]*name = /) {
        print "\tname = \"Rel Tester\\n\""
        done=1
        next
    }
    print
}' "$rtrail/.git/config" > "$d/rtrail.cfg" || die "S8 setup: awk"
cp "$d/rtrail.cfg" "$rtrail/.git/config" || die "S8 setup: cp config"
s8_stored=
IFS= read -r -d '' s8_stored < <(git -C "$rtrail" config -z --get user.name) || true
s8_cs=$(git -C "$rtrail" config --get user.name || true)
if [ "$s8_stored" = $'Rel Tester\n' ] && [ "$s8_cs" = "Rel Tester" ]; then
    echo "ok   S8 setup: trailing newline survives git config -z and command substitution strips it"
else
    echo "FAIL S8 setup: stored_len=${#s8_stored} cs_len=${#s8_cs}"; bad=$((bad + 1))
fi
: > "$d/gh.log" || die "publish-release-check: gh log"
rm -f "$rtrail/release-overrides.log"
out=$(env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" bash "$rtrail/Scripts/publish-release.sh" --date-mismatch-ok "maintainer OK trailing newline in user.name" 0.9.14 2>&1); rc=$?
if [ "$rc" = 1 ] && [ ! -s "$d/gh.log" ] && [ ! -e "$rtrail/release-overrides.log" ]; then
    echo "ok   S8 (trailing newline): git user.name with a trailing newline refused, nothing logged, gh never called"
else
    echo "FAIL S8 trailing newline (exit $rc gh=[$(cat "$d/gh.log" 2>/dev/null)] log=$(cat "$rtrail/release-overrides.log" 2>/dev/null) output: $out)"; bad=$((bad + 1))
fi
if grep -qF '/bin/date -u' "$pr" && grep -F -q 'could not read the UTC timestamp' "$pr"; then
    echo "ok   T9 (timestamp): /bin/date -u and a failed or empty read refuses (a PATH date stub cannot force this failure)"
else
    echo "FAIL T9 (timestamp): wrapper does not use /bin/date -u with a refusal (the failure cannot be stubbed)"; bad=$((bad + 1))
fi
run "T9 (name/reason/timestamp): a reason starting with - refused, gh never called" 2 "" "$r1" -- --date-mismatch-ok "-maintainer OK" 0.9.14
nolog "T9 dash reason" "$r1"
run "T9 (name/reason/timestamp): a reason that is a version refused, gh never called" 2 "" "$r1" -- --date-mismatch-ok "0.9.14" 0.9.14
nolog "T9 version reason" "$r1"
run "T9 (name/reason/timestamp): a v-prefixed version reason refused, gh never called" 2 "" "$r1" -- --date-mismatch-ok "v0.9.14" 0.9.14
nolog "T9 v-version reason" "$r1"
rver=$(mkrepo rver "$tomorrow") || exit 1
run "T9 (name/reason/timestamp): a sentence that starts with a version is a reason" 0 "$GHA" "$rver" -- --date-mismatch-ok "0.9.14 keeps its date, maintainer OK" 0.9.14
rodd=$(mkrepo rodd "$today") || exit 1
: > "$d/gh.log" || die "odd name setup: gh log"
out=$(env 'A GIT_A-foo=val' 'GIT_B-bar=val' GIT_DIR=/nonexistent PATH="$SAFE_PATH" GH_LOG="$d/gh.log" bash "$rodd/Scripts/publish-release.sh" 0.9.14 2>&1); rc=$?
if [ "$rc" = 0 ] && [ "$(cat "$d/gh.log")" = "$GHA" ]; then
    echo "ok   scrub: odd exported names are left alone and GIT_DIR is dropped"
else
    echo "FAIL scrub: odd exported names (exit $rc; output: $out)"; bad=$((bad + 1))
fi
run "T9 (name/reason/timestamp): --date-mismatch-ok twice refused, gh never called" 2 "" "$r1" -- --date-mismatch-ok "maintainer OK one" --date-mismatch-ok "maintainer OK two" 0.9.14
nolog "T9 doubled flag" "$r1"
run "T9 (name/reason/timestamp): a reason with a control character refused, gh never called" 2 "" "$r1" -- --date-mismatch-ok $'maintainer OK\001more' 0.9.14
nolog "T9 control reason" "$r1"

# --- T10 (single clock read): static. A PATH date stub no longer counts calls. ---
t10_n=$(grep -cF '/bin/date +%F' "$pr" || true)
t10_bare=$(grep -nE '(^|[^/])date[[:space:]]+(-|\+)' "$pr" || true)
if [ "$t10_n" = 1 ] && [ -z "$t10_bare" ]; then
    echo "ok   T10 (single clock read): exactly one /bin/date +%F and no bare date command"
else
    echo "FAIL T10 (single clock read): count=$t10_n bare=[$t10_bare]"; bad=$((bad + 1))
fi

# --- T-M1: a date function and a PATH stub must not make tomorrow look like today ---
tm1=$(mkrepo tm1 "$tomorrow") || exit 1
mkdir -p "$d/bin-datefn" || die "T-M1 setup: mkdir"
cat > "$d/bin-datefn/date" <<EOF
#!/bin/bash
printf '%s\n' "$tomorrow"
EOF
chmod +x "$d/bin-datefn/date" || die "T-M1 setup: chmod"
: > "$d/gh.log" || die "publish-release-check: gh log"
rm -f "$tm1/release-overrides.log"
# Literal date: an exported function does not close over this shell's variables,
# and the wrapper runs under set -u. A crash would look like a refusal.
eval "date() { echo $tomorrow; }"
export -f date
out=$(env PATH="$d/bin-datefn:$SAFE_PATH" GH_LOG="$d/gh.log" bash "$tm1/Scripts/publish-release.sh" 0.9.14 2>&1); rc=$?
unset -f date
if [ "$rc" = 1 ] && [ ! -s "$d/gh.log" ]; then
    echo "ok   T-M1 (absolute date): function and PATH date stub cannot make tomorrow look like today; refused, gh never called"
else
    echo "FAIL T-M1 (absolute date): exit $rc gh=[$(cat "$d/gh.log" 2>/dev/null)] output: $out"; bad=$((bad + 1))
fi
nolog "T-M1" "$tm1"

# --- M3: git replace must not hide the tag's changelog ---
rrep=$(mkrepo rrep "$tomorrow") || exit 1
sha_tag=$(git -C "$rrep" rev-parse 'refs/tags/v0.9.14^{commit}') || die "M3 setup: tag sha"
printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n\n## [0.9.15] - %s\n\n- b\n\n## [0.9.16] - %s\n\n- c\n' "$today" "$today" "$tomorrow" > "$rrep/CHANGELOG.md" || die "M3 setup: changelog"
git -C "$rrep" add -A || die "M3 setup: add"
git -C "$rrep" commit -q -m today || die "M3 setup: commit"
sha_today=$(git -C "$rrep" rev-parse HEAD) || die "M3 setup: HEAD"
git -C "$rrep" replace "$sha_tag" "$sha_today" || die "M3 setup: replace"
m3_shown=$(git -C "$rrep" show "$sha_tag:CHANGELOG.md") || die "M3 setup: show"
m3_raw=$(git -C "$rrep" --no-replace-objects show "$sha_tag:CHANGELOG.md") || die "M3 setup: show raw"
if ! printf '%s\n' "$m3_shown" | grep -q "## \[0.9.14\] - $today"; then
    echo "FAIL M3 setup: replace did not change git show"; bad=$((bad + 1))
fi
if ! printf '%s\n' "$m3_raw" | grep -q "## \[0.9.14\] - $tomorrow"; then
    echo "FAIL M3 setup: --no-replace-objects did not keep the tag changelog"; bad=$((bad + 1))
fi
run "M3 (no replace objects): tag changelog is tomorrow, replace points at today: refused, gh never called" 1 "" "$rrep" -- 0.9.14

# --- SIGPIPE: a large tagged changelog dated today must still publish ---
rbig="$d/rbig"
mkdir -p "$rbig/Scripts" || die "SIGPIPE setup: mkdir"
cp "$pr" "$rbig/Scripts/publish-release.sh" || die "SIGPIPE setup: copy wrapper"
cp "$here/changelog-section.sh" "$rbig/Scripts/changelog-section.sh" || die "SIGPIPE setup: copy section"
cp "$here/changelog-date-lib.sh" "$rbig/Scripts/changelog-date-lib.sh" || die "SIGPIPE setup: copy lib"
sig_filler=$(awk 'BEGIN { for (i = 0; i < 8192; i++) print "filler-line-0123456789-0123456789-0123456789" }')
if [ "${#sig_filler}" -lt 262144 ]; then
    die "SIGPIPE setup: filler is ${#sig_filler} bytes, want at least 262144"
fi
printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n%s\n' "$today" "$sig_filler" > "$rbig/CHANGELOG.md" || die "SIGPIPE setup: changelog"
(
    cd "$rbig" || exit 1
    git init -q . || exit 1
    git config user.email rel@example.invalid || exit 1
    git config user.name "Rel Tester" || exit 1
    git add -A || exit 1
    git commit -q -m base || exit 1
    git tag v0.9.14 || exit 1
) || die "SIGPIPE setup: git"
run "SIGPIPE: tagged CHANGELOG dated today plus at least 256 KiB filler publishes" 0 "$GHA" "$rbig" -- 0.9.14

# --- T5 wrapper: hostile GIT_CONFIG* must not block a today publish or change the files ---
t5w_cfg="$d/t5w-git-config"
t5w_glob="$d/t5w-git-config-global"
t5w_sys="$d/t5w-git-config-system"
printf 'sentinel-config-A\n[\n' > "$t5w_cfg" || die "T5 wrapper setup: sentinel"
printf 'sentinel-global-B\n[\n' > "$t5w_glob" || die "T5 wrapper setup: sentinel"
printf 'sentinel-system-C\n[\n' > "$t5w_sys" || die "T5 wrapper setup: sentinel"
t5w_before=$(cksum "$t5w_cfg" "$t5w_glob" "$t5w_sys") || die "T5 wrapper setup: cksum"
r5w=$(mkrepo r5w "$today") || exit 1
: > "$d/gh.log" || die "publish-release-check: gh log"
out=$(env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" \
    GIT_CONFIG="$t5w_cfg" GIT_CONFIG_GLOBAL="$t5w_glob" GIT_CONFIG_SYSTEM="$t5w_sys" \
    bash "$r5w/Scripts/publish-release.sh" 0.9.14 2>&1); rc=$?
t5w_after=$(cksum "$t5w_cfg" "$t5w_glob" "$t5w_sys") || die "T5 wrapper setup: cksum after"
t5w_log=$(cat "$d/gh.log" 2>/dev/null || true)
if [ "$rc" = 0 ] && [ "$t5w_log" = "$GHA" ] && [ "$t5w_before" = "$t5w_after" ]; then
    echo "ok   T5 (wrapper GIT_CONFIG): hostile config files ignored, sentinels unchanged, published"
else
    echo "FAIL T5 (wrapper GIT_CONFIG): exit $rc gh=[$t5w_log] want [$GHA] cksum_same=$([ "$t5w_before" = "$t5w_after" ] && echo yes || echo no) output: $out"; bad=$((bad + 1))
fi

# The next three spawn this script. A child must not spawn them again.
if [ "$child" = 0 ]; then
    # --- T5 (GIT_*): a hostile git environment must not add commits or tags, or rewrite config sentinels ---
    decoy="$d/t5-decoy"
    mkdir -p "$decoy" || die "T5 setup: mkdir"
    git init -q "$decoy" || die "T5 setup: git init"
    git -C "$decoy" config user.email decoy@example.invalid || die "T5 setup: email"
    git -C "$decoy" config user.name Decoy || die "T5 setup: name"
    echo decoy > "$decoy/file" || die "T5 setup: file"
    git -C "$decoy" add -A || die "T5 setup: add"
    git -C "$decoy" commit -q -m one || die "T5 setup: commit"
    t5_cfg="$d/t5-git-config"
    t5_glob="$d/t5-git-config-global"
    t5_sys="$d/t5-git-config-system"
    printf 'sentinel-config-A\n[\n' > "$t5_cfg" || die "T5 setup: sentinel"
    printf 'sentinel-global-B\n[\n' > "$t5_glob" || die "T5 setup: sentinel"
    printf 'sentinel-system-C\n[\n' > "$t5_sys" || die "T5 setup: sentinel"
    t5_before=$(cksum "$t5_cfg" "$t5_glob" "$t5_sys") || die "T5 setup: cksum"
    env GIT_DIR="$decoy/.git" GIT_WORK_TREE="$decoy" GIT_INDEX_FILE="$decoy/.git/index" \
        GIT_CONFIG="$t5_cfg" GIT_CONFIG_GLOBAL="$t5_glob" GIT_CONFIG_SYSTEM="$t5_sys" \
        \
        bash "$here/publish-release-check.sh" --child >"$d/t5.out" 2>&1
    t5rc=$?
    t5_after=$(cksum "$t5_cfg" "$t5_glob" "$t5_sys") || die "T5 setup: cksum after"
    n=$(git -C "$decoy" rev-list --count HEAD 2>/dev/null || echo missing)
    tags=$(git -C "$decoy" tag 2>/dev/null || true)
    if [ "$n" = 1 ] && [ -z "$tags" ] && [ "$t5_before" = "$t5_after" ] && [ "$t5rc" = 0 ] && grep -q 'publish-release-check: all passed' "$d/t5.out"; then
        echo "ok   T5 (GIT_*): decoy still has 1 commit and no tags, config sentinels unchanged, and the child run passed"
    else
        echo "FAIL T5 (GIT_*): commits=$n tags=[$tags] cksum_same=$([ "$t5_before" = "$t5_after" ] && echo yes || echo no) child exit $t5rc: $(tail -3 "$d/t5.out" | tr '\n' ' ')"; bad=$((bad + 1))
    fi

    # --- M2: inherited DATE_CALLS and GH_LOG must not be written, and the child must pass ---
    # DATE_CALLS and DATE_FIXED are not read any more (no date stub). GH_LOG, GH_RC, and
    # GH_LOG_PWD are. The child is given poisoned values; unset at the top drops them.
    m2_calls="$d/m2-date-calls"
    m2_gh="$d/m2-gh-log"
    printf 'sentinel-date-calls\n' > "$m2_calls" || die "M2 setup: sentinel"
    printf 'sentinel-gh-log\n' > "$m2_gh" || die "M2 setup: sentinel"
    m2_before=$(cksum "$m2_calls" "$m2_gh") || die "M2 setup: cksum"
    env DATE_CALLS="$m2_calls" GH_LOG="$m2_gh" GH_RC=9 GH_LOG_PWD=1 DATE_FIXED=1999-01-01 DATE_U_FAIL=1 \
        bash "$here/publish-release-check.sh" --child >"$d/m2.out" 2>&1
    m2rc=$?
    m2_after=$(cksum "$m2_calls" "$m2_gh") || die "M2 setup: cksum after"
    if [ "$m2_before" = "$m2_after" ] && [ "$m2rc" = 0 ] && grep -q 'publish-release-check: all passed' "$d/m2.out"; then
        echo "ok   M2 (harness env): DATE_CALLS and GH_LOG sentinels unchanged and the child passed"
    else
        echo "FAIL M2 (harness env): cksum_same=$([ "$m2_before" = "$m2_after" ] && echo yes || echo no) child exit $m2rc: $(tail -3 "$d/m2.out" | tr '\n' ' ')"; bad=$((bad + 1))
    fi

    # --- T11 (mkrepo failure): a git that cannot commit aborts; nothing at the filesystem root is touched ---
    realgit=$(command -v git) || die "T11: no git on PATH"
    mkdir -p "$d/bin-git" || die "T11 setup: mkdir"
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
    chmod +x "$d/bin-git/git" || die "T11 setup: chmod"
    had_log=0; [ -e /release-overrides.log ] && had_log=1
    had_scripts=0; [ -d /Scripts ] && had_scripts=1
    had_changelog=0; [ -e /CHANGELOG.md ] && had_changelog=1
    env REALGIT="$realgit" PATH="$d/bin-git:/usr/bin:/bin" \
        bash -x "$here/publish-release-check.sh" --child >"$d/t11.out" 2>&1; rc=$?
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

    # GREP_OPTIONS=-n numbers grep hits, so "grep '^GIT_'" does not yield names unset can use.
    # (a) the wrapper copy against a normal matching-date tag. (b) this script as a child (T5 pattern).
    gdecoy="$d/grep-decoy"
    mkdir -p "$gdecoy" || die "GREP_OPTIONS setup: mkdir"
    git init -q "$gdecoy" || die "GREP_OPTIONS setup: git init"
    git -C "$gdecoy" config user.email decoy@example.invalid || die "GREP_OPTIONS setup: email"
    git -C "$gdecoy" config user.name Decoy || die "GREP_OPTIONS setup: name"
    echo decoy > "$gdecoy/file" || die "GREP_OPTIONS setup: file"
    git -C "$gdecoy" add -A || die "GREP_OPTIONS setup: add"
    git -C "$gdecoy" commit -q -m one || die "GREP_OPTIONS setup: commit"
    gsent="$d/grep-sentinel-index"
    rm -f "$gsent"
    rgrep=$(mkrepo rgrep "$today") || exit 1
    : > "$d/gh.log" || die "publish-release-check: gh log"
    gout=$(env PATH="$SAFE_PATH" GH_LOG="$d/gh.log" \
        GREP_OPTIONS=-n \
        GIT_INDEX_FILE="$gsent" \
        GIT_DIR="$gdecoy/.git" \
        GIT_WORK_TREE="$gdecoy" \
        bash "$rgrep/Scripts/publish-release.sh" 0.9.14 2>&1); grc=$?
    glog=$(cat "$d/gh.log" 2>/dev/null || true)
    env GREP_OPTIONS=-n \
        GIT_INDEX_FILE="$gsent" \
        GIT_DIR="$gdecoy/.git" \
        GIT_WORK_TREE="$gdecoy" \
        \
        bash "$here/publish-release-check.sh" --child >"$d/grep-child.out" 2>&1
    grc_child=$?
    gn=$(git -C "$gdecoy" rev-list --count HEAD 2>/dev/null || echo missing)
    gtags=$(git -C "$gdecoy" tag 2>/dev/null || true)
    if [ "$grc" = 0 ] && [ "$glog" = "$GHA" ] && [ "$gn" = 1 ] && [ -z "$gtags" ] && [ ! -e "$gsent" ] && [ "$grc_child" = 0 ] && grep -q 'publish-release-check: all passed' "$d/grep-child.out"; then
        echo "ok   GREP_OPTIONS: wrapper published, child passed, decoy still 1 commit and no tags, sentinel index was not created"
    else
        echo "FAIL GREP_OPTIONS: wrapper exit $grc gh=[$glog] want [$GHA] commits=$gn tags=[$gtags] sentinel_exists=$([ -e "$gsent" ] && echo yes || echo no) child exit $grc_child: $(tail -3 "$d/grep-child.out" | tr '\n' ' ') wrapper: $gout"; bad=$((bad + 1))
    fi

    # An inherited gate_tmp_unguarded must not be deleted.
    inh="$d/inherited-unguarded"
    mkdir -p "$inh" || die "guard inherited setup: mkdir"
    printf 'keep\n' > "$inh/file" || die "guard inherited setup: file"
    inh_before=$(cksum "$inh/file") || die "guard inherited setup: cksum"
    env gate_tmp_unguarded="$inh" \
        bash "$here/publish-release-check.sh" --child >"$d/inh-child.out" 2>&1
    inh_rc=$?
    inh_after=$(cksum "$inh/file" 2>/dev/null || echo missing)
    if [ "$inh_rc" = 0 ] && [ -d "$inh" ] && [ "$inh_before" = "$inh_after" ] && grep -q 'publish-release-check: all passed' "$d/inh-child.out"; then
        echo "ok   guard: inherited gate_tmp_unguarded sentinel is untouched and the child passed"
    else
        echo "FAIL guard: inherited gate_tmp_unguarded (child exit $inh_rc cksum_before=[$inh_before] cksum_after=[$inh_after] dir=$([ -d "$inh" ] && echo yes || echo no)): $(tail -3 "$d/inh-child.out" | tr '\n' ' ')"; bad=$((bad + 1))
    fi

    # The harness's own mktemp returns a non-empty directory. The guard must fail closed.
    stubbin="$d/bin-mktemp-guard"
    badtmp="$d/mktemp-nonempty"
    mkdir -p "$stubbin" "$badtmp" || die "guard mktemp setup: mkdir"
    printf 'keep\n' > "$badtmp/file" || die "guard mktemp setup: file"
    bad_before=$(cksum "$badtmp/file") || die "guard mktemp setup: cksum"
    bad_list=$(ls -A "$badtmp") || die "guard mktemp setup: ls"
    cat > "$stubbin/mktemp" <<EOF
#!/bin/bash
printf '%s\n' $(printf %q "$badtmp")
EOF
    chmod +x "$stubbin/mktemp" || die "guard mktemp setup: chmod"
    env PATH="$stubbin:$PATH" \
        bash "$here/publish-release-check.sh" --child >"$d/mktemp-child.out" 2>&1
    bad_rc=$?
    bad_after=$(cksum "$badtmp/file" 2>/dev/null || echo missing)
    bad_list_after=$(ls -A "$badtmp" 2>/dev/null || echo missing)
    if [ "$bad_rc" != 0 ] && grep -qF "tmp guard did not pass for '$badtmp'" "$d/mktemp-child.out" && [ "$bad_before" = "$bad_after" ] && [ "$bad_list" = "$bad_list_after" ]; then
        echo "ok   guard: stub mktemp non-empty dir exits non-zero with a FAIL line and leaves the dir untouched"
    else
        echo "FAIL guard: stub mktemp (exit $bad_rc want non-zero; cksum_same=$([ "$bad_before" = "$bad_after" ] && echo yes || echo no) list_before=[$bad_list] list_after=[$bad_list_after]): $(tail -5 "$d/mktemp-child.out" | tr '\n' ' ')"; bad=$((bad + 1))
    fi
fi

today_after=$(TZ=America/Boise /bin/date +%F) || die "publish-release-check: could not re-read America/Boise date"
if [ "$today" != "$today_after" ]; then
    echo "FAIL publish-release-check: America/Boise date rolled from $today to $today_after during the run; results skipped" >&2
    exit 1
fi
[ "$bad" = 0 ] && echo "publish-release-check: all passed" || echo "publish-release-check: $bad FAILED" >&2
exit "$bad"
