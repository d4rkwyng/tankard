#!/bin/bash
# Scripts/l10n-lockguard-check.sh [l10n.py]: l10n.py extract/check must refuse to start their swift
# build outside the fleet heavy lock, and must not care about env vars. A fake `swift` on PATH
# records whether a build was reached, so no real build runs.
# Cases: (1) refused outside the lock, no build; (2) still refused with GITHUB_ACTIONS=true;
# (3) allowed under with-heavy-lock.sh on build2 (build reached); (4) lock script absent
# (HOME pointed at a temp dir, as on CI): allowed. (1)-(3) need the fleet lock, so they are
# skipped where it does not exist.
set -u
root="$(cd "$(dirname "$0")/.." && pwd -P)"
l10n="${1:-$root/Scripts/l10n.py}"
lock="$HOME/Orchestrator/scratch/heavy-lock.sh"
wrap="$HOME/Orchestrator/t3-m4/scripts/with-heavy-lock.sh"
tmp="$(mktemp -d)" || exit 1
[ -n "$tmp" ] && [ -d "$tmp" ] || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/home"
printf '#!/bin/sh\ntouch "%s/build-started"\nexit 1\n' "$tmp" > "$tmp/bin/swift"
chmod +x "$tmp/bin/swift"
fails=0
check() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3 (got $1, want $2)"; fails=$((fails+1)); fi; }
run() {  # run <mode> [env...]: sets rc, out, built
  rm -f "$tmp/build-started"
  out="$(cd "$root" && env PATH="$tmp/bin:$PATH" "${@:2}" python3 "$l10n" "$1" 2>&1)"; rc=$?
  built=0; [ -e "$tmp/build-started" ] && built=1
}
if [ -x "$lock" ] || [ -f "$lock" ]; then
  for mode in extract check; do
    run $mode; r=$rc
    [ $r -ne 0 ]; check $? 0 "$mode outside the lock exits non-zero (rc $r)"
    check $built 0 "$mode outside the lock starts no build"
    case "$out" in *"with-heavy-lock.sh"*"Scripts/l10n.py $mode"*) m=0 ;; *) m=1 ;; esac
    check $m 0 "$mode refusal names the with-heavy-lock fix"
    run $mode GITHUB_ACTIONS=true CI=true
    [ $rc -ne 0 ]; check $? 0 "$mode with GITHUB_ACTIONS=true is still refused"
    check $built 0 "$mode with GITHUB_ACTIONS=true starts no build"
    run $mode HEAVY_LANE=build2
    [ $rc -ne 0 ] && [ $built = 0 ]; check $? 0 "$mode with HEAVY_LANE=build2 set but no lock is refused"
  done
  if [ -x "$wrap" ] || [ -f "$wrap" ]; then
    rm -f "$tmp/build-started"
    (cd "$root" && PATH="$tmp/bin:$PATH" HEAVY_LANE=build2 HEAVY_WAIT_MAX=900 zsh "$wrap" l10n-guard-check -- python3 "$l10n" check) >"$tmp/under.out" 2>&1
    built=0; [ -e "$tmp/build-started" ] && built=1
    check $built 1 "check under HEAVY_LANE=build2 with-heavy-lock.sh reaches the build"
    grep -q "refused" "$tmp/under.out"; check $? 1 "no refusal under the lock"
  else echo "skip under-lock case (no with-heavy-lock.sh)"; fi
else echo "skip lock cases (no $lock on this machine)"; fi
# Lock script absent: HOME is an empty temp dir, as on CI.
for mode in extract check; do
  run $mode HOME="$tmp/home"
  check $built 1 "$mode with the lock script absent reaches the build"
  case "$out" in *refused*) m=1 ;; *) m=0 ;; esac
  check $m 0 "$mode with the lock script absent is not refused"
done
[ $fails = 0 ] && echo "l10n-lockguard-check: all ok" || echo "l10n-lockguard-check: $fails FAILED"
[ $fails = 0 ]
