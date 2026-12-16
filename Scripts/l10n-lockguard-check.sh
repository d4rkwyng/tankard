#!/bin/bash
# Scripts/l10n-lockguard-check.sh [--ci] [--grant-timeout SECS] [--deny-grants] [path/to/l10n.py]
# l10n.py extract/check must refuse to start their swift build outside the fleet heavy lock,
# and must not care about env vars. A fake `swift` on PATH records whether a build was reached,
# so no real build runs.
# PRIVATE LANES: every lock case runs against COPIES of heavy-lock.sh and with-heavy-lock.sh under a temp
# fleet home ($tmp/fleet-home, used as HOME), so locks, queues, tickets, stamps and logs live under $tmp. The check
# never queues on, holds or reads the real build/build2/build3 lanes, so it cannot wait behind a land (it used to, and
# two lands died on "build2 not granted in time"). Load and swap readings are faked (HL_SYSCTL), the grant stagger is
# off (STAGGER_SECS=0) and External build-cache redirects are off (EXT_BUILD=0); nothing here boots or shuts down a
# simulator (the wrapper only does that on the default build lane, and no case uses it).
# Cases: (1) refused outside the lock, no build; (2) still refused with GITHUB_ACTIONS=true;
# (3) allowed under with-heavy-lock.sh on a (private) build2 lane (build reached); (4) lock script absent
# (HOME pointed at a temp dir, as on CI): allowed; (5) lane held by ANOTHER process (this pins the
# ancestor check): refused, no build; (6) allowed from a grandchild of the holder (wrapper, bash, python3).
# --ci: only what a runner can prove: this script and l10n.py parse, and with the lock script
#   absent extract/check are not refused. Cases (1)-(3), (5), (6) need the fleet lock and are skipped.
# --grant-timeout SECS (default 60): one budget for every private-lane grant wait in this run (cases 3, 5, 6).
#   Nothing else can hold a private lane, so a grant is immediate; when the budget runs out anyway the script prints
#   "l10n guard check: build2 not granted in time" and exits 1 (the wrapper's own wait is capped to the remaining
#   budget). A test argument, not an env var.
# --deny-grants: test only (Scripts/l10n-gate-check.sh): the faked load reading is 99, so the private lane never grants
#   and the timeout path above can be exercised.
# Cases (1)-(3), (5), (6) run the wrapper from a non-git cwd (the copied wrapper's worktree check never matters there).
# The "outside" cases name HEAVY_LANE=build3: any lane name works against the empty private lanes.
set -u
ci=0; budget=60; deny=0; l10n=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ci) ci=1 ;;
    --grant-timeout) shift; budget="${1:-}" ;;
    --deny-grants) deny=1 ;;
    *) l10n="$1" ;;
  esac
  shift
done
case "$budget" in ''|*[!0-9]*) echo "l10n-lockguard-check: --grant-timeout needs whole seconds" >&2; exit 2 ;; esac
root="$(cd "$(dirname "$0")/.." && pwd -P)"
[ -n "$l10n" ] || l10n="$root/Scripts/l10n.py"
real_lock="$HOME/Orchestrator/scratch/heavy-lock.sh"
real_wrap="$HOME/Orchestrator/t3-m4/scripts/with-heavy-lock.sh"
tmp="$(mktemp -d)" || exit 1
[ -n "$tmp" ] && [ -d "$tmp" ] || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/home"
# Private fleet home: copies of the lane scripts, so the real lanes are never touched.
fh="$tmp/fleet-home"
lock="$fh/Orchestrator/scratch/heavy-lock.sh"
wrap="$fh/Orchestrator/t3-m4/scripts/with-heavy-lock.sh"
printf '#!/bin/sh\ntouch "%s/build-started"\nexit 1\n' "$tmp" > "$tmp/bin/swift"
chmod +x "$tmp/bin/swift"
# Fake sysctl for heavy-lock.sh's load/swap caps (HL_SYSCTL): low load, or 99 with --deny-grants.
printf '#!/bin/sh\ncase "$2" in vm.loadavg) echo "{ %s 0.10 0.10 }" ;; vm.swapusage) echo "total = 0.00M  used = 0.00M  free = 0.00M  (encrypted)" ;; esac\n' "$([ $deny = 1 ] && echo 99.00 || echo 0.10)" > "$tmp/bin/fake-sysctl"
chmod +x "$tmp/bin/fake-sysctl"
# lanes <cmd...>: run <cmd> against the private lanes. HOME is the fleet home, every lane-location override is cleared.
lanes() {
  env -u HEAVY_LOCK_ROOT -u HEAVY_LOCK_SH -u HEAVY_LOCK_BASE -u HEAVY_STAMP_DIR -u LANDFIRST_QDIR -u HEAVY_G4BOOT_DIR -u EXT_OFF_FILE \
    HOME="$fh" HL_SYSCTL="$tmp/bin/fake-sysctl" HL_HOSTNAME=l10n-guard-check STAGGER_SECS=0 EXT_BUILD=0 "$@"
}
fails=0
check() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3 (got $1, want $2)"; fails=$((fails+1)); fi; }
run() {  # run <mode> [env...]: sets rc, out, built. HOME is the private fleet home unless the caller passes HOME=...
  rm -f "$tmp/build-started"
  out="$(cd "$root" && lanes env PATH="$tmp/bin:$PATH" "${@:2}" python3 "$l10n" "$1" 2>&1)"; rc=$?
  built=0; [ -e "$tmp/build-started" ] && built=1
}
deadline=$(( $(date +%s) + budget ))
remaining() { echo $(( deadline - $(date +%s) )); }
not_granted() { echo "l10n guard check: build2 not granted in time"; exit 1; }
# grant_run <name> <cmd...>: run <cmd> under build2 from a non-git cwd with the wait capped to the budget.
grant_run() {
  local left; left=$(remaining); [ "$left" -gt 0 ] || { echo "l10n guard check: build2 not granted in time"; return 124; }
  (cd "$tmp" && lanes env PATH="$tmp/bin:$PATH" HEAVY_LANE=build2 HEAVY_WAIT_MAX="$left" zsh "$wrap" "$1" -- "${@:2}")
  [ $? -ne 124 ] || { echo "l10n guard check: build2 not granted in time"; return 124; }
}

# Parse: this script and l10n.py (always).
bash -n "$0"; check $? 0 "l10n-lockguard-check.sh parses"
python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$l10n"; check $? 0 "l10n.py parses"

have_lock=0; [ -f "$real_lock" ] && [ -f "$real_wrap" ] && have_lock=1
if [ $ci = 0 ] && [ $have_lock = 1 ]; then
  mkdir -p "$(dirname "$lock")" "$(dirname "$wrap")" || exit 1
  cp -p "$real_lock" "$lock" && cp -p "$real_wrap" "$wrap" || { echo "FAIL could not copy the lane scripts"; exit 1; }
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
  # (5) another process holds the private build2 lane (until the release file appears, self-expiring after 60 s); we run from outside it.
  rm -f "$tmp/build-started" "$tmp/release"
  left=$(remaining); [ "$left" -gt 0 ] || not_granted
  (cd "$tmp" && lanes env HEAVY_LANE=build2 HEAVY_WAIT_MAX="$left" zsh "$wrap" l10n-guard-holder -- \
     sh -c 'i=0; while [ ! -e "$0" ] && [ $i -lt 300 ]; do sleep 0.2; i=$((i+1)); done' "$tmp/release" >"$tmp/holder.out" 2>&1) &
  holder=$!
  up=1
  while [ "$(remaining)" -gt 0 ]; do
    lanes env HEAVY_LANE=build2 zsh "$lock" held >/dev/null 2>&1 && grep -q "holds the build2 lane" "$tmp/holder.out" && { up=0; break; }
    sleep 0.3
  done
  if [ $up != 0 ]; then
    touch "$tmp/release"; wait $holder   # its own wait is capped to the same budget, so it ends by itself
    not_granted
  fi
  check $up 0 "another process holds build2 (held shows it)"
  for mode in extract check; do
    run $mode HEAVY_LANE=build2
    [ $rc -ne 0 ] && [ $built = 0 ]; check $? 0 "$mode from outside another process's build2 hold is refused, no build"
    case "$out" in *"not an ancestor"*) m=0 ;; *) m=1 ;; esac
    check $m 0 "$mode refusal says the holder is not an ancestor"
  done
  touch "$tmp/release"; wait $holder   # the holder ends on the release file; the private lane is free again after this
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
