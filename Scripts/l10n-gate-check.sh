#!/bin/bash
# Scripts/l10n-gate-check.sh: tests Scripts/l10n-gate.sh and its wiring.
# Cases: verify.sh calls l10n-gate.sh; in a throwaway repo the gate skips with ONE log line when
# l10n.py and l10n-lockguard-check.sh equal origin/main, runs the check when either differs, runs it
# when origin/main is missing (fail closed), and passes the check's failure on; and (only where the
# fleet lock exists) the check's grant timeout fires with its exact message against a lane that is
# never granted (HEAVY_LOCK_SH points the wrapper at a fake lock; the timeout is the --grant-timeout argument).
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_CEILING_DIRECTORIES
root="$(cd "$(dirname "$0")/.." && pwd -P)"
fails=0
check() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3 (got $1, want $2)"; fails=$((fails+1)); fi; }
grep -q 'Scripts/l10n-gate.sh' "$root/Scripts/verify.sh"; check $? 0 "verify.sh calls Scripts/l10n-gate.sh"
tmp="$(mktemp -d)" || { echo "l10n-gate-check: mktemp -d failed" >&2; exit 1; }
[ -n "$tmp" ] && [ -d "$tmp" ] || exit 1
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/repo"; mkdir -p "$repo/Scripts" && cd "$repo" || exit 1
git init -q . && git config user.email t@example.invalid && git config user.name t
cp "$root/Scripts/l10n-gate.sh" Scripts/ 2>/dev/null
printf 'print(1)\n' > Scripts/l10n.py
printf '#!/bin/bash\ntouch "%s/check-ran"\nexit "${STUB_RC:-0}"\n' "$tmp" > Scripts/l10n-lockguard-check.sh
chmod +x Scripts/*.sh
git add -A && git commit -qm base && git update-ref refs/remotes/origin/main HEAD
gate() { rm -f "$tmp/check-ran"; out="$(env "$@" bash Scripts/l10n-gate.sh 2>&1)"; rc=$?; ran=0; [ -e "$tmp/check-ran" ] && ran=1; }
gate; check "$rc/$ran" "0/0" "unchanged vs origin/main: check skipped, gate passes"
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ]; check $? 0 "skip logs exactly one line"
git checkout -q -b br
printf 'print(2)\n' > Scripts/l10n.py; git commit -qam "change l10n.py"
gate; check "$rc/$ran" "0/1" "l10n.py changed: check runs and passes"
gate STUB_RC=1; check "$rc/$ran" "1/1" "l10n.py changed, check fails: gate fails"
git reset -q --hard origin/main
printf '# x\n' >> Scripts/l10n-lockguard-check.sh; git commit -qam "change check"
gate; check "$rc/$ran" "0/1" "l10n-lockguard-check.sh changed: check runs"
git reset -q --hard origin/main; git update-ref -d refs/remotes/origin/main
gate; check "$rc/$ran" "0/1" "no origin/main: fails closed, check runs"
# grant timeout (fleet lock only)
lock="$HOME/Orchestrator/scratch/heavy-lock.sh"; wrap="$HOME/Orchestrator/t3-m4/scripts/with-heavy-lock.sh"
if [ -f "$lock" ] && [ -f "$wrap" ]; then
  fake="$tmp/fake-lock.sh"
  printf '#!/bin/zsh\ncase $1 in take|held) exit 1;; *) exit 0;; esac\n' > "$fake"; chmod +x "$fake"
  start=$(date +%s)
  tout="$(HEAVY_LOCK_SH="$fake" "$root/Scripts/l10n-lockguard-check.sh" --grant-timeout 3 2>&1)"; trc=$?
  el=$(( $(date +%s) - start ))
  [ $trc -ne 0 ]; check $? 0 "ungranted build2: check exits non-zero (rc $trc)"
  printf '%s\n' "$tout" | grep -qx 'l10n guard check: build2 not granted in time'; check $? 0 "ungranted build2: exact timeout message"
  [ $el -lt 120 ]; check $? 0 "ungranted build2: gave up in ${el}s with a 3 s budget, no hang"
else echo "skip grant-timeout case (no fleet lock on this machine)"; fi
[ $fails = 0 ] && echo "l10n-gate-check: all ok" || echo "l10n-gate-check: $fails FAILED"
[ $fails = 0 ]
