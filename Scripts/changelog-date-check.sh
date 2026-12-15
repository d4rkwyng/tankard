#!/bin/bash
# Scripts/changelog-date-check.sh: the publish-time date gate.
# changelog_date_gate <file> <version> <today> is called with an explicit today
# (no CHANGELOG_TODAY, no fake clock). --check-date is the thin caller: it reads
# TZ=America/Boise date +%F exactly once and passes that string through.
#
#   Scripts/changelog-date-check.sh
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_CEILING_DIRECTORIES

# An mktemp result may be removed only after this passes: non-empty path, existing
# empty directory, physical path strictly inside physical ${TMPDIR:-/tmp}.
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
lib="$here/changelog-date-lib.sh"
cs="$here/changelog-section.sh"
d=$(mktemp -d) || { echo "FAIL changelog-date-check: mktemp -d failed" >&2; exit 1; }
require_safe_tmpdir "$d" || { echo "FAIL changelog-date-check: mktemp -d gave an unsafe directory ('$d')" >&2; exit 1; }
trap 'rm -rf "$d"' EXIT
bad=0

mk() { # file heading-date
    printf '# Changelog\n\n## [Unreleased]\n\n## [0.9.14] - %s\n\n- a fix\n\n## [0.9.13] - 2026-12-10\n\n- older\n' "$2" > "$1"
}

mkdir -p "$d/bin" || exit 1
cat > "$d/bin/date" <<'STUB'
#!/bin/bash
# +%F is the test clock. Everything else is the real /bin/date.
if [ "${DATE_FAIL_F:-}" = 1 ]; then
    for a in "$@"; do
        [ "$a" = "+%F" ] && exit 1
    done
fi
for a in "$@"; do
    if [ "$a" = "+%F" ]; then
        if [ -n "${DATE_CALLS:-}" ]; then
            printf 'TZ=%s\n' "${TZ-unset}" >> "$DATE_CALLS"
        fi
        if [ "${DATE_EMPTY_F:-}" = 1 ]; then
            exit 0
        fi
        printf '%s\n' "${DATE_FIXED:-2026-12-15}"
        exit 0
    fi
done
exec /bin/date "$@"
STUB
chmod +x "$d/bin/date" || { echo "FAIL changelog-date-check: could not make the date stub executable" >&2; exit 1; }
DATE_PATH="$d/bin:/usr/bin:/bin"
[ "$(PATH=$DATE_PATH command -v date)" = "$d/bin/date" ] || { echo "FAIL changelog-date-check: date does not resolve to the stub" >&2; exit 1; }

# --- --check-date, against whatever changelog-section.sh is on disk (no env seam) ---
check_cs() { # label want-rc fixed-today file version
    local label=$1 want=$2 fixed=$3 file=$4 ver=$5 out rc
    out=$(env PATH="$DATE_PATH" DATE_FIXED="$fixed" bash "$cs" --check-date "$ver" "$file" 2>&1); rc=$?
    if [ "$rc" = "$want" ]; then
        if [ "$want" = 1 ] && printf '%s\n' "$out" | grep -q '^date-mismatch '; then
            echo "FAIL $label (exit 1 but printed date-mismatch, so an override could fire: $out)"; bad=$((bad + 1)); return
        fi
        if [ "$want" = 3 ] && ! printf '%s\n' "$out" | grep -Eq '^date-mismatch tag-date=[0-9]{4}-[0-9]{2}-[0-9]{2} today=[0-9]{4}-[0-9]{2}-[0-9]{2}$'; then
            echo "FAIL $label (exit 3 without the machine line: $out)"; bad=$((bad + 1)); return
        fi
        echo "ok   $label"
    else
        echo "FAIL $label (exit $rc, want $want; output: $out)"; bad=$((bad + 1))
    fi
}

mk "$d/future.md" 2026-12-16
mk "$d/today.md" 2026-12-15
mk "$d/past.md" 2026-12-14
mk "$d/leap.md" 2028-02-29
printf '## [0.9.14]\n\n- no date\n' > "$d/nodate.md"

# Seam: a heading dated tomorrow must still refuse when CHANGELOG_TODAY names that day.
out=$(env PATH="$DATE_PATH" DATE_FIXED=2026-12-15 CHANGELOG_TODAY=2026-12-16 PUBLISH_RELEASE_TEST=1 bash "$cs" --check-date 0.9.14 "$d/future.md" 2>&1); rc=$?
if [ "$rc" = 3 ] && printf '%s\n' "$out" | grep -q 'date-mismatch tag-date=2026-12-16 today=2026-12-15'; then
    echo "ok   seam: CHANGELOG_TODAY and PUBLISH_RELEASE_TEST do not change --check-date"
else
    echo "FAIL seam: CHANGELOG_TODAY changed --check-date (exit $rc; output: $out)"; bad=$((bad + 1))
fi

check_cs "dated 2026-12-16, clock 2026-12-15: mismatch exit 3" 3 2026-12-15 "$d/future.md" 0.9.14
check_cs "dated 2026-12-15, clock 2026-12-15: passes" 0 2026-12-15 "$d/today.md" 0.9.14
check_cs "dated 2026-12-14, clock 2026-12-15: mismatch exit 3" 3 2026-12-15 "$d/past.md" 0.9.14
check_cs "a leading v is dropped" 0 2026-12-15 "$d/today.md" v0.9.14
check_cs "no date in the heading: exit 1" 1 2026-12-15 "$d/nodate.md" 0.9.14
check_cs "missing version: exit 1" 1 2026-12-15 "$d/today.md" 9.9.9
check_cs "0.9.1 does not match the 0.9.14 heading" 1 2026-12-15 "$d/today.md" 0.9.1

# Calendar: impossible dates are exit 1, never a mismatch (exit 3).
for sample in 2026-13-45 2026-02-30 2026-00-10 2026-04-31 2027-02-29 2026-02-29; do
    mk "$d/bad.md" "$sample"
    check_cs "heading $sample is not a real date: exit 1, not a mismatch" 1 2026-12-15 "$d/bad.md" 0.9.14
done
# A valid leap day is a real date: equal today passes, a different today is a mismatch.
check_cs "2028-02-29 equals the clock: passes" 0 2028-02-29 "$d/leap.md" 0.9.14
check_cs "2028-02-29 against 2026-12-15: mismatch exit 3" 3 2026-12-15 "$d/leap.md" 0.9.14
# The clock value itself must be a real date. 2026-02-30 matching the heading is still a refusal.
mk "$d/feb30.md" 2026-02-30
check_cs "clock 2026-02-30 matching the heading: exit 1, not a pass and not a mismatch" 1 2026-02-30 "$d/feb30.md" 0.9.14

printf '# Changelog\n\n- See ## [0.9.14] below.\n## [Notes for ## [0.9.14] - 2026-12-15\n## [0.9.14] - 2026-12-16\n' > "$d/decoy.md"
check_cs "prose or a bracket-prefixed line before the real heading is not the heading" 3 2026-12-15 "$d/decoy.md" 0.9.14
printf '# Changelog\n\n- See ## [0.9.14] below.\n\n## [0.9.14] - 2026-12-15\n\n- x\n' > "$d/prose.md"
check_cs "prose mentioning the heading before the real, correctly dated heading: passes" 0 2026-12-15 "$d/prose.md" 0.9.14
printf '# Changelog\r\n\r\n## [0.9.14] - 2026-12-15\r\n\r\n- x\r\n' > "$d/crlf.md"
check_cs "a CRLF file's correctly dated heading passes" 0 2026-12-15 "$d/crlf.md" 0.9.14

# The thin caller reads the clock once, with TZ=America/Boise. Validation must not go through PATH date.
: > "$d/calls"
env PATH="$DATE_PATH" DATE_CALLS="$d/calls" DATE_FIXED=2026-12-15 bash "$cs" --check-date 0.9.14 "$d/today.md" >/dev/null 2>&1; rc=$?
ncalls=$(grep -c . "$d/calls" 2>/dev/null || true)
if [ "$rc" = 0 ] && [ "$ncalls" = 1 ] && [ "$(cat "$d/calls")" = "TZ=America/Boise" ]; then
    echo "ok   --check-date reads the clock once with TZ=America/Boise"
else
    echo "FAIL --check-date clock read (exit $rc, calls=$ncalls, log=$(cat "$d/calls" 2>/dev/null))"; bad=$((bad + 1))
fi
out=$(env PATH="$DATE_PATH" DATE_FAIL_F=1 bash "$cs" --check-date 0.9.14 "$d/today.md" 2>&1); rc=$?
if [ "$rc" = 1 ]; then echo "ok   a failed clock read is exit 1"; else echo "FAIL a failed clock read (exit $rc; output: $out)"; bad=$((bad + 1)); fi
out=$(env PATH="$DATE_PATH" DATE_EMPTY_F=1 bash "$cs" --check-date 0.9.14 "$d/today.md" 2>&1); rc=$?
if [ "$rc" = 1 ]; then echo "ok   an empty clock read is exit 1"; else echo "FAIL an empty clock read (exit $rc; output: $out)"; bad=$((bad + 1)); fi

# Without a stub, the thin caller uses the real Boise date.
real=$(TZ=America/Boise date +%F)
mk "$d/real.md" "$real"
out=$(bash "$cs" --check-date 0.9.14 "$d/real.md" 2>&1); rc=$?
if [ "$rc" = 0 ]; then echo "ok   real Boise date ($real) passes"; else echo "FAIL real Boise date: exit $rc: $out"; bad=$((bad + 1)); fi
mk "$d/real-old.md" 2000-01-01
out=$(bash "$cs" --check-date 0.9.14 "$d/real-old.md" 2>&1); rc=$?
if [ "$rc" = 3 ] && printf '%s\n' "$out" | grep -q '^date-mismatch '; then
    echo "ok   a year-2000 heading is a real mismatch against the real date"
else
    echo "FAIL a year-2000 heading (exit $rc, want 3; output: $out)"; bad=$((bad + 1))
fi

# --- the function, called with an explicit today. A missing lib is a failure. ---
if [ ! -f "$lib" ]; then
    echo "FAIL changelog-date-check: missing $lib (the date gate lives in this file; --check-date only calls it)"
    bad=$((bad + 1))
else
    # shellcheck source=changelog-date-lib.sh
    . "$lib"
    expect() { # label want-rc message-regex today file version
        local label=$1 want=$2 re=$3 today=$4 file=$5 ver=$6 out err rc
        out=$(changelog_date_gate "$file" "$ver" "$today" 2>"$d/err"); rc=$?
        err=$(cat "$d/err" 2>/dev/null || true)
        if [ "$rc" != "$want" ]; then
            echo "FAIL $label (exit $rc, want $want; stdout: [$out]; stderr: [$err])"; bad=$((bad + 1)); return
        fi
        if [ -n "$re" ] && ! printf '%s\n%s\n' "$out" "$err" | grep -Eq "$re"; then
            echo "FAIL $label (exit $rc but message did not match /$re/; stdout: [$out]; stderr: [$err])"; bad=$((bad + 1)); return
        fi
        if [ "$want" = 3 ] && ! printf '%s\n' "$out" | grep -Eq '^date-mismatch tag-date=[0-9]{4}-[0-9]{2}-[0-9]{2} today=[0-9]{4}-[0-9]{2}-[0-9]{2}$'; then
            echo "FAIL $label (exit 3 but stdout machine line missing: [$out])"; bad=$((bad + 1)); return
        fi
        if [ "$want" = 1 ] && printf '%s\n' "$out" | grep -q '^date-mismatch '; then
            echo "FAIL $label (exit 1 but stdout carried date-mismatch: [$out])"; bad=$((bad + 1)); return
        fi
        echo "ok   $label"
    }
    expect "function: future date is a mismatch" 3 "dates it 2026-12-16 but today is 2026-12-15" 2026-12-15 "$d/future.md" 0.9.14
    expect "function: today's heading passes" 0 "" 2026-12-15 "$d/today.md" 0.9.14
    expect "function: a past date is a mismatch" 3 "dates it 2026-12-14 but today is 2026-12-15" 2026-12-15 "$d/past.md" 0.9.14
    expect "function: a leading v is dropped" 0 "" 2026-12-15 "$d/today.md" v0.9.14
    expect "function: no date in the heading" 1 "has no ' - YYYY-MM-DD' date" 2026-12-15 "$d/nodate.md" 0.9.14
    expect "function: missing version" 1 "no '## \\[9\\.9\\.9\\]' heading" 2026-12-15 "$d/today.md" 9.9.9
    expect "function: 0.9.1 does not match 0.9.14" 1 "no '## \\[0\\.9\\.1\\]' heading" 2026-12-15 "$d/today.md" 0.9.1
    expect "function: a today that is not YYYY-MM-DD" 1 "is not YYYY-MM-DD" "tomorrow" "$d/today.md" 0.9.14
    expect "function: decoy lines are not the heading" 3 "dates it 2026-12-16 but today is 2026-12-15" 2026-12-15 "$d/decoy.md" 0.9.14
    expect "function: prose before a correct heading passes" 0 "" 2026-12-15 "$d/prose.md" 0.9.14
    expect "function: CRLF heading passes" 0 "" 2026-12-15 "$d/crlf.md" 0.9.14
    expect "function: missing file" 1 "no such file" 2026-12-15 "$d/no-such.md" 0.9.14
    for sample in 2026-13-45 2026-02-30 2026-00-10 2026-04-31 2027-02-29 2026-02-29; do
        mk "$d/bad.md" "$sample"
        expect "function: heading $sample is invalid, not a mismatch" 1 "not a real calendar date" 2026-12-15 "$d/bad.md" 0.9.14
    done
    expect "function: today 2026-02-30 is invalid even when the heading matches" 1 "not a real calendar date" 2026-02-30 "$d/feb30.md" 0.9.14
    expect "function: today 2026-13-45 is invalid" 1 "not a real calendar date" 2026-13-45 "$d/today.md" 0.9.14
    expect "function: 2028-02-29 is a real date and passes when it is today" 0 "" 2028-02-29 "$d/leap.md" 0.9.14
    expect "function: 2028-02-29 against another real today is a mismatch" 3 "dates it 2028-02-29 but today is 2026-12-15" 2026-12-15 "$d/leap.md" 0.9.14
    # The today argument wins even if the deleted env seam is present in the environment.
    out=$(CHANGELOG_TODAY=1999-01-01 PUBLISH_RELEASE_TEST=1 changelog_date_gate "$d/today.md" 0.9.14 2026-12-15 2>"$d/err"); rc=$?
    if [ "$rc" = 0 ]; then echo "ok   function ignores CHANGELOG_TODAY and uses the today argument"; else echo "FAIL function honored CHANGELOG_TODAY (exit $rc; stderr: $(cat "$d/err"))"; bad=$((bad + 1)); fi
fi

[ "$bad" = 0 ] && echo "changelog-date-check: all passed" || echo "changelog-date-check: $bad FAILED" >&2
exit "$bad"
