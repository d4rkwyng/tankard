#!/bin/bash
# Scripts/publish-release-check.sh: publish-release.sh must not call gh when the CHANGELOG date is
# wrong, and must call `gh release edit v<ver> --draft=false` exactly when it is right.
# gh is a stub on PATH that logs each argument in its own [] (so a flattened argument list shows);
# PATH is only the stub dir plus the system dirs, so a real gh can never run. "Now" is
# CHANGELOG_TODAY, which the wrapper honours only with PUBLISH_RELEASE_TEST=1 (set only here).
#
#   Scripts/publish-release-check.sh [path/to/publish-release.sh]
set -u
here="$(cd "$(dirname "$0")" && pwd)"
pr=${1:-$here/publish-release.sh}
d=$(mktemp -d) || { echo "FAIL publish-release-check: mktemp -d failed" >&2; exit 1; }
[ -n "$d" ] && [ -d "$d" ] || { echo "FAIL publish-release-check: mktemp -d gave no directory ('$d')" >&2; exit 1; }
trap 'rm -r "$d"' EXIT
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
mk() { # file date-of-0.9.14 date-of-0.9.15 date-of-0.9.16
    printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n\n## [0.9.15] - %s\n\n- b\n\n## [0.9.16] - %s\n\n- c\n' "$2" "$3" "$4" > "$1"
}
mk "$d/future.md" 2026-12-16 2026-12-15 2026-12-16
mk "$d/today.md" 2026-12-15 2026-12-15 2026-12-16
GHA='[release][edit][v0.9.14][--draft=false] GH_REPO=[]'
run() { # label want-rc want-gh-log("" = gh never called) today file version
    local label=$1 wrc=$2 wlog=$3 today=$4 file=$5 ver=$6 out rc log
    : > "$d/gh.log"
    out=$(PATH="$SAFE_PATH" GH_LOG="$d/gh.log" PUBLISH_RELEASE_TEST=1 CHANGELOG_TODAY="$today" bash "$pr" "$ver" "$file" 2>&1); rc=$?
    log=$(cat "$d/gh.log")
    if [ "$rc" = "$wrc" ] && [ "$log" = "$wlog" ]; then echo "ok   $label (exit $rc, gh: [${log:-never called}])"
    else echo "FAIL $label (exit $rc want $wrc; gh: [$log] want [$wlog]; output: $out)"; bad=$((bad + 1)); fi
}
run "dated 2026-12-16, published 2026-12-15: refused, gh never called" 1 "" 2026-12-15 "$d/future.md" 0.9.14
run "dated 2026-12-15, published 2026-12-15: gh release edit v0.9.14 --draft=false" 0 "$GHA" 2026-12-15 "$d/today.md" 0.9.14
run "a leading v is dropped, same gh args" 0 "$GHA" 2026-12-15 "$d/today.md" v0.9.14
run "rc tag whose base is dated today: publishes the rc tag" 0 '[release][edit][v0.9.15-rc1][--draft=false] GH_REPO=[]' 2026-12-15 "$d/today.md" 0.9.15-rc1
run "rc tag whose base is dated tomorrow: refused, gh never called" 1 "" 2026-12-15 "$d/today.md" 0.9.16-rc1
run "rc tag whose base is dated today but 0.9.14 is not: checks the base, not another version" 1 "" 2026-12-15 "$d/future.md" 0.9.14-rc1
run "a version with no heading: refused (1), gh never called" 1 "" 2026-12-15 "$d/today.md" 9.9.9
run "not a version: exit 2, gh never called" 2 "" 2026-12-15 "$d/today.md" "0.9.14; rm"
run "trailing hyphen is not a version: exit 2" 2 "" 2026-12-15 "$d/today.md" "0.9.14-"
run "rc suffix with another version: exit 2" 2 "" 2026-12-15 "$d/today.md" "0.9.14-rc1-0.9.13"
GH_RC=3 run "gh failing fails the publish with gh's exit code" 3 "$GHA" 2026-12-15 "$d/today.md" 0.9.14
# an inherited GH_REPO must not reach gh (the check reads THIS clone's CHANGELOG)
: > "$d/gh.log"
PATH="$SAFE_PATH" GH_LOG="$d/gh.log" PUBLISH_RELEASE_TEST=1 CHANGELOG_TODAY=2026-12-15 GH_REPO=someone/else bash "$pr" 0.9.14 "$d/today.md" >/dev/null 2>&1
if [ "$(cat "$d/gh.log")" = "$GHA" ]; then echo "ok   an inherited GH_REPO is not passed to gh"; else echo "FAIL an inherited GH_REPO reached gh: $(cat "$d/gh.log")"; bad=$((bad + 1)); fi
# CHANGELOG_TODAY is ignored without PUBLISH_RELEASE_TEST=1: a heading dated tomorrow is refused though the override says it is today
: > "$d/gh.log"
tomorrow=$(TZ=America/Boise date -v+1d +%F 2>/dev/null || TZ=America/Boise date -d tomorrow +%F)
mk "$d/real.md" "$tomorrow" "$tomorrow" "$tomorrow"
PATH="$SAFE_PATH" GH_LOG="$d/gh.log" CHANGELOG_TODAY="$tomorrow" bash "$pr" 0.9.14 "$d/real.md" >/dev/null 2>&1; rc=$?
if [ "$rc" = 1 ] && [ ! -s "$d/gh.log" ]; then echo "ok   CHANGELOG_TODAY is ignored in a real publish (refused, gh never called)"; else echo "FAIL a real publish honoured CHANGELOG_TODAY (exit $rc, gh: $(cat "$d/gh.log"))"; bad=$((bad + 1)); fi
[ "$bad" = 0 ] && echo "publish-release-check: all passed" || echo "publish-release-check: $bad FAILED" >&2
exit "$bad"
