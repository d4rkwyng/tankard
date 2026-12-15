#!/bin/bash
# Scripts/publish-release-check.sh: publish-release.sh must not call gh when the CHANGELOG date is
# wrong, and must call `gh release edit v<ver> --draft=false` exactly when it is right.
# gh is a stub on PATH that logs its arguments; "now" is CHANGELOG_TODAY (set only here).
#
#   Scripts/publish-release-check.sh [path/to/publish-release.sh]
set -u
here="$(cd "$(dirname "$0")" && pwd)"
pr=${1:-$here/publish-release.sh}
d=$(mktemp -d) || { echo "FAIL publish-release-check: mktemp -d failed" >&2; exit 1; }
[ -n "$d" ] && [ -d "$d" ] || { echo "FAIL publish-release-check: mktemp -d gave no directory ('$d')" >&2; exit 1; }
trap 'rm -r "$d"' EXIT
mkdir -p "$d/bin"
cat > "$d/bin/gh" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$GH_LOG"
exit "${GH_RC:-0}"
STUB
chmod +x "$d/bin/gh"
bad=0
mk() { printf '# Changelog\n\n## [0.9.14] - %s\n\n- a fix\n\n## [0.9.15] - %s\n\n- rc\n' "$2" "$2" > "$1"; }
mk "$d/future.md" 2026-12-16
mk "$d/today.md" 2026-12-15
run() { # label want-rc want-gh-log("" = gh never called) today file args...
    local label=$1 wrc=$2 wlog=$3 today=$4 file=$5; shift 5
    : > "$d/gh.log"
    local out rc
    out=$(PATH="$d/bin:$PATH" GH_LOG="$d/gh.log" CHANGELOG_TODAY="$today" bash "$pr" "$@" "$file" 2>&1); rc=$?
    local log; log=$(cat "$d/gh.log")
    local rc_ok=1
    if [ "$wrc" = 0 ]; then [ "$rc" = 0 ] && rc_ok=0; else [ "$rc" != 0 ] && rc_ok=0; fi
    if [ "$rc_ok" = 0 ] && [ "$log" = "$wlog" ]; then
        echo "ok   $label (exit $rc, gh calls: [${log:-none}])"
    else
        echo "FAIL $label (exit $rc want $wrc; gh calls: [$log] want [$wlog]; output: $out)"; bad=$((bad + 1))
    fi
}
# the version is the first arg, the CHANGELOG the second: run() puts the file last, so pass the version in "$@"
run "dated 2026-12-16, published 2026-12-15: refused, gh never called" 1 "" 2026-12-15 "$d/future.md" 0.9.14
run "dated 2026-12-15, published 2026-12-15: gh release edit v0.9.14 --draft=false" 0 "release edit v0.9.14 --draft=false" 2026-12-15 "$d/today.md" 0.9.14
run "a leading v is dropped, same gh args" 0 "release edit v0.9.14 --draft=false" 2026-12-15 "$d/today.md" v0.9.14
run "an rc tag checks its base version's heading and publishes the rc tag" 0 "release edit v0.9.15-rc1 --draft=false" 2026-12-15 "$d/today.md" 0.9.15-rc1
run "a version with no heading: refused, gh never called" 1 "" 2026-12-15 "$d/today.md" 9.9.9
run "not a version: refused, gh never called" 2 "" 2026-12-15 "$d/today.md" "0.9.14; rm"
GH_RC=3 run "gh failing fails the publish" 1 "release edit v0.9.14 --draft=false" 2026-12-15 "$d/today.md" 0.9.14
[ "$bad" = 0 ] && echo "publish-release-check: all passed" || echo "publish-release-check: $bad FAILED" >&2
exit "$bad"
