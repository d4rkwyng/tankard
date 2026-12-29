#!/bin/bash
# Scripts/gates-fail-closed-check.sh: the gate scripts must FAIL CLOSED. Each case breaks one
# input of a gate script (a failing or empty mktemp, a failing git status, a hook with its
# guard removed, a hook that lost its executable bit) and requires the gate to refuse, with
# a control run beside it that shows the same setup passes when nothing is broken.
# Every case is labelled after the gate it pins.
#
# The scripts under test run from throwaway DECOY checkouts (copies in a temp git repo), so
# even a gate that fails open here can only touch the decoy, never the developer's checkout.
#
# TANKARD_SCRIPTS_ROOT=<dir> points the check at another tree (e.g. a `git archive` of the
# base commit) to show the cases failing against the unfixed scripts.
set -u
# A GIT_* variable exported by the caller would aim every git below at the caller's real repo
# (git init/config/add/commit would rewrite it). Clear them all before any git runs.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_CEILING_DIRECTORIES
here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${TANKARD_SCRIPTS_ROOT:-$(cd "$here/.." && pwd)}"
tmp="$(mktemp -d)" || { echo "FAIL gates-fail-closed-check: mktemp -d failed" >&2; exit 1; }
[ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL gates-fail-closed-check: mktemp -d gave no directory" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
REALGIT="$(command -v git)" || { echo "FAIL no git" >&2; exit 1; }
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails+1)); }
# check_eq GOT WANT LABEL
check_eq() { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 (got $1, want $2)"; fi; }
# check_nz GOT LABEL: a non-zero exit is wanted
check_nz() { if [ "$1" != 0 ]; then ok "$2 (exit $1)"; else bad "$2 (exit 0, wanted a refusal)"; fi; }

# Stubs, put first on PATH for the script under test only.
mkdir -p "$tmp/stub-mktemp-fail" "$tmp/stub-mktemp-empty"
printf '#!/bin/sh\necho "stub mktemp: failing" >&2\nexit 1\n' > "$tmp/stub-mktemp-fail/mktemp"
printf '#!/bin/sh\nexit 0\n' > "$tmp/stub-mktemp-empty/mktemp"
# A mktemp that works but logs what it returned ($MKTEMP_LOG), to prove WHICH dir a script used.
mkdir -p "$tmp/stub-mktemp-log"
printf '#!/bin/sh\nd=$(/usr/bin/mktemp "$@") || exit 1\necho "$d" >> "$MKTEMP_LOG"\necho "$d"\n' > "$tmp/stub-mktemp-log/mktemp"
chmod +x "$tmp"/stub-mktemp-*/mktemp

n=0
# mkdecoy [hookmode]: a throwaway git repo that holds copies of the scripts under test (and the
# hook), committed with a clean tree. Sets DECOY to its path (no subshell: n must count up).
mkdecoy() {
    n=$((n+1)); local d="$tmp/decoy$n" f
    mkdir -p "$d/Scripts" "$d/.githooks" || return 1
    for f in verify.sh verify-stamp.sh verify-stamp-check.sh prepush-hook-check.sh gate-tests.sh gate-tests-check.sh; do
        [ -f "$ROOT/Scripts/$f" ] && cp "$ROOT/Scripts/$f" "$d/Scripts/$f"
    done
    cp "$ROOT/.githooks/pre-push" "$d/.githooks/pre-push"
    printf '#!/bin/bash\nexit 0\n' > "$d/Scripts/test.sh"
    chmod +x "$d/Scripts/"*.sh "$d/.githooks/pre-push"
    ( cd "$d" && "$REALGIT" init -q && "$REALGIT" config user.email t@t && "$REALGIT" config user.name t \
        && "$REALGIT" add -A && "$REALGIT" commit -q -m base ) >/dev/null 2>&1 || return 1
    DECOY=$d
}
# decoy_untouched DIR LABEL: still one commit, clean tree, no stamps written
decoy_untouched() {
    local d=$1 label=$2 commits dirty stamps=none
    commits=$(cd "$d" && "$REALGIT" rev-list --count HEAD 2>/dev/null)
    dirty=$(cd "$d" && "$REALGIT" --no-optional-locks status --porcelain 2>&1) || dirty="git status failed (rc $?): $dirty"
    [ -e "$d/.git/verify-stamps" ] && stamps=present
    if [ "$commits" = 1 ] && [ -z "$dirty" ] && [ "$stamps" = none ]; then ok "$label: the checkout was left untouched"
    else bad "$label: the checkout was touched (commits=$commits dirty='$dirty' stamps=$stamps)"; fi
}

# ---- Review of #86 (Low): decoy_untouched must not read a failing git status as clean ----------------
mkdecoy && d=$DECOY && { printf 'garbage' > "$d/.git/index"
    out=$(decoy_untouched "$d" "corrupt-index probe"); case $out in FAIL*) r=0 ;; *) r=1 ;; esac
    check_eq "$r" 0 "[corrupt-index] decoy_untouched reports a decoy whose git status fails (corrupt index) as touched"; }

# ---- A failed or empty mktemp must abort before any git command ----------
for script in verify-stamp-check prepush-hook-check; do
    for stub in mktemp-fail mktemp-empty; do
        mkdecoy && d=$DECOY || { bad "[mktemp-fail-closed] decoy setup"; continue; }
        ( cd "$d" && PATH="$tmp/stub-$stub:$PATH" bash "Scripts/$script.sh" ) >/dev/null 2>&1; rc=$?
        check_nz "$rc" "[mktemp-fail-closed] $script with $stub: refuses"
        decoy_untouched "$d" "[mktemp-fail-closed] $script with $stub"
    done
done

# ---- Review of #86 (Medium): the "temp dir is the checkout" guard must compare physical paths --------
# The checkout is reached through a symlink (so the script's logical root differs from its physical path)
# and mktemp "returns" the checkout's physical path: the guard has to see they are the same directory.
for script in verify-stamp-check prepush-hook-check; do
    mkdecoy && d=$DECOY || { bad "[physical-path] decoy setup"; continue; }
    phys=$(cd "$d" && pwd -P); ln -s "$d" "$d.link"
    mkdir -p "$d.stub"; printf '#!/bin/sh\necho "%s"\n' "$phys" > "$d.stub/mktemp"; chmod +x "$d.stub/mktemp"
    ( cd "$d.link" && PATH="$d.stub:$PATH" bash "Scripts/$script.sh" ) >/dev/null 2>&1; rc=$?
    check_nz "$rc" "[physical-path] $script, checkout reached through a symlink and returned by mktemp: refuses"
    [ -d "$phys/.git" ] && decoy_untouched "$phys" "[physical-path] $script" || bad "[physical-path] $script: the decoy checkout is gone"
done

# ---- Gate-tests-check and gate-tests must not fall back to the real dir --
# A decoy scripts dir whose gate-tests.sh only records that it ran (and with what dir).
mk_gtc_decoy() {
    n=$((n+1)); local d="$tmp/gtc$n"
    mkdir -p "$d" && cp "$ROOT/Scripts/gate-tests-check.sh" "$d/" \
        && printf '#!/bin/bash\n[ "${1:-}" = --list-required ] && { echo x-check; exit 0; }\necho "ran dir=${GATE_TESTS_DIR-<unset>}" >> "$MARK"\nexit 0\n' > "$d/gate-tests.sh" || return 1
    DECOY=$d
}
for stub in mktemp-fail mktemp-empty; do
    mk_gtc_decoy && d=$DECOY || { bad "[gate-tests-dir] decoy setup"; continue; }
    mark="$d/mark"
    ( cd "$d" && MARK="$mark" PATH="$tmp/stub-$stub:$PATH" bash gate-tests-check.sh ) >/dev/null 2>&1; rc=$?
    check_nz "$rc" "[gate-tests-dir] gate-tests-check with $stub: refuses"
    [ ! -e "$mark" ]; check_eq $? 0 "[gate-tests-dir] gate-tests-check with $stub: gate-tests.sh never ran"
done
mk_gtc_decoy && d=$DECOY && {
    ( cd "$d" && MARK="$d/mark" MKTEMP_LOG="$d/mktemp.log" PATH="$tmp/stub-mktemp-log:$PATH" bash gate-tests-check.sh ) >/dev/null 2>&1
    # every dir gate-tests.sh ran against must be one mktemp handed out (not the real scripts dir), and there must be some
    ran=$(sed -n 's/^ran dir=//p' "$d/mark" 2>/dev/null | sort -u); given=$(sort -u "$d/mktemp.log" 2>/dev/null)
    [ -n "$ran" ] && [ -z "$(comm -23 <(echo "$ran") <(echo "$given"))" ]
    check_eq $? 0 "[gate-tests-dir] control: with a working mktemp, gate-tests.sh runs only against dirs mktemp returned"; }

# gate-tests.sh itself: an empty GATE_TESTS_DIR must be refused, not read as "unset".
req=$(bash "$ROOT/Scripts/gate-tests.sh" --list-required)
n=$((n+1)); d="$tmp/gt$n"; mkdir -p "$d"; cp "$ROOT/Scripts/gate-tests.sh" "$d/"
for t in $req; do printf '#!/bin/bash\necho ran >> "$MARK"\nexit 0\n' > "$d/$t.sh"; done
( cd "$d" && MARK="$d/mark-unset" bash gate-tests.sh ) >/dev/null 2>&1; rc=$?
check_eq "$rc" 0 "[gate-tests-dir] control: gate-tests.sh with GATE_TESTS_DIR unset passes"
[ -s "$d/mark-unset" ] && [ "$(wc -l < "$d/mark-unset" | tr -d ' ')" = "$(echo $req | wc -w | tr -d ' ')" ]
check_eq $? 0 "[gate-tests-dir] control: gate-tests.sh with GATE_TESTS_DIR unset really ran every stub test in its own dir"
( cd "$d" && MARK="$d/mark-empty" GATE_TESTS_DIR= bash gate-tests.sh ) >/dev/null 2>&1; rc=$?
check_nz "$rc" "[gate-tests-dir] gate-tests.sh with an empty GATE_TESTS_DIR: refuses"
[ ! -e "$d/mark-empty" ]; check_eq $? 0 "[gate-tests-dir] gate-tests.sh with an empty GATE_TESTS_DIR: no test ran against the fallback dir"

# ---- A failed `git status` (rc 128, no output) must not read as a clean tree --
# A fake git that fails `status` the way a corrupt index does, and passes everything else through.
mkdir -p "$tmp/stub-git-status-fails"
printf '#!/bin/sh\n[ "${1:-}" = status ] && { echo "fatal: index file smaller than expected" >&2; exit 128; }\nexec %s "$@"\n' "$REALGIT" > "$tmp/stub-git-status-fails/git"
chmod +x "$tmp/stub-git-status-fails/git"
zeros=0000000000000000000000000000000000000000
mkdecoy && d=$DECOY || bad "[git-status-fail-closed] decoy setup"
sha=$(cd "$d" && "$REALGIT" rev-parse HEAD); tree=$(cd "$d" && "$REALGIT" rev-parse "$sha^{tree}")
# verify-stamp.sh
( cd "$d" && PATH="$tmp/stub-git-status-fails:$PATH" bash Scripts/verify-stamp.sh "$sha" "$tree" ) >/dev/null 2>&1; rc=$?
check_nz "$rc" "[git-status-fail-closed] verify-stamp.sh with a failing git status: refuses"
[ ! -e "$d/.git/verify-stamps/$sha" ]; check_eq $? 0 "[git-status-fail-closed] verify-stamp.sh with a failing git status: no stamp written"
( cd "$d" && bash Scripts/verify-stamp.sh "$sha" "$tree" ) >/dev/null 2>&1; rc=$?
check_eq "$rc" 0 "[git-status-fail-closed] control: verify-stamp.sh with a working git status stamps"
# pre-push (the stamp from the control run is valid, so only git status can make it refuse)
push() { printf 'refs/heads/main %s refs/heads/main %s\n' "$sha" "$zeros" | ( cd "$d" && "$@" bash .githooks/pre-push origin x ) >/dev/null 2>&1; }
push env PATH="$tmp/stub-git-status-fails:$PATH"; rc=$?
check_nz "$rc" "[git-status-fail-closed] pre-push with a failing git status: refuses"
push env; rc=$?
check_eq "$rc" 0 "[git-status-fail-closed] control: pre-push with a working git status accepts a stamped HEAD"
# verify.sh: must stop before it builds (the decoy's Scripts/test.sh records that it ran)
printf '#!/bin/bash\ntouch "$MARK"\nexit 0\n' > "$d/Scripts/test.sh"
( cd "$d" && "$REALGIT" add -A && "$REALGIT" commit -q -m stub-test ) >/dev/null 2>&1
( cd "$d" && MARK="$tmp/mark-91-stub" PATH="$tmp/stub-git-status-fails:$PATH" bash Scripts/verify.sh ) >/dev/null 2>&1; rc=$?
check_nz "$rc" "[git-status-fail-closed] verify.sh with a failing git status: refuses"
[ ! -e "$tmp/mark-91-stub" ]; check_eq $? 0 "[git-status-fail-closed] verify.sh with a failing git status: never reached the build"
( cd "$d" && MARK="$tmp/mark-91-ok" bash Scripts/verify.sh ) >/dev/null 2>&1
[ -e "$tmp/mark-91-ok" ]; check_eq $? 0 "[git-status-fail-closed] control: verify.sh with a working git status reaches the build"

# ---- The other-commit tag case must be refused by the HEAD guard itself --------
# Remove the HEAD-versus-pushed-commit guard from a copy of the hook: prepush-hook-check.sh must
# then FAIL (the case that used to pass for the wrong reason, a missing stamp).
mkdecoy && d=$DECOY || bad "[head-guard] decoy setup"
( cd "$d" && bash Scripts/prepush-hook-check.sh ) >/dev/null 2>&1; rc=$?
check_eq "$rc" 0 "[head-guard] control: prepush-hook-check.sh passes with the real hook"
awk '/^    if \[ "\$head" != "\$local_sha" \]; then/ { skip = 1 } !skip { print } skip && /^    fi$/ { skip = 0 }' "$d/.githooks/pre-push" > "$d/.githooks/pre-push.noguard"
if grep -q 'is not the tip being pushed' "$d/.githooks/pre-push.noguard" || ! [ -s "$d/.githooks/pre-push.noguard" ]; then bad "[head-guard] could not cut the HEAD guard out of the hook copy"
else
    mv "$d/.githooks/pre-push.noguard" "$d/.githooks/pre-push"; chmod +x "$d/.githooks/pre-push"
    ( cd "$d" && "$REALGIT" add -A && "$REALGIT" commit -q -m noguard ) >/dev/null 2>&1
    ( cd "$d" && bash Scripts/prepush-hook-check.sh ) >/dev/null 2>&1; rc=$?
    check_nz "$rc" "[head-guard] prepush-hook-check.sh with the HEAD guard removed: fails"
fi

# ---- CI must notice a pre-push hook that lost its executable bit ---------------
mkdecoy && d=$DECOY || bad "[hook-executable] decoy setup"
( cd "$d" && bash Scripts/prepush-hook-check.sh ) >/dev/null 2>&1; rc=$?
check_eq "$rc" 0 "[hook-executable] control: mode 100755 in the index passes"
( cd "$d" && "$REALGIT" update-index --chmod=-x .githooks/pre-push && "$REALGIT" commit -q -m nox ) >/dev/null 2>&1
mode=$(cd "$d" && "$REALGIT" ls-files -s .githooks/pre-push | cut -d' ' -f1)
check_eq "$mode" 100644 "[hook-executable] decoy hook is now mode 100644 in the index"
( cd "$d" && bash Scripts/prepush-hook-check.sh ) >/dev/null 2>&1; rc=$?
check_nz "$rc" "[hook-executable] prepush-hook-check.sh with a non-executable hook in the index: fails"

# ---- Review of #86 (High): an exported GIT_* variable must not aim the temp-dir git at a real repo --
# Each variable is exported in turn, pointed at a VICTIM repo standing in for the developer's real one; the
# self-tests must pass and leave the victim byte-unchanged (HEAD, index mtime and hash, config, status + rc).
if [ -z "${GFC_NESTED:-}" ]; then
mkvictim() {
    n=$((n+1)); VICTIM="$tmp/victim$n"; mkdir -p "$VICTIM" \
        && ( cd "$VICTIM" && "$REALGIT" init -q && echo v > v && "$REALGIT" add v && "$REALGIT" -c user.email=v@v -c user.name=v commit -q -m victim ) >/dev/null 2>&1
}
victim_state() {
    ( cd "$1" || exit 1
      printf 'head=%s count=%s idx-mtime=%s idx-sha=%s email=%s\n' "$("$REALGIT" rev-parse HEAD 2>&1)" "$("$REALGIT" rev-list --count HEAD 2>&1)" \
          "$(stat -f %Fm .git/index 2>&1)" "$(shasum .git/index 2>&1 | cut -d' ' -f1)" "$("$REALGIT" config --local --get user.email 2>&1)"
      st=$("$REALGIT" --no-optional-locks status --porcelain 2>&1); echo "status-rc=$? [$st]"
      ls .git/verify-stamps 2>&1 )
}
for var in GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_CEILING_DIRECTORIES; do
    for script in verify-stamp-check prepush-hook-check; do
        mkvictim || { bad "[git-env] victim setup"; continue; }
        v=$VICTIM
        case $var in
            GIT_DIR|GIT_COMMON_DIR) val="$v/.git" ;;
            GIT_WORK_TREE|GIT_CEILING_DIRECTORIES) val="$v" ;;
            GIT_INDEX_FILE) val="$v/.git/index" ;;
            GIT_OBJECT_DIRECTORY) val="$v/.git/objects" ;;
        esac
        mkdecoy && d=$DECOY || { bad "[git-env] decoy setup"; continue; }
                before=$(victim_state "$v")
        ( cd "$d" && env "$var=$val" bash "Scripts/$script.sh" ) >/dev/null 2>&1; rc=$?
        after=$(victim_state "$v")
        [ "$before" = "$after" ]; check_eq $? 0 "[git-env] $script with $var exported at a real repo: that repo is byte-unchanged"
        check_eq "$rc" 0 "[git-env] $script with $var exported: still passes"
    done
done
# The meta-test's own decoy setup must not be steerable either (nested run; GFC_NESTED skips this block).
for var in GIT_DIR GIT_INDEX_FILE; do
    mkvictim; v=$VICTIM; case $var in GIT_DIR) val="$v/.git" ;; *) val="$v/.git/index" ;; esac
    before=$(victim_state "$v")
    env GFC_NESTED=1 "$var=$val" bash "$0" >/dev/null 2>&1
    after=$(victim_state "$v")
    [ "$before" = "$after" ]; check_eq $? 0 "[git-env] gates-fail-closed-check itself with $var exported: that repo is byte-unchanged"
done
fi

# ---- e2e.sh autoreview: brew.env and brew are put back, and nothing of the user's is lost --
# The functions are taken out of the script as they stand.
awk '/^AR_FILE=/ { print } /^autoreview_[a-z_]+\(\) *\{/ { f = 1 } f { print } f && /^}/ { f = 0 }' "$ROOT/Scripts/e2e.sh" > "$tmp/ar-fns.sh"
arfn() { ( set -u; source "$tmp/ar-fns.sh"; eval "$1" ) >/dev/null 2>&1; }
ar="$tmp/ar"; mkdir -p "$ar"; export ar
arreset() { rm -rf "$ar"; mkdir -p "$ar"; printf 'MINE=1\n' > "$ar/brew.env"; printf 'real brew\n' > "$ar/brew"; }
arreset; arfn 'autoreview_set_env "$ar/brew.env" "A=1\nB=2" && [ "$(cat "$ar/brew.env")" = "$(printf "A=1\nB=2")" ] && autoreview_restore'
check_eq "$?:$(cat "$ar/brew.env"):$(ls "$ar" | tr '\n' ' ')" "0:MINE=1:brew brew.env " "[astra-134] control: brew.env is replaced, then put back"
arreset; rm "$ar/brew.env"; arfn 'autoreview_set_env "$ar/brew.env" A=1 && autoreview_restore'
check_eq "$?:$(ls "$ar" | tr '\n' ' ')" "0:brew " "[astra-134] no brew.env before: none after"
arreset; mv "$ar/brew.env" "$ar/real.env"; ln -s real.env "$ar/brew.env"; arfn 'autoreview_set_env "$ar/brew.env" A=1; r=$?; autoreview_restore; exit $r'
check_nz $? "[astra-134] a brew.env that is a link: refused"
check_eq "$(readlink "$ar/brew.env"):$(cat "$ar/real.env")" "real.env:MINE=1" "[astra-134] and left as it was"
arreset; echo OLDER=1 > "$ar/brew.env.e2e-backup"; arfn 'autoreview_set_env "$ar/brew.env" A=1; r=$?; autoreview_restore; exit $r'
check_nz $? "[astra-134] a backup from an earlier run: refused"
check_eq "$(cat "$ar/brew.env"):$(cat "$ar/brew.env.e2e-backup")" "MINE=1:OLDER=1" "[astra-134] and both files are left"
mkdir -p "$tmp/stub-cp-fail"; printf '#!/bin/sh\nexit 1\n' > "$tmp/stub-cp-fail/cp"; chmod +x "$tmp/stub-cp-fail/cp"
arreset; ( PATH="$tmp/stub-cp-fail:$PATH"; arfn 'autoreview_set_env "$ar/brew.env" A=1; r=$?; autoreview_restore; exit $r' )
check_nz $? "[astra-134] the backup can't be written: refused"
check_eq "$(cat "$ar/brew.env")" "MINE=1" "[astra-134] and brew.env is untouched"
arreset; arfn 'autoreview_shim_brew "$ar/brew" <<<wrapper && [ "$(cat "$ar/brew")" = wrapper ] && [ -x "$ar/brew" ] && autoreview_restore'
check_eq "$?:$(cat "$ar/brew"):$(ls "$ar" | tr '\n' ' ')" "0:real brew:brew brew.env " "[astra-134] control: brew is wrapped, then put back"
arreset; echo other > "$ar/brew.real"; arfn 'autoreview_shim_brew "$ar/brew" <<<wrapper; r=$?; autoreview_restore; exit $r'
check_nz $? "[astra-134] a brew.real that is already there: refused"
check_eq "$(cat "$ar/brew"):$(cat "$ar/brew.real")" "real brew:other" "[astra-134] and both are left"
arreset; ( bash -c 'source "$1"; trap autoreview_restore EXIT; trap "autoreview_restore; exit 130" INT TERM
    autoreview_set_env "$ar/brew.env" A=1; autoreview_shim_brew "$ar/brew" <<<wrapper; kill -TERM $$; sleep 5' _ "$tmp/ar-fns.sh" ) >/dev/null 2>&1
check_eq "$(cat "$ar/brew.env"):$(cat "$ar/brew")" "MINE=1:real brew" "[astra-134] stopped in the middle: both are put back"
check_eq "$(grep -c "^trap 'autoreview_restore; " "$ROOT/Scripts/e2e.sh")" 2 "[astra-134] e2e.sh's EXIT and INT/TERM traps put them back"

# ---- tank-79: l10n.py check refuses a source key that compile would drop --------------
/usr/bin/python3 - "$ROOT/Scripts/l10n.py" <<'PY' >/dev/null 2>&1
import importlib.util, inspect, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("l10n", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
strings = {"used": {}, "used stale": {"extractionState": "stale"}, "gone": {"extractionState": "stale"}}
assert m.dropped_keys({"used": "", "used stale": ""}, strings) == ["used stale"]
assert "dropped_keys(keys, strings)" in inspect.getsource(m.extract)
PY
check_eq $? 0 "[tank-79] l10n.py check: a source key marked stale is refused"

# ---- l10n.py compile refuses to drop a key the app ships; check reads a build's strings --
mkdir -p "$tmp/l10n/Scripts" "$tmp/l10n/Resources" "$tmp/l10n/strings"
cp "$ROOT/Scripts/l10n.py" "$tmp/l10n/Scripts/"
l10n() { ( cd "$tmp/l10n" && PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 Scripts/l10n.py "$@" ) >/dev/null 2>&1; }
catalog() { printf '{"sourceLanguage": "en", "version": "1.0", "strings": {"Used": {}, "Say \\"hi\\"\\n%%@": {%s}}}\n' "$1" > "$tmp/l10n/Resources/Localizable.xcstrings"; }
en="$tmp/l10n/Sources/TankardApp/Resources/Localizations/en.lproj/Localizable.strings"
catalog ''; l10n compile; check_eq $? 0 "[l10n-drop] control: nothing stale compiles"
cp "$en" "$tmp/l10n/before" 2>/dev/null
catalog '"extractionState": "stale"'; l10n compile; check_nz $? "[l10n-drop] a shipped key marked stale: refused"
cmp -s "$en" "$tmp/l10n/before"; check_eq $? 0 "[l10n-drop] a refused compile writes nothing"
catalog '"extractionState": "manual"'; l10n compile; check_eq $? 0 "[l10n-drop] control: a manual key compiles"
catalog '"extractionState": "stale"'; l10n compile --drop-stale; check_eq $? 0 "[l10n-drop] control: --drop-stale drops it"
l10n compile; check_eq $? 0 "[l10n-drop] control: a key already dropped is no reason to refuse"
strings() { printf '{"source": "%s", "tables": {"Localizable": [{"key": "%s"}]}}\n' "$2" "$3" > "$tmp/l10n/strings/$1.stringsdata"; }
l10n check --strings-dir "$tmp/l10n/strings"; check_nz $? "[l10n-ci] a build that wrote no strings: refused"
strings a /x/Sources/A.swift Used; strings b /x/Tests/B.swift "Only in a test"
l10n check --strings-dir "$tmp/l10n/strings"; check_eq $? 0 "[l10n-ci] control: every source key is in the catalog"
strings c /x/Sources/C.swift Missing
l10n check --strings-dir "$tmp/l10n/strings"; check_nz $? "[l10n-ci] a source key the catalog lacks: refused"
/usr/bin/python3 - "$ROOT/Scripts/l10n.py" <<'PY' >/dev/null 2>&1
import importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("l10n", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
s = {"used": {}, "gone": {}, "built": {"extractionState": "manual"}}
assert m.mark_stale(s, {"used": ""}) == ["gone"] and s["built"] == {"extractionState": "manual"}
PY
check_eq $? 0 "[l10n-drop] extract leaves a manual key alone"

# ---- tank-110: every mktemp -d in the e2e scripts is guarded --------------------------
unguarded=$(grep -nE '=\$\(mktemp -d[^)]*\)[[:space:]]*$' "$ROOT/Scripts/e2e.sh" "$ROOT/Scripts/e2e-intel-intelbrew.sh")
[ -z "$unguarded" ]; check_eq $? 0 "[tank-110] no unguarded mktemp -d in the e2e scripts${unguarded:+: $unguarded}"

# ---- trap-guard: no script sets an `rm -rf` trap on an unchecked mktemp path ----------
unguarded=""
for f in "$ROOT"/Scripts/*.sh; do
    awk '/=("?)\$\(mktemp -d/ && !/\|\|/ { bare = 1 } /trap .rm -rf/ && bare { exit 1 }' "$f" || unguarded="$unguarded ${f##*/}"
done
[ -z "$unguarded" ]; check_eq $? 0 "[trap-guard] every rm -rf trap follows a checked mktemp -d${unguarded:+:$unguarded}"

# ---- fenced headings in the changelog ------------------------------------------------
printf '# C\n\n```\n## [9.9.9] - 2026-01-02\n```\n' > "$tmp/fence.md"
( . "$ROOT/Scripts/changelog-date-lib.sh"; changelog_date_gate "$tmp/fence.md" 9.9.9 2026-01-02 ) >/dev/null 2>&1; check_nz $? "[gate-fence-1] a heading in a code block doesn't satisfy the date gate"

# ---- tank-astra-89: a scenario's earlier folder is moved aside, never deleted ----------
awk '/^fresh_state\(\) *\{/ { f = 1 } f { print } f && /^}/ { f = 0 }' "$ROOT/Scripts/e2e.sh" > "$tmp/fresh.sh"
[ -s "$tmp/fresh.sh" ]; check_eq $? 0 "[tank-astra-89] fresh_state was found"
mkdir -p "$tmp/fresh-out/formula" && echo mine > "$tmp/fresh-out/formula/notes.txt"
( OUT=$tmp/fresh-out; delete_suite() { :; }; record() { :; }; source "$tmp/fresh.sh"; fresh_state formula ); check_eq $? 0 "[tank-astra-89] fresh_state runs over an earlier folder"
[ -d "$tmp/fresh-out/formula/state" ] && [ ! -e "$tmp/fresh-out/formula/notes.txt" ]; check_eq $? 0 "[tank-astra-89] the scenario starts empty"
[ "$(cat "$tmp"/fresh-out/formula.earlier-*/notes.txt 2>/dev/null)" = mine ]; check_eq $? 0 "[tank-astra-89] the earlier folder's files are kept"

# ---- tank-103: e2e-selfupdate.sh restores the real settings, so no other Tankard may run
awk '/^refuse_other_tankard\(\) *\{/ { f = 1 } f { print } f && /^}/ { f = 0 }' "$ROOT/Scripts/e2e-selfupdate.sh" > "$tmp/other.sh"
( others() { echo 4242; }; source "$tmp/other.sh"; refuse_other_tankard ) >/dev/null 2>&1; check_eq $? 3 "[tank-103] another Tankard is running: the run doesn't start"
( others() { :; }; source "$tmp/other.sh"; refuse_other_tankard ) >/dev/null 2>&1; check_eq $? 0 "[tank-103] control: none running"
awk '/^refuse_other_tankard$/ { r = NR } /^REAL_MD5=/ { m = NR } END { exit !(r && m && r < m) }' "$ROOT/Scripts/e2e-selfupdate.sh"; check_eq $? 0 "[tank-103] it is called before the settings are read"

[ "$fails" = 0 ] && echo "=== gates-fail-closed-check: PASS" || echo "=== gates-fail-closed-check: $fails FAILED"
exit "$fails"
