#!/bin/bash
# Scripts/changelog-date-check.sh: the publish-time date gate of changelog-section.sh
# (--check-date) must refuse a section whose date is not today's date in America/Boise
# and pass one that is. "Now" comes from CHANGELOG_TODAY, which only this test sets;
# the system clock is never faked.
#
#   Scripts/changelog-date-check.sh [path/to/changelog-section.sh]   (default: the one beside this script)
set -u
here="$(cd "$(dirname "$0")" && pwd)"
cs=${1:-$here/changelog-section.sh}
d=$(mktemp -d) || { echo "FAIL changelog-date-check: mktemp -d failed" >&2; exit 1; }
[ -n "$d" ] && [ -d "$d" ] || { echo "FAIL changelog-date-check: mktemp -d gave no directory ('$d')" >&2; exit 1; }
trap 'rm -r "$d"' EXIT
bad=0
mk() { # file heading-date
    printf '# Changelog\n\n## [Unreleased]\n\n## [0.9.14] - %s\n\n- a fix\n\n## [0.9.13] - 2026-12-10\n\n- older\n' "$2" > "$1"
}
expect() { # label want(0|1) message-regex env-today file version
    local label=$1 want=$2 re=$3 today=$4 file=$5 ver=$6 out rc
    out=$(CHANGELOG_TODAY="$today" bash "$cs" --check-date "$ver" "$file" 2>&1); rc=$?
    if [ "$want" = 0 ] && [ "$rc" = 0 ]; then echo "ok   $label"
    elif [ "$want" = 1 ] && [ "$rc" != 0 ] && printf '%s' "$out" | grep -Eq "$re"; then echo "ok   $label (refused: $out)"
    else echo "FAIL $label (exit $rc, want $want; output: $out)"; bad=$((bad + 1)); fi
}
mk "$d/future.md" 2026-12-16
mk "$d/today.md" 2026-12-15
mk "$d/past.md" 2026-12-14
printf '## [0.9.14]\n\n- no date\n' > "$d/nodate.md"
expect "dated 2026-12-16, published 2026-12-15: refused" 1 "dates it 2026-12-16 but today is 2026-12-15" 2026-12-15 "$d/future.md" 0.9.14
expect "dated 2026-12-15, published 2026-12-15: passes" 0 "" 2026-12-15 "$d/today.md" 0.9.14
expect "dated 2026-12-14, published 2026-12-15: refused" 1 "dates it 2026-12-14 but today is 2026-12-15" 2026-12-15 "$d/past.md" 0.9.14
expect "a leading v is dropped" 0 "" 2026-12-15 "$d/today.md" v0.9.14
expect "no date in the heading: refused" 1 "has no ' - YYYY-MM-DD' date" 2026-12-15 "$d/nodate.md" 0.9.14
expect "missing version: refused" 1 "no '## \[9.9.9\]' heading" 2026-12-15 "$d/today.md" 9.9.9
expect "0.9.1 does not match the 0.9.14 heading" 1 "no '## \[0.9.1\]' heading" 2026-12-15 "$d/today.md" 0.9.1
expect "a malformed CHANGELOG_TODAY is refused" 1 "is not YYYY-MM-DD" "tomorrow" "$d/today.md" 0.9.14
# Heading lookup (Codex review 2026-12-15): only a line that STARTS with the version's heading counts.
printf '# Changelog\n\n- See ## [0.9.14] below.\n## [Notes for ## [0.9.14] - 2026-12-15\n## [0.9.14] - 2026-12-16\n' > "$d/decoy.md"
expect "prose or a bracket-prefixed line before the real heading is not the heading" 1 "dates it 2026-12-16 but today is 2026-12-15" 2026-12-15 "$d/decoy.md" 0.9.14
printf '# Changelog\n\n- See ## [0.9.14] below.\n\n## [0.9.14] - 2026-12-15\n\n- x\n' > "$d/prose.md"
expect "prose mentioning the heading before the real, correctly dated heading: passes" 0 "" 2026-12-15 "$d/prose.md" 0.9.14
printf '# Changelog\r\n\r\n## [0.9.14] - 2026-12-15\r\n\r\n- x\r\n' > "$d/crlf.md"
expect "a CRLF file's correctly dated heading passes" 0 "" 2026-12-15 "$d/crlf.md" 0.9.14
# The zone: a stub date on PATH logs the TZ it was called with (a UTC or host-local implementation would not say America/Boise).
mkdir -p "$d/bin"; printf '#!/bin/bash\nprintf "%%s\\n" "${TZ-unset}" > "$DATE_LOG"\necho 2026-12-15\n' > "$d/bin/date"; chmod +x "$d/bin/date"
env -u CHANGELOG_TODAY PATH="$d/bin:$PATH" DATE_LOG="$d/date.log" bash "$cs" --check-date 0.9.14 "$d/today.md" >/dev/null 2>&1; rc=$?
if [ "$rc" = 0 ] && [ "$(cat "$d/date.log" 2>/dev/null)" = "America/Boise" ]; then echo "ok   the real date is read with TZ=America/Boise"; else echo "FAIL the real date was not read with TZ=America/Boise (exit $rc, TZ seen: $(cat "$d/date.log" 2>/dev/null))"; bad=$((bad + 1)); fi
# Without the injected date the gate uses the real Boise date: today's heading passes, yesterday's is refused.
real=$(TZ=America/Boise date +%F)
mk "$d/real.md" "$real"
out=$(env -u CHANGELOG_TODAY bash "$cs" --check-date 0.9.14 "$d/real.md" 2>&1); rc=$?
if [ "$rc" = 0 ]; then echo "ok   real Boise date ($real) passes"; else echo "FAIL real Boise date: exit $rc: $out"; bad=$((bad + 1)); fi
mk "$d/real-old.md" 2000-01-01
env -u CHANGELOG_TODAY bash "$cs" --check-date 0.9.14 "$d/real-old.md" >/dev/null 2>&1 && { echo "FAIL a year-2000 heading passed the real-date gate"; bad=$((bad + 1)); } || echo "ok   a year-2000 heading is refused against the real date"
[ "$bad" = 0 ] && echo "changelog-date-check: all passed" || echo "changelog-date-check: $bad FAILED" >&2
exit "$bad"
