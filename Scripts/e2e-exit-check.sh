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
tmp="$(mktemp -d)" || { echo "FAIL e2e-exit-check: mktemp -d failed" >&2; exit 1; }
[ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL e2e-exit-check: mktemp -d gave no directory" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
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
# The isolation check passes when nothing ran; that alone must not make a green run
verdict 'RESULTS=("isolation/real-defaults: PASS (net.mindtricks.tankard unchanged, md5 absent)")'; want "[76] only the isolation check recorded (the app never ran) -> exit 1" 1 $?
verdict 'RESULTS=("formula: SKIP (hello installed)" "restore: SKIP (tap exists)" "isolation/real-defaults: PASS (unchanged)")'; want "[76] only SKIP results plus the isolation check (the app never ran) -> exit 1" 1 $?
verdict 'RESULTS=("settings/1-on: PASS (1 passed, 0 failed, 0 skipped)" "isolation/real-defaults: PASS (unchanged)")'; want "[76] control: a scenario PASS plus the isolation check -> exit 0" 0 $?

# ---- Run_phase must not record PASS on exit code 0 alone -------------------
# run_phase is taken out of e2e.sh as it stands and run against a fake app (BIN) that exits as told.
awk '/^record\(\) \{/ { print } /^run_phase\(\) \{/ { f = 1 } f { print } f && /^}/ { f = 0 }' "$ROOT/Scripts/e2e.sh" > "$tmp/run_phase.sh"
[ -s "$tmp/run_phase.sh" ] && grep -q '^run_phase()' "$tmp/run_phase.sh" || { echo "FAIL run_phase not found in e2e.sh"; fails=$((fails+1)); }
phase_result() { # fake-app-body -> prints the RESULTS line run_phase recorded
    local fake="$tmp/fakeapp" out="$tmp/phase-out"
    printf '#!/bin/bash\n%s\n' "$1" > "$fake"; chmod +x "$fake"; rm -rf "$out"
    { echo 'set -uo pipefail'; echo "BIN=$fake ORIG_BIN=/nonexistent/orig APP=fake OUT=$out SUITE=x PHASE_TIMEOUT=20 RESULTS=()"
      cat "$tmp/run_phase.sh"; echo 'run_phase sc ph <<<step >/dev/null; printf "%s\n" "${RESULTS[@]}"'; } > "$tmp/phase.sh"
    bash "$tmp/phase.sh" 2>/dev/null | grep '^sc/ph:'
}
good='echo "e2e: script steps.txt: 3 passed, 0 failed, 1 skipped" >&2'
r=$(phase_result "$good; exit 0");                                    case $r in *"sc/ph: PASS"*) ok_=0;; *) ok_=1;; esac; want "[51] control: exit 0 with the completion line -> PASS" 0 $ok_
r=$(phase_result 'exit 0');                                           case $r in *"sc/ph: FAIL"*) ok_=0;; *) ok_=1;; esac; want "[51] exit 0 and no completion line -> FAIL (got: $r)" 0 $ok_
r=$(phase_result 'echo "e2e: script steps.txt: 2 passed, 1 failed, 0 skipped" >&2; exit 0'); case $r in *"sc/ph: FAIL"*) ok_=0;; *) ok_=1;; esac; want "[51] exit 0 with '1 failed' in the completion line -> FAIL" 0 $ok_
r=$(phase_result "$good; exit 1");                                    case $r in *"sc/ph: FAIL"*) ok_=0;; *) ok_=1;; esac; want "[51] control: exit 1 -> FAIL" 0 $ok_

# ---- The settings scenario with an unwritable OUT must not record a pass ------
# scenario_settings, fresh_state and run_phase are taken from e2e.sh as they stand; the fake app is
# well behaved (exit 0 with a good completion line), so only the unwritable output dir can fail it.
awk '/^record\(\) \{/ { print } /^(fresh_state|run_phase|scenario_settings)\(\) \{/ { f = 1 } f { print } f && /^}/ { f = 0 }' "$ROOT/Scripts/e2e.sh" > "$tmp/settings.sh"
grep -q '^scenario_settings()' "$tmp/settings.sh" || { echo "FAIL scenario_settings not found in e2e.sh"; fails=$((fails+1)); }
settings_results() { # out-dir-setup -> the RESULTS lines
    local out="$tmp/set-out" fake="$tmp/fakeapp2"
    printf '#!/bin/bash\necho "e2e: script steps.txt: 9 passed, 0 failed, 0 skipped" >&2\nexit 0\n' > "$fake"; chmod +x "$fake"
    chmod -R u+w "$out" 2>/dev/null; rm -rf "$out"; mkdir -p "$out"; eval "$1"
    { echo 'set -uo pipefail'; echo 'delete_suite() { :; }'; echo "BIN=$fake ORIG_BIN=/nonexistent/orig APP=fake OUT=$out SUITE=x PHASE_TIMEOUT=20 RESULTS=()"
      cat "$tmp/settings.sh"; echo 'scenario_settings >/dev/null 2>&1; printf "%s\n" "${RESULTS[@]+"${RESULTS[@]}"}"'; } > "$tmp/settings-run.sh"
    bash "$tmp/settings-run.sh" 2>/dev/null
    chmod -R u+w "$out" 2>/dev/null
}
r=$(settings_results ':')
case $r in *": PASS"*": PASS"*) ok_=0;; *) ok_=1;; esac; want "[76] control: a writable OUT records the settings phases as PASS" 0 $ok_
r=$(settings_results 'chmod 555 "$out"')
case $r in *": PASS"*) ok_=1;; *) ok_=0;; esac; want "[76] unwritable OUT: no PASS is recorded" 0 $ok_
case $r in *": FAIL"*) ok_=0;; *) ok_=1;; esac; want "[76] unwritable OUT: a FAIL is recorded (not silence)" 0 $ok_
exit $fails
