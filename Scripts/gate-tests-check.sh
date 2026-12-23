#!/bin/bash
# Scripts/gate-tests-check.sh: gate-tests.sh must FAIL when a required script test is missing
# (it used to pick them up only by glob, so a deleted or renamed one dropped out of CI silently).
set -u
here="$(cd "$(dirname "$0")" && pwd)"
req=$(bash "$here/gate-tests.sh" --list-required) && [ -n "$req" ] || { echo "FAIL gate-tests-check: gate-tests.sh gave no list of required tests" >&2; exit 1; }
bad=0
run() { # $1 = label, $2 = expected exit (0 or nonzero), $3.. = required names to leave out
    local label=$1 want=$2; shift 2
    # Fail closed: an empty dir would make GATE_TESTS_DIR="" and the case
    # would run against the real scripts dir, a meaningless verdict.
    local d; d=$(mktemp -d) || { echo "FAIL gate-tests-check: mktemp -d failed" >&2; exit 1; }
    [ -n "$d" ] && [ -d "$d" ] || { echo "FAIL gate-tests-check: mktemp -d gave no directory ('$d')" >&2; exit 1; }
    for n in $req; do
        case " $* " in *" $n "*) continue ;; esac
        printf '#!/bin/bash\nexit 0\n' > "$d/$n.sh"
    done
    GATE_TESTS_DIR="$d" bash "$here/gate-tests.sh" >/dev/null 2>&1; rc=$?
    rm -r "$d"
    if { [ "$want" = 0 ] && [ "$rc" = 0 ]; } || { [ "$want" != 0 ] && [ "$rc" != 0 ]; }; then
        echo "ok   $label (exit $rc)"
    else
        echo "FAIL $label (exit $rc, want $want)"; bad=$((bad + 1))
    fi
}
run "all required present: passes" 0
for t in $req; do run "$t missing: fails" 1 "$t"; done
[ "$bad" = 0 ] && echo "=== gate-tests-check: PASS" || echo "=== gate-tests-check: $bad FAILED"
exit "$bad"
