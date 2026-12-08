#!/bin/bash
# Scripts/e2e-exit-check.sh: checks the exit verdict at the end of Scripts/e2e.sh.
# It takes the script's own tail (from the "e2e summary" line to the end) and
# runs it under the script's shell options with made-up RESULTS: a FAIL line
# must give exit 1 even when it comes first and the output is large, no
# results must give exit 1, and all-PASS must give exit 0.
#
# TANKARD_SCRIPTS_ROOT=<dir> points the check at another checkout, to show it
# failing against the unfixed script.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${TANKARD_SCRIPTS_ROOT:-$(cd "$here/.." && pwd)}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0
want() { if [ "$3" = "$2" ]; then echo "ok   $1 (exit $3)"; else echo "FAIL $1 (exit $3, want $2)"; fails=$((fails+1)); fi; }
awk '/^echo "e2e summary/ { f = 1 } f' "$ROOT/Scripts/e2e.sh" > "$tmp/tail.sh"
[ -s "$tmp/tail.sh" ] || { echo "FAIL no e2e summary tail found in e2e.sh"; exit 1; }
verdict() { # results-setup-code
    { echo 'set -uo pipefail'; echo 'OUT=x'; echo "$1"; cat "$tmp/tail.sh"; } > "$tmp/run.sh"
    bash "$tmp/run.sh" > /dev/null 2>&1
}
pad='scenario/N: PASS (padding padding padding padding padding padding padding padding padding)'
verdict 'RESULTS=("a/b: FAIL (first)"); for i in $(seq 1 3000); do RESULTS+=("scenario/$i: PASS (padding padding padding padding padding padding padding padding padding)"); done'; want "an early FAIL among 3000 large result lines -> exit 1" 1 $?
verdict 'RESULTS=("a/b: PASS" "c/d: FAIL (last)")'; want "a FAIL result -> exit 1" 1 $?
verdict 'RESULTS=()'; rc=$?; [ "$rc" != 0 ] && rc=1; want "no results at all -> exit 1" 1 $rc
verdict 'RESULTS=("a/b: PASS" "c/d: SKIP (other Tankard)")'; want "happy: PASS and SKIP only -> exit 0" 0 $?
exit $fails
