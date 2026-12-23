#!/bin/bash
# Scripts/snapshot-gates-check.sh: checks that layout-check.sh, panel-check.sh
# and settings-check.sh fail closed on the app's exit status: an app that
# exits non-zero (here 3) after it has printed all its check lines must FAIL,
# and a clean run must pass. Uses a stub executable as Tankard and a `kill`
# shell function (liveness through ps), so the real app and real signals are
# never involved. GATE_CHECKS_SLOW=1 adds a hung-app case per script (each
# waits out its own 36-40 s limit).
#
# TANKARD_SCRIPTS_ROOT=<dir> points the check at another checkout, to show it
# failing against the unfixed scripts.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${TANKARD_SCRIPTS_ROOT:-$(cd "$here/.." && pwd)}"
tmp="$(mktemp -d)" || { echo "FAIL snapshot-gates-check: mktemp -d failed" >&2; exit 1; }
[ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL snapshot-gates-check: mktemp -d gave no directory" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
want() { # name want-rc got-rc
    if [ "$3" = "$2" ]; then echo "ok   $1 (exit $3)"; else echo "FAIL $1 (exit $3, want $2)"; fails=$((fails+1)); fi
}
app="$tmp/Tankard.app"; mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/MacOS/Tankard" <<'STUB'
#!/bin/bash
# A stub Tankard: prints the check lines the three scripts look for, then exits $STUB_EXIT
# (or, for STUB_EXIT=hang, waits for the stand-in `kill` to raise $STUB_KILLED).
if [ -n "${TANKARD_DEMO_PANEL:-}" ]; then
    case "$TANKARD_DEMO_PANEL" in
        plan) t="Upgrade Plan" ;; running) t="Upgrading 2 packages" ;; finished) t="Upgrade finished" ;;
        failed) t="Upgrade finished with problems" ;; notes) t="Post-install notes" ;;
    esac
    { echo "panel-check: OK"; echo "panel-check: title \"$t\""
      for r in plan.buttons session.title session.buttons notes.buttons; do echo "panel-check: row $r inside"; done; } >&2
elif [ -n "${TANKARD_SETTINGS_CHECK:-}" ]; then
    { echo "settings-check: OK"; echo "settings-check: tab $TANKARD_SETTINGS_TAB width 500"; } >&2
else
    { echo "layout: window 10,10 800x600"; echo "layout: table 5,6 700x500"; echo "layout:  row 1 0,0 700x20"; echo "table: 0x1234"; } >&2
fi
if [ "${STUB_EXIT:-0}" = hang ]; then while [ ! -e "$STUB_KILLED" ]; do sleep 0.2; done; exit 143; fi
exit "${STUB_EXIT:-0}"
STUB
chmod +x "$app/Contents/MacOS/Tankard"
kill() { if [ "${1:-}" = -0 ]; then ps -p "$2" > /dev/null 2>&1; else touch "$STUB_KILLED"; fi; }
export -f kill
export STUB_KILLED="$tmp/killed"

run() { # name want-rc stub-exit script args...
    local name=$1 wantrc=$2 ex=$3 out rc; shift 3
    rm -f "$STUB_KILLED"
    out="$(cd "$ROOT" && STUB_EXIT="$ex" "$@" 2>&1)"; rc=$?
    echo "$out" | awk '/FAIL|MISMATCH|exited|still running|: OK|settings-check:|panel-check:|ok:/ { n++; if (n <= 3) print "       | " $0 }'
    [ "$rc" != 0 ] && rc=1
    want "$name" "$wantrc" "$rc"
}
mkdir -p "$tmp/o1" "$tmp/o2"
run "happy: layout-check, app exits 0" 0 0 Scripts/layout-check.sh "$app"
run "happy: panel-check, app exits 0" 0 0 Scripts/panel-check.sh "$app/Contents/MacOS/Tankard" "$tmp/o1"
run "happy: settings-check, app exits 0" 0 0 Scripts/settings-check.sh "$app" "$tmp/o2"
run "layout-check, app exits 3 after printing its lines -> FAIL" 1 3 Scripts/layout-check.sh "$app"
run "panel-check, app exits 3 after printing its lines -> FAIL" 1 3 Scripts/panel-check.sh "$app/Contents/MacOS/Tankard" "$tmp/o1"
run "settings-check, app exits 3 after printing its lines -> FAIL" 1 3 Scripts/settings-check.sh "$app" "$tmp/o2"
if [ "${GATE_CHECKS_SLOW:-0}" = 1 ]; then
    run "layout-check, app hangs (killed at the limit) -> FAIL" 1 hang Scripts/layout-check.sh "$app"
    run "panel-check, app hangs (killed at the limit) -> FAIL" 1 hang Scripts/panel-check.sh "$app/Contents/MacOS/Tankard" "$tmp/o1"
    run "settings-check, app hangs (killed at the limit) -> FAIL" 1 hang Scripts/settings-check.sh "$app" "$tmp/o2"
fi
exit $fails
