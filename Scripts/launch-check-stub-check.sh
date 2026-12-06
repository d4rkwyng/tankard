#!/bin/bash
# Scripts/launch-check-stub-check.sh: runs the REAL Scripts/launch-check.sh against stub
# Tankard apps and checks it fails closed on the app's exit status after the Quit:
#   - a stub that stays up, then exits 3 when told to quit -> launch-check exits non-zero
#     and never prints "run 1/1 OK"
#   - a stub that exits 0 on quit (control) -> launch-check exits 0 and prints "run 1/1 OK"
#
# Nothing real is involved: the stub is a shell script in a throwaway .app with the test
# bundle id net.mindtricks.tankard.stubtest (never the real app, never its preferences), HOME and
# TMPDIR point into a temp folder, the VM check and the process list come from launch-check's
# --test-hooks (a stub sysctl and ps), and `osascript` is a stand-in on PATH that only
# touches a flag file the stub waits for in place of a Quit Apple event. No kill, no
# osascript, no build.
#
# LAUNCH_CHECK_UNDER_CHECK=<path to launch-check.sh> runs the check against another copy
# (it needs Scripts/launch-check-helper.pl next to it), to show it going RED on a gutted gate.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
LC="${LAUNCH_CHECK_UNDER_CHECK:-$here/launch-check.sh}"
tmp="$(mktemp -d)" || { echo "mktemp failed" >&2; exit 1; }
[ -n "$tmp" ] && [ -d "$tmp" ] || { echo "mktemp gave no directory" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
want() { if [ "$3" = "$2" ]; then echo "ok   $1 (got $3)"; else echo "FAIL $1 (got $3, want $2)"; fails=$((fails+1)); fi; }

mkdir -p "$tmp/bin" "$tmp/home" "$tmp/tmp"
printf '#!/bin/sh\necho 1\n' > "$tmp/sysctl"                      # kern.hv_vmm_present = 1
printf '#!/bin/sh\nexit 0\n' > "$tmp/ps"                          # no Tankard running
printf '#!/bin/sh\n: > "$STUB_QUIT_FLAG"\nexit 0\n' > "$tmp/bin/osascript"   # the "Quit"
chmod +x "$tmp/sysctl" "$tmp/ps" "$tmp/bin/osascript"

app="$tmp/Tankard.app"; mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>net.mindtricks.tankard.stubtest</string></dict></plist>
PLIST
cat > "$app/Contents/MacOS/Tankard" <<'STUB'
#!/bin/bash
# Stub Tankard: stays up until the stand-in osascript makes $STUB_QUIT_FLAG, then exits $STUB_EXIT.
for _ in $(seq 1 150); do
    [ -e "$STUB_QUIT_FLAG" ] && exit "${STUB_EXIT:-0}"
    sleep 0.2
done
exit 99
STUB
chmod +x "$app/Contents/MacOS/Tankard"

run() { # $1 = stub exit status on quit; sets rc, out
    rm -f "$tmp/quit-flag"
    out=$(cd "$tmp" && HOME="$tmp/home" TMPDIR="$tmp/tmp" PATH="$tmp/bin:$PATH" STUB_QUIT_FLAG="$tmp/quit-flag" STUB_EXIT=$1 \
          LAUNCH_CHECK_TEST_SYSCTL="$tmp/sysctl" LAUNCH_CHECK_TEST_PS="$tmp/ps" \
          bash "$LC" --test-hooks --no-build --runs 1 --seconds 1 "$app" 2>&1); rc=$?
}
okline() { case "$out" in *"run 1/1 OK"*) echo printed ;; *) echo absent ;; esac; }

run 3
[ "$rc" != 0 ] && r=nonzero || r=zero
want "app exiting 3 after the Quit -> launch-check exits non-zero" nonzero "$r"
want "app exiting 3 after the Quit -> no 'run 1/1 OK'" absent "$(okline)"
case "$out" in *"exited 3 when told to quit"*) r=reported ;; *) r=missing ;; esac
want "app exiting 3 after the Quit -> failure names the exit status" reported "$r"

run 0
want "app exiting 0 after the Quit -> launch-check exits 0" 0 "$rc"
want "app exiting 0 after the Quit -> 'run 1/1 OK' printed" printed "$(okline)"

[ "$fails" = 0 ] && echo "=== launch-check-stub-check: PASS" || { echo "=== launch-check-stub-check: $fails FAILED"; echo "$out" | tail -15; }
exit "$fails"
