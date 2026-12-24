#!/bin/bash
# Scripts/changelog-date-check.sh: the publish-time date gate.
# changelog_date_gate <file|-> <version> <today> is called with an explicit today.
# "-" reads the changelog from stdin. --check-date is the thin caller: it reads
# TZ=America/Boise /bin/date +%F exactly once and passes that string through.
# A PATH date stub or a date function must not change that read.
#
#   Scripts/changelog-date-check.sh
set -u
# A child run (its own first argument, not an inherited variable) does not spawn another child.
child=0
if [ "${1:-}" = --child ]; then child=1; shift; fi
# Drop inherited GIT_* so this harness's own git (none today; the contract is the same
# as publish-release-check.sh) cannot be redirected. Then pin the config files it would use.
while IFS= read -r v; do
    case $v in GIT_*[!A-Za-z0-9_]*) ;; GIT_*) unset "$v" ;; esac   # an exported name can hold spaces or "-"
done < <(compgen -e)
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
# Test-control variables are assigned only by the case that needs them.
# After the clock moved to /bin/date, this
# harness no longer reads DATE_CALLS, DATE_FIXED, DATE_FAIL_F, or DATE_EMPTY_F;
# they are cleared so an inherited value cannot leak into a child.
unset GH_LOG GH_RC GH_LOG_PWD DATE_CALLS DATE_FIXED DATE_U_FAIL DATE_FAIL_F DATE_EMPTY_F CHANGELOG_TODAY PUBLISH_RELEASE_TEST
# An inherited name must not select a directory for cleanup.
unset gate_tmp_unguarded
d=
bad=0

here="$(cd "$(dirname "$0")" && pwd)"
lib="$here/changelog-date-lib.sh"
cs="$here/changelog-section.sh"
if [ -f "$here/check-tmp-lib.sh" ]; then
    # shellcheck source=check-tmp-lib.sh
    . "$here/check-tmp-lib.sh"
else
    echo "FAIL check_tmp_guard: $here/check-tmp-lib.sh does not exist"
    bad=$((bad + 1))
fi
d=$(mktemp -d "${TMPDIR:-/tmp}/changelog-date-check.XXXXXX") || { echo "FAIL changelog-date-check: mktemp -d failed" >&2; exit 1; }
if declare -F check_tmp_guard >/dev/null 2>&1 && check_tmp_guard "$d"; then
    trap 'rm -rf "$d"' EXIT
else
    echo "FAIL changelog-date-check: tmp guard did not pass for '$d' (no EXIT trap installed)" >&2
    exit 1
fi

# --- S7: check_tmp_guard. RED until Scripts/check-tmp-lib.sh exists. ---
if ! declare -F check_tmp_guard >/dev/null 2>&1; then
    for s7_case in \
        "equality: TMPDIR=/var/empty dir /var/empty" \
        "non-empty dir inside TMPDIR" \
        "sibling base2/x" \
        "empty dir inside TMPDIR" \
        "relative path"
    do
        echo "FAIL S7 check_tmp_guard ($s7_case): helper Scripts/check-tmp-lib.sh does not exist"
        bad=$((bad + 1))
    done
else
    if TMPDIR=/var/empty check_tmp_guard /var/empty; then
        echo "FAIL S7 equality: TMPDIR=/var/empty dir /var/empty was accepted"; bad=$((bad + 1))
    else
        echo "ok   S7 equality: TMPDIR=/var/empty dir /var/empty refused"
    fi
    s7_full="$d/s7-nonempty"
    mkdir -p "$s7_full" || { echo "FAIL S7 setup: mkdir nonempty" >&2; exit 1; }
    echo x > "$s7_full/file" || { echo "FAIL S7 setup: nonempty file" >&2; exit 1; }
    if TMPDIR="$d" check_tmp_guard "$s7_full"; then
        echo "FAIL S7 non-empty dir inside TMPDIR was accepted"; bad=$((bad + 1))
    else
        echo "ok   S7 non-empty dir inside TMPDIR refused"
    fi
    s7_sib="$d/s7-base2/x"
    mkdir -p "$d/s7-base" "$s7_sib" || { echo "FAIL S7 setup: mkdir sibling" >&2; exit 1; }
    if TMPDIR="$d/s7-base" check_tmp_guard "$s7_sib"; then
        echo "FAIL S7 sibling s7-base2/x was accepted"; bad=$((bad + 1))
    else
        echo "ok   S7 sibling base2/x refused"
    fi
    s7_empty="$d/s7-empty"
    mkdir -p "$s7_empty" || { echo "FAIL S7 setup: mkdir empty" >&2; exit 1; }
    if TMPDIR="$d" check_tmp_guard "$s7_empty"; then
        echo "ok   S7 empty dir inside TMPDIR accepted"
    else
        echo "FAIL S7 empty dir inside TMPDIR was refused"; bad=$((bad + 1))
    fi
    s7_nl="$d/s7-newline"
    mkdir -p "$s7_nl" && : > "$s7_nl/"$'\n' || { echo "FAIL S7 setup: newline name" >&2; exit 1; }
    if TMPDIR="$d" check_tmp_guard "$s7_nl"; then
        echo "FAIL S7 a dir holding only a file named newline was accepted"; bad=$((bad + 1))
    else
        echo "ok   S7 a dir holding only a file named newline refused"
    fi
    # The directory exists and is empty, so only its relative spelling is wrong.
    if (cd "$d" && TMPDIR="$d" check_tmp_guard "s7-empty"); then
        echo "FAIL S7 relative path was accepted"; bad=$((bad + 1))
    else
        echo "ok   S7 relative path refused"
    fi
fi

today=$(TZ=America/Boise /bin/date +%F) || { echo "FAIL changelog-date-check: could not read America/Boise date" >&2; exit 1; }
tomorrow=$(TZ=America/Boise /bin/date -j -f %Y-%m-%d -v+1d "$today" +%Y-%m-%d) || { echo "FAIL changelog-date-check: could not compute tomorrow" >&2; exit 1; }
yesterday=$(TZ=America/Boise /bin/date -j -f %Y-%m-%d -v-1d "$today" +%Y-%m-%d) || { echo "FAIL changelog-date-check: could not compute yesterday" >&2; exit 1; }

mk() { # file heading-date
    printf '# Changelog\n\n## [Unreleased]\n\n## [0.9.14] - %s\n\n- a fix\n\n## [0.9.13] - 2026-12-10\n\n- older\n' "$2" > "$1"
}

# --- --check-date, real Boise clock (a PATH date stub cannot move it) ---
check_cs() { # label want-rc file version
    local label=$1 want=$2 file=$3 ver=$4 out rc
    out=$(bash "$cs" --check-date "$ver" "$file" 2>&1); rc=$?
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

mk "$d/cs-future.md" "$tomorrow"
mk "$d/cs-today.md" "$today"
mk "$d/cs-past.md" "$yesterday"
mk "$d/cs-leap.md" 2024-02-29
printf '## [0.9.14]\n\n- no date\n' > "$d/cs-nodate.md"

# Seam: naming tomorrow in CHANGELOG_TODAY must not publish a heading dated tomorrow.
out=$(env CHANGELOG_TODAY="$tomorrow" PUBLISH_RELEASE_TEST=1 bash "$cs" --check-date 0.9.14 "$d/cs-future.md" 2>&1); rc=$?
if [ "$rc" = 3 ] && printf '%s\n' "$out" | grep -q "date-mismatch tag-date=$tomorrow today=$today"; then
    echo "ok   seam: CHANGELOG_TODAY and PUBLISH_RELEASE_TEST do not change --check-date"
else
    echo "FAIL seam: CHANGELOG_TODAY changed --check-date (exit $rc; output: $out)"; bad=$((bad + 1))
fi

check_cs "dated tomorrow, real Boise today: mismatch exit 3" 3 "$d/cs-future.md" 0.9.14
check_cs "dated the real Boise today: passes" 0 "$d/cs-today.md" 0.9.14
check_cs "dated yesterday, real Boise today: mismatch exit 3" 3 "$d/cs-past.md" 0.9.14
check_cs "a leading v is dropped" 0 "$d/cs-today.md" v0.9.14
check_cs "no date in the heading: exit 1" 1 "$d/cs-nodate.md" 0.9.14
check_cs "missing version: exit 1" 1 "$d/cs-today.md" 9.9.9
check_cs "0.9.1 does not match the 0.9.14 heading" 1 "$d/cs-today.md" 0.9.1

# Calendar: impossible dates are exit 1, never a mismatch (exit 3).
for sample in 2026-13-45 2026-02-30 2026-00-10 2026-04-31 2027-02-29 2026-02-29; do
    mk "$d/cs-bad.md" "$sample"
    check_cs "heading $sample is not a real date: exit 1, not a mismatch" 1 "$d/cs-bad.md" 0.9.14
done
# A valid leap day is a real date, so against the real today it is a mismatch (exit 3), not exit 1.
# "leap day equals today" cannot be driven through --check-date; that case is a function test below.
check_cs "2024-02-29 against the real Boise date: mismatch exit 3" 3 "$d/cs-leap.md" 0.9.14

printf '# Changelog\n\n- See ## [0.9.14] below.\n## [Notes for ## [0.9.14] - %s\n## [0.9.14] - %s\n' "$today" "$tomorrow" > "$d/cs-decoy.md"
check_cs "prose or a bracket-prefixed line before the real heading is not the heading" 3 "$d/cs-decoy.md" 0.9.14
printf '# Changelog\n\n- See ## [0.9.14] below.\n\n## [0.9.14] - %s\n\n- x\n' "$today" > "$d/cs-prose.md"
check_cs "prose mentioning the heading before the real, correctly dated heading: passes" 0 "$d/cs-prose.md" 0.9.14
printf '# Changelog\r\n\r\n## [0.9.14] - %s\r\n\r\n- x\r\n' "$today" > "$d/cs-crlf.md"
check_cs "a CRLF file's correctly dated heading passes" 0 "$d/cs-crlf.md" 0.9.14

# A date function and a PATH stub must not move --check-date off the real Boise day.
mkdir -p "$d/bin-datefn" || { echo "FAIL M1 setup: mkdir" >&2; exit 1; }
cat > "$d/bin-datefn/date" <<EOF
#!/bin/bash
printf '%s\n' "$tomorrow"
EOF
chmod +x "$d/bin-datefn/date" || { echo "FAIL M1 setup: chmod" >&2; exit 1; }
# Literal date: an exported function does not close over this shell's variables,
# and --check-date runs under set -u.
eval "date() { echo $tomorrow; }"
export -f date
out=$(env PATH="$d/bin-datefn:$PATH" bash "$cs" --check-date 0.9.14 "$d/cs-future.md" 2>&1); rc=$?
unset -f date
if [ "$rc" = 3 ] && printf '%s\n' "$out" | grep -q "date-mismatch tag-date=$tomorrow today=$today"; then
    echo "ok   M1 (--check-date): a date function and a PATH date stub do not change today's date"
else
    echo "FAIL M1 (--check-date): date function/stub changed the clock (exit $rc, want 3; output: $out)"; bad=$((bad + 1))
fi

# The failed-clock and empty-clock cases can no longer be stubbed (/bin/date). Static stand-in:
# exactly one absolute +%F read, no bare date command, and the refusal text is present.
clocks=$(grep -cF '/bin/date +%F' "$cs" || true)
bare=$(grep -nE '(^|[^/])date[[:space:]]+(-|\+)' "$cs" || true)
if [ "$clocks" = 1 ] && [ -z "$bare" ] && grep -F -q "could not read today's date in America/Boise" "$cs"; then
    echo "ok   --check-date clock: one /bin/date +%F read, no bare date command, failed or empty read refuses (PATH date cannot stub this)"
else
    echo "FAIL --check-date clock (count=$clocks bare=[$bare])"; bad=$((bad + 1))
fi

mk "$d/real-old.md" 2000-01-01
out=$(bash "$cs" --check-date 0.9.14 "$d/real-old.md" 2>&1); rc=$?
if [ "$rc" = 3 ] && printf '%s\n' "$out" | grep -q '^date-mismatch '; then
    echo "ok   a year-2000 heading is a real mismatch against the real date"
else
    echo "FAIL a year-2000 heading (exit $rc, want 3; output: $out)"; bad=$((bad + 1))
fi

# --- the function, called with an explicit today. A missing lib is a failure. ---
# Dates here are arguments, not the clock. Cases that used to fake "today" through a
# PATH date stub (leap day equals today, today 2026-02-30) live only in this section.
if [ ! -f "$lib" ]; then
    echo "FAIL changelog-date-check: missing $lib (the date gate lives in this file; --check-date only calls it)"
    bad=$((bad + 1))
else
    # shellcheck source=changelog-date-lib.sh
    . "$lib"
    mk "$d/future.md" 2026-12-16
    mk "$d/today.md" 2026-12-15
    mk "$d/past.md" 2026-12-14
    mk "$d/leap.md" 2024-02-29
    printf '## [0.9.14]\n\n- no date\n' > "$d/nodate.md"
    mk "$d/feb30.md" 2026-02-30
    printf '# Changelog\n\n- See ## [0.9.14] below.\n## [Notes for ## [0.9.14] - 2026-12-15\n## [0.9.14] - 2026-12-16\n' > "$d/decoy.md"
    printf '# Changelog\n\n- See ## [0.9.14] below.\n\n## [0.9.14] - 2026-12-15\n\n- x\n' > "$d/prose.md"
    printf '# Changelog\r\n\r\n## [0.9.14] - 2026-12-15\r\n\r\n- x\r\n' > "$d/crlf.md"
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
    expect "function: 2024-02-29 is a real date and passes when it is today" 0 "" 2024-02-29 "$d/leap.md" 0.9.14
    expect "function: 2024-02-29 against another real today is a mismatch" 3 "dates it 2024-02-29 but today is 2026-12-15" 2026-12-15 "$d/leap.md" 0.9.14
    printf '## [0.9.14] - 2026-12-15\000 draft\n' > "$d/nul.md"
    expect "function: text after a NUL in the heading is not dropped" 1 "has no ' - YYYY-MM-DD' date" 2026-12-15 "$d/nul.md" 0.9.14
    # The today argument wins even if the deleted env seam is present in the environment.
    out=$(CHANGELOG_TODAY=1999-01-01 PUBLISH_RELEASE_TEST=1 changelog_date_gate "$d/today.md" 0.9.14 2026-12-15 2>"$d/err"); rc=$?
    if [ "$rc" = 0 ]; then echo "ok   function ignores CHANGELOG_TODAY and uses the today argument"; else echo "FAIL function honored CHANGELOG_TODAY (exit $rc; stderr: $(cat "$d/err"))"; bad=$((bad + 1)); fi
    # "-" reads stdin. A file argument is what the cases above already call.
    out=$(printf '# Changelog\n\n## [0.9.14] - 2026-12-15\n\n- x\n' | changelog_date_gate - 0.9.14 2026-12-15 2>"$d/err"); rc=$?
    err=$(cat "$d/err" 2>/dev/null || true)
    if [ "$rc" = 0 ]; then
        echo "ok   function: '-' reads the changelog from stdin"
    else
        echo "FAIL function: '-' reads stdin (exit $rc stdout=[$out] stderr=[$err])"; bad=$((bad + 1))
    fi
    out=$(printf '# Changelog\n\n## [0.9.14] - 2026-12-16\n\n- x\n' | changelog_date_gate - 0.9.14 2026-12-15 2>"$d/err"); rc=$?
    if [ "$rc" = 3 ] && printf '%s\n' "$out" | grep -qx 'date-mismatch tag-date=2026-12-16 today=2026-12-15'; then
        echo "ok   function: stdin mismatch is exit 3 with the machine line"
    else
        echo "FAIL function: stdin mismatch (exit $rc stdout=[$out] stderr=[$(cat "$d/err" 2>/dev/null)])"; bad=$((bad + 1))
    fi
    # Heading, then at least 256 KiB of filler. The pipe form is what other callers use.
    # pipefail is on only inside the substitution, so a writer SIGPIPE is this pipeline's status.
    sig_filler=$(awk 'BEGIN { for (i = 0; i < 8192; i++) print "filler-line-0123456789-0123456789-0123456789" }')
    if [ "${#sig_filler}" -lt 262144 ]; then
        echo "FAIL SIGPIPE setup: filler is ${#sig_filler} bytes, want at least 262144" >&2
        exit 1
    fi
    big_ok=$(printf '## [0.9.14] - 2026-12-15\n%s\n' "$sig_filler")
    big_tmr=$(printf '## [0.9.14] - 2026-12-16\n%s\n' "$sig_filler")
    big_bad=$(printf '## [0.9.14] - 2026-02-30\n%s\n' "$sig_filler")
    out=$(set -o pipefail; printf '%s\n' "$big_ok" | changelog_date_gate - 0.9.14 2026-12-15 2>"$d/err"); rc=$?
    if [ "$rc" = 0 ]; then
        echo "ok   SIGPIPE: pipe form, matching heading plus 256 KiB filler exits 0"
    else
        echo "FAIL SIGPIPE: pipe form, matching heading plus 256 KiB filler (exit $rc, want 0)"; bad=$((bad + 1))
    fi
    out=$(changelog_date_gate - 0.9.14 2026-12-15 <<<"$big_ok" 2>"$d/err"); rc=$?
    if [ "$rc" = 0 ]; then
        echo "ok   SIGPIPE: here-string form, matching heading plus 256 KiB filler exits 0"
    else
        echo "FAIL SIGPIPE: here-string form, matching heading plus 256 KiB filler (exit $rc, want 0)"; bad=$((bad + 1))
    fi
    out=$(set -o pipefail; printf '%s\n' "$big_tmr" | changelog_date_gate - 0.9.14 2026-12-15 2>"$d/err"); rc=$?
    if [ "$rc" = 3 ]; then
        echo "ok   SIGPIPE: pipe form, tomorrow heading (2026-12-16) plus 256 KiB filler exits 3"
    else
        echo "FAIL SIGPIPE: pipe form, tomorrow heading plus 256 KiB filler (exit $rc, want 3; stdout: [$out])"; bad=$((bad + 1))
    fi
    out=$(set -o pipefail; printf '%s\n' "$big_bad" | changelog_date_gate - 0.9.14 2026-12-15 2>"$d/err"); rc=$?
    if [ "$rc" = 1 ]; then
        echo "ok   SIGPIPE: pipe form, invalid-date heading plus 256 KiB filler exits 1"
    else
        echo "FAIL SIGPIPE: pipe form, invalid-date heading plus 256 KiB filler (exit $rc, want 1; stdout: [$out])"; bad=$((bad + 1))
    fi
fi

# Child runs. A child must not spawn these again.
if [ "$child" = 0 ]; then
    # GREP_OPTIONS=-n numbers grep hits, so "grep '^GIT_'" does not yield names unset can use.
    gdecoy="$d/grep-decoy"
    mkdir -p "$gdecoy" || { echo "FAIL GREP_OPTIONS setup: mkdir" >&2; exit 1; }
    git init -q "$gdecoy" || { echo "FAIL GREP_OPTIONS setup: git init" >&2; exit 1; }
    git -C "$gdecoy" config user.email decoy@example.invalid || { echo "FAIL GREP_OPTIONS setup: email" >&2; exit 1; }
    git -C "$gdecoy" config user.name Decoy || { echo "FAIL GREP_OPTIONS setup: name" >&2; exit 1; }
    echo decoy > "$gdecoy/file" || { echo "FAIL GREP_OPTIONS setup: file" >&2; exit 1; }
    git -C "$gdecoy" add -A || { echo "FAIL GREP_OPTIONS setup: add" >&2; exit 1; }
    git -C "$gdecoy" commit -q -m one || { echo "FAIL GREP_OPTIONS setup: commit" >&2; exit 1; }
    gsent="$d/grep-sentinel-index"
    rm -f "$gsent"
    env GREP_OPTIONS=-n \
        GIT_INDEX_FILE="$gsent" \
        GIT_DIR="$gdecoy/.git" \
        GIT_WORK_TREE="$gdecoy" \
        \
        bash "$here/changelog-date-check.sh" --child >"$d/grep-child.out" 2>&1
    grc=$?
    gn=$(git -C "$gdecoy" rev-list --count HEAD 2>/dev/null || echo missing)
    gtags=$(git -C "$gdecoy" tag 2>/dev/null || true)
    if [ "$grc" = 0 ] && [ "$gn" = 1 ] && [ -z "$gtags" ] && [ ! -e "$gsent" ] && grep -q 'changelog-date-check: all passed' "$d/grep-child.out"; then
        echo "ok   GREP_OPTIONS: child passed, decoy still 1 commit and no tags, sentinel index was not created"
    else
        echo "FAIL GREP_OPTIONS: commits=$gn tags=[$gtags] sentinel_exists=$([ -e "$gsent" ] && echo yes || echo no) child exit $grc: $(tail -3 "$d/grep-child.out" | tr '\n' ' ')"; bad=$((bad + 1))
    fi

    # An inherited gate_tmp_unguarded must not be deleted.
    inh="$d/inherited-unguarded"
    mkdir -p "$inh" || { echo "FAIL guard inherited setup: mkdir" >&2; exit 1; }
    printf 'keep\n' > "$inh/file" || { echo "FAIL guard inherited setup: file" >&2; exit 1; }
    inh_before=$(cksum "$inh/file") || { echo "FAIL guard inherited setup: cksum" >&2; exit 1; }
    env gate_tmp_unguarded="$inh" \
        bash "$here/changelog-date-check.sh" --child >"$d/inh-child.out" 2>&1
    inh_rc=$?
    inh_after=$(cksum "$inh/file" 2>/dev/null || echo missing)
    if [ "$inh_rc" = 0 ] && [ -d "$inh" ] && [ "$inh_before" = "$inh_after" ] && grep -q 'changelog-date-check: all passed' "$d/inh-child.out"; then
        echo "ok   guard: inherited gate_tmp_unguarded sentinel is untouched and the child passed"
    else
        echo "FAIL guard: inherited gate_tmp_unguarded (child exit $inh_rc cksum_before=[$inh_before] cksum_after=[$inh_after] dir=$([ -d "$inh" ] && echo yes || echo no)): $(tail -3 "$d/inh-child.out" | tr '\n' ' ')"; bad=$((bad + 1))
    fi

    # The harness's own mktemp returns a non-empty directory. The guard must fail closed.
    stubbin="$d/bin-mktemp-guard"
    badtmp="$d/mktemp-nonempty"
    mkdir -p "$stubbin" "$badtmp" || { echo "FAIL guard mktemp setup: mkdir" >&2; exit 1; }
    printf 'keep\n' > "$badtmp/file" || { echo "FAIL guard mktemp setup: file" >&2; exit 1; }
    bad_before=$(cksum "$badtmp/file") || { echo "FAIL guard mktemp setup: cksum" >&2; exit 1; }
    bad_list=$(ls -A "$badtmp") || { echo "FAIL guard mktemp setup: ls" >&2; exit 1; }
    cat > "$stubbin/mktemp" <<EOF
#!/bin/bash
printf '%s\n' $(printf %q "$badtmp")
EOF
    chmod +x "$stubbin/mktemp" || { echo "FAIL guard mktemp setup: chmod" >&2; exit 1; }
    env PATH="$stubbin:$PATH" \
        bash "$here/changelog-date-check.sh" --child >"$d/mktemp-child.out" 2>&1
    bad_rc=$?
    bad_after=$(cksum "$badtmp/file" 2>/dev/null || echo missing)
    bad_list_after=$(ls -A "$badtmp" 2>/dev/null || echo missing)
    if [ "$bad_rc" != 0 ] && grep -qF "tmp guard did not pass for '$badtmp'" "$d/mktemp-child.out" && [ "$bad_before" = "$bad_after" ] && [ "$bad_list" = "$bad_list_after" ]; then
        echo "ok   guard: stub mktemp non-empty dir exits non-zero with a FAIL line and leaves the dir untouched"
    else
        echo "FAIL guard: stub mktemp (exit $bad_rc want non-zero; cksum_same=$([ "$bad_before" = "$bad_after" ] && echo yes || echo no) list_before=[$bad_list] list_after=[$bad_list_after]): $(tail -5 "$d/mktemp-child.out" | tr '\n' ' ')"; bad=$((bad + 1))
    fi
fi

today_after=$(TZ=America/Boise /bin/date +%F) || { echo "FAIL changelog-date-check: could not re-read America/Boise date" >&2; exit 1; }
if [ "$today" != "$today_after" ]; then
    echo "FAIL changelog-date-check: America/Boise date rolled from $today to $today_after during the run; run it again" >&2
    exit 1
fi
[ "$bad" = 0 ] && echo "changelog-date-check: all passed" || echo "changelog-date-check: $bad FAILED" >&2
exit "$bad"
