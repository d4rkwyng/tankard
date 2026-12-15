#!/bin/bash
# Scripts/l10n-lockguard-check.sh [--ci] [--grant-timeout SECS] [path/to/l10n.py]
# l10n.py extract/check must refuse to start their swift build outside the fleet heavy lock,
# and must not care about env vars. A fake `swift` on PATH records whether a build was reached,
# so no real build runs.
# Cases: (1) refused outside the lock, no build; (2) still refused with GITHUB_ACTIONS=true;
# (3) allowed under with-heavy-lock.sh on build2 (build reached); (4) lock script absent
# (HOME pointed at a temp dir, as on CI): allowed; (5) lane held by ANOTHER process (this pins the
# ancestor check): refused, no build; (6) allowed from a grandchild of the holder (wrapper, bash, python3).
# --ci: only what a runner can prove: this script and l10n.py parse, and with the lock script
#   absent extract/check are not refused. Cases (1)-(3), (5), (6) need the fleet lock and are skipped.
# --grant-timeout SECS (default 1200 = 20 min): one budget for every build2 grant wait in this
#   run (cases 3, 5, 6). When it runs out the script prints
#   "l10n guard check: build2 not granted in time" and exits 1; it never waits past it (the
#   wrapper's own wait is capped to the remaining budget). A test argument, not an env var.
# Cases (1)-(3), (5), (6) run the wrapper from a non-git cwd: with-heavy-lock.sh refuses a build2 job on
# the worktree its caller (verify.sh, on the build lane) is using, and these jobs never build there.
# The "outside" cases name HEAVY_LANE=build3: under verify.sh the BUILD lane is held by an ancestor.
set -u
ci=0; budget=1200; l10n=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ci) ci=1 ;;
    --grant-timeout) shift; budget="${1:-}" ;;
    *) l10n="$1" ;;
  esac
  shift
done
case "$budget" in ''|*[!0-9]*) echo "l10n-lockguard-check: --grant-timeout needs whole seconds" >&2; exit 2 ;; esac
root="$(cd "$(dirname "$0")/.." && pwd -P)"
[ -n "$l10n" ] || l10n="$root/Scripts/l10n.py"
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
deadline=$(( $(date +%s) + budget ))
remaining() { echo $(( deadline - $(date +%s) )); }
not_granted() { echo "l10n guard check: build2 not granted in time"; exit 1; }
# grant_run <name> <cmd...>: run <cmd> under build2 from a non-git cwd with the wait capped to the budget.
grant_run() {
  local left; left=$(remaining); [ "$left" -gt 0 ] || { echo "l10n guard check: build2 not granted in time"; return 124; }
  (cd "$tmp" && PATH="$tmp/bin:$PATH" HEAVY_LANE=build2 HEAVY_WAIT_MAX="$left" zsh "$wrap" "$1" -- "${@:2}")
  [ $? -ne 124 ] || { echo "l10n guard check: build2 not granted in time"; return 124; }
}

# Parse: this script and l10n.py (always).
bash -n "$0"; check $? 0 "l10n-lockguard-check.sh parses"
python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$l10n"; check $? 0 "l10n.py parses"

have_lock=0; [ -f "$lock" ] && [ -f "$wrap" ] && have_lock=1
if [ $ci = 0 ] && [ $have_lock = 1 ]; then
  for mode in extract check; do
    run $mode HEAVY_LANE=build3; r=$rc
    [ $r -ne 0 ]; check $? 0 "$mode outside the lock exits non-zero (rc $r)"
    check $built 0 "$mode outside the lock starts no build"
    case "$out" in *"with-heavy-lock.sh"*"Scripts/l10n.py $mode"*) m=0 ;; *) m=1 ;; esac
    check $m 0 "$mode refusal names the with-heavy-lock fix"
    run $mode HEAVY_LANE=build3 GITHUB_ACTIONS=true CI=true
    [ $rc -ne 0 ]; check $? 0 "$mode with GITHUB_ACTIONS=true is still refused"
    check $built 0 "$mode with GITHUB_ACTIONS=true starts no build"
    run $mode HEAVY_LANE=build2
    [ $rc -ne 0 ] && [ $built = 0 ]; check $? 0 "$mode with HEAVY_LANE=build2 set but no lock is refused"
  done
  # (3) under the lock
  rm -f "$tmp/build-started"
  grant_run l10n-guard-check python3 "$l10n" check >"$tmp/under.out" 2>&1; g=$?
  [ $g = 124 ] && { cat "$tmp/under.out"; exit 1; }
  built=0; [ -e "$tmp/build-started" ] && built=1
  check $built 1 "check under HEAVY_LANE=build2 with-heavy-lock.sh reaches the build"
  grep -q "refused" "$tmp/under.out"; check $? 1 "no refusal under the lock"
  # (5) another process holds build2 (self-expiring sleep); we run from outside it.
  rm -f "$tmp/build-started"
  left=$(remaining); [ "$left" -gt 0 ] || not_granted
  (cd "$tmp" && HEAVY_LANE=build2 HEAVY_WAIT_MAX="$left" zsh "$wrap" l10n-guard-holder -- sleep 40 >"$tmp/holder.out" 2>&1) &
  holder=$!
  up=1
  while [ "$(remaining)" -gt 0 ]; do
    HEAVY_LANE=build2 zsh "$lock" held >/dev/null 2>&1 && grep -q "holds the build2 lane" "$tmp/holder.out" && { up=0; break; }
    sleep 2
  done
  if [ $up != 0 ]; then
    wait $holder   # its own wait is capped to the same budget, so it ends by itself
    not_granted
  fi
  check $up 0 "another process holds build2 (held shows it)"
  for mode in extract check; do
    run $mode HEAVY_LANE=build2
    [ $rc -ne 0 ] && [ $built = 0 ]; check $? 0 "$mode from outside another process's build2 hold is refused, no build"
    case "$out" in *"not an ancestor"*) m=0 ;; *) m=1 ;; esac
    check $m 0 "$mode refusal says the holder is not an ancestor"
  done
  wait $holder   # the sleep expires by itself; the lane is free again after this
  # (6) grandchild: wrapper -> bash -> python3 (as verify.sh runs it)
  rm -f "$tmp/build-started"
  grant_run l10n-guard-gc bash -c 'python3 "$0" check; rc=$?; exit $rc' "$l10n" >"$tmp/gc.out" 2>&1; g=$?
  [ $g = 124 ] && { cat "$tmp/gc.out"; exit 1; }
  built=0; [ -e "$tmp/build-started" ] && built=1
  check $built 1 "check from a grandchild of the holder reaches the build"
elif [ $ci = 0 ]; then
  echo "skip lock cases (no fleet lock on this machine)"
else
  echo "skip lock cases (--ci)"
fi
# Lock script absent: HOME is an empty temp dir, as on CI.
for mode in extract check; do
  run $mode HOME="$tmp/home"
  check $built 1 "$mode with the lock script absent reaches the build"
  case "$out" in *refused*) m=1 ;; *) m=0 ;; esac
  check $m 0 "$mode with the lock script absent is not refused"
done
[ $fails = 0 ] && echo "l10n-lockguard-check: all ok" || echo "l10n-lockguard-check: $fails FAILED"
[ $fails = 0 ]
