#!/bin/bash
# Scripts/gate-tests.sh: runs the shell tests of the release and test GATES
# (each builds temporary inputs and shows its gate failing on bad input and
# passing on good), plus the repo's other script tests. Run by CI (tests.yml).
#
#   Scripts/gate-tests.sh
#
# Exit status: 0 when every test passed. Script tests are named explicitly or
# match *-hook-check.sh / verify-*-check.sh (a new one is picked up on landing);
# the *-check.sh scripts that launch the app are not script tests.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
tests=" snapshot-gates-check e2e-exit-check "
for f in "$here"/*-hook-check.sh "$here"/verify-*-check.sh; do
    [ -f "$f" ] || continue
    n="$(basename "$f" .sh)"
    case "$tests" in *" $n "*) ;; *) tests="$tests$n " ;; esac
done
bad=0
for t in $tests; do
    echo "=== $t"
    if bash "$here/$t.sh"; then echo "=== $t: PASS"; else echo "=== $t: FAIL"; bad=$((bad + 1)); fi
done
[ "$bad" = 0 ] && echo "gate-tests: all passed" || echo "gate-tests: $bad FAILED" >&2
exit "$bad"
