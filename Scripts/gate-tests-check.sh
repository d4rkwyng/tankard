#!/bin/bash
# Scripts/gate-tests-check.sh: gate-tests.sh must FAIL when a required script test is missing
# (it used to pick them up only by glob, so a deleted or renamed one dropped out of CI silently).
set -u
here="$(cd "$(dirname "$0")" && pwd)"
req="snapshot-gates-check launch-check-stub-check e2e-exit-check verify-stamp-check prepush-hook-check gate-tests-check e2e-selfupdate-checks gates-fail-closed-check changelog-date-check publish-release-check"
bad=0
run() { # $1 = label, $2 = expected exit (0 or nonzero), $3.. = required names to leave out
    local label=$1 want=$2; shift 2
    # Fail closed (tank-astra-109): an empty dir would make GATE_TESTS_DIR="" and the case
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
run "verify-stamp-check missing: fails" 1 verify-stamp-check
run "prepush-hook-check missing: fails" 1 prepush-hook-check
run "e2e-selfupdate-checks missing: fails" 1 e2e-selfupdate-checks
run "gates-fail-closed-check missing: fails" 1 gates-fail-closed-check
[ "$bad" = 0 ] && echo "=== gate-tests-check: PASS" || echo "=== gate-tests-check: $bad FAILED"
exit "$bad"
