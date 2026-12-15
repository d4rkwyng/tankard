#!/bin/bash
# Scripts/prepush-hook-check.sh: checks .githooks/pre-push in a throwaway repo.
# Cases: .githooks/pre-push is executable in the index (git skips a hook that is
# not); an annotated tag on the verified HEAD passes; an annotated tag on another
# commit fails, and only because of the HEAD guard (that commit has a VALID stamp,
# and the case also requires the guard's message); a branch push of an unstamped
# HEAD fails (and says there is no stamp).
set -u
# A GIT_* variable exported by the caller would aim every git below at the caller's real repo
# (git init/config/add/commit would rewrite it). Clear them all before any git runs.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_CEILING_DIRECTORIES
root="$(cd "$(dirname "$0")/.." && pwd -P)"   # physical, to compare with pwd -P below
hook="$root/.githooks/pre-push"
fails=0
check() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3 (exit $1, want $2)"; fails=$((fails+1)); fi; }
# tank-astra-77: bash "$hook" below ignores the file mode, but git runs a hook only if it is
# executable. The mode that counts is the one in the index (what a checkout gets).
mode="$(git -C "$root" ls-files -s -- .githooks/pre-push 2>/dev/null | cut -d' ' -f1)"
[ "$mode" = 100755 ]; check $? 0 ".githooks/pre-push is mode 100755 in the index (got '${mode:-not tracked}')"
# Fail closed: a failed or empty mktemp must stop here, before any git command, so
# nothing below can ever commit into the developer's real checkout (tank-astra-75).
tmp="$(mktemp -d)" || { echo "prepush-hook-check: mktemp -d failed; refusing to run" >&2; exit 1; }
[ -n "$tmp" ] && [ -d "$tmp" ] || { echo "prepush-hook-check: mktemp -d gave no directory ('$tmp'); refusing to run" >&2; exit 1; }
errf="$tmp.err"   # beside the repo, not in it: a file in the work tree would make it dirty
cd "$tmp" || exit 1
# Refuse BEFORE the cleanup trap exists: if the "temp dir" is the checkout, the trap would delete it.
[ "$(pwd -P)" != "$root" ] || { echo "prepush-hook-check: temp dir is the checkout; refusing to run" >&2; exit 1; }
trap 'rm -rf "$tmp" "$errf"' EXIT
git init -q && git config user.email t@t && git config user.name t || exit 1
git commit -q --allow-empty -m one && first=$(git rev-parse HEAD) || exit 1
git commit -q --allow-empty -m two && head=$(git rev-parse HEAD) || exit 1
common="$(git rev-parse --path-format=absolute --git-common-dir)"
mkdir -p "$common/verify-stamps" || exit 1
# A valid stamp for BOTH commits, so a refusal can only come from the HEAD guard, never from a missing stamp (tank-astra-52).
for c in "$first" "$head"; do
    printf 'sha=%s\nclean=1\ntree=%s\n' "$c" "$(git rev-parse "$c^{tree}")" > "$common/verify-stamps/$c"
done
zeros=0000000000000000000000000000000000000000
run() { printf '%s %s %s %s\n' "$1" "$2" "$1" "$zeros" | bash "$hook" origin x >/dev/null 2>"$errf"; }
git tag -a v1 -m v1 "$head"; run refs/tags/v1 "$(git rev-parse v1)"; check $? 0 "annotated tag on verified HEAD passes"
git tag -a v0 -m v0 "$first"; run refs/tags/v0 "$(git rev-parse v0)"; check $? 1 "annotated tag on another (stamped) commit fails"
grep -q "is not the tip being pushed" "$errf"; check $? 0 "annotated tag on another commit: refused by the HEAD guard (not by a missing stamp)"
git commit -q --allow-empty -m three; run refs/heads/main "$(git rev-parse HEAD)"; check $? 1 "unstamped HEAD fails"
grep -q "no verify stamp" "$errf"; check $? 0 "unstamped HEAD: refused for the missing stamp"
exit $fails
