#!/bin/bash
# Scripts/gate-tests.sh: runs the shell tests of the release and test GATES
# (each builds temporary inputs and shows its gate failing on bad input and
# passing on good), plus the repo's other script tests. Run by CI (tests.yml).
#
#   Scripts/gate-tests.sh
#
# Exit status: 0 when every test passed. Script tests are named explicitly or
# match *-hook-check.sh / verify-*-check.sh (a new one is picked up on landing; required
# ones are named so that deleting or renaming one fails CI);
# the *-check.sh scripts that launch the app are not script tests.
set -u
# GATE_TESTS_DIR: only for gate-tests-check.sh. Set but empty is refused: `:-` would
# treat it as unset and silently run the real scripts dir.
if [ "${GATE_TESTS_DIR+set}" = set ] && [ -z "$GATE_TESTS_DIR" ]; then
    echo "gate-tests: GATE_TESTS_DIR is set but empty; refusing to fall back to the real scripts dir" >&2
    exit 1
fi
here="${GATE_TESTS_DIR:-$(cd "$(dirname "$0")" && pwd)}"
# REQUIRED tests are listed explicitly: a missing or renamed one fails (bash cannot open it) instead of
# silently dropping out of CI. The glob below only ADDS new ones.
required="snapshot-gates-check launch-check-stub-check e2e-exit-check verify-stamp-check prepush-hook-check gate-tests-check e2e-selfupdate-checks gates-fail-closed-check changelog-date-check publish-release-check"
# gate-tests-check.sh reads the list from here, so there is one list.
if [ "${1:-}" = --list-required ]; then printf '%s\n' $required; exit 0; fi
tests=" $required "
for f in "$here"/*-hook-check.sh "$here"/verify-*-check.sh; do
    [ -f "$f" ] || continue
    n="$(basename "$f" .sh)"
    case "$tests" in *" $n "*) ;; *) tests="$tests$n " ;; esac
done
bad=0
for t in $tests; do
    echo "=== $t"
    arg=""; [ "$t" = e2e-selfupdate-checks ] && arg="--self-test"   # sourced by e2e-selfupdate.sh; it needs the flag to run
    if bash "$here/$t.sh" $arg; then echo "=== $t: PASS"; else echo "=== $t: FAIL"; bad=$((bad + 1)); fi
done
[ "$bad" = 0 ] && echo "gate-tests: all passed" || echo "gate-tests: $bad FAILED" >&2
exit "$bad"
