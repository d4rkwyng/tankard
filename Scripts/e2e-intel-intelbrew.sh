#!/bin/bash
# Scripts/e2e-intel-intelbrew.sh
#
#   *** UNRUN. Written 2026-12-03, never executed anywhere. ***
#   It is meant for a DISPOSABLE Intel macOS Sonoma VM that does not exist
#   yet (the maintainer must approve the Proxmox VM first). Do NOT run it on a Mac you
#   care about: it installs a real Homebrew (Intelbrew) into /usr/local,
#   asks for sudo, and installs a bottle. Do not run it on geonosis.
#
# What it tests: a person on an Intel Mac with no Homebrew installs Tankard,
# sees Welcome with Intelbrew first, runs the installer Tankard writes, clicks
# Check Again, installs one small bottle through Tankard, and that bottle came
# from Intelbrew (intelbrew-core, tag sonoma).
#
#   Scripts/e2e-intel-intelbrew.sh --i-am-in-a-disposable-vm [--app PATH] [--out DIR]
#
#   --app PATH   a release Tankard.app (default dist/Tankard.app; build one with
#                Scripts/bundle-app.sh on a build Mac and copy it into the VM)
#   --out DIR    results (default ./e2e-intel-intelbrew-out)
#
# Env: BOTTLE (default lz4: no dependencies, ~150 KB, and intelbrew-core
#      publishes lz4-1.11.1.sonoma.bottle.tar.gz; `hello` has no release asset
#      there as of 2026-12-03, checked against the first 1000 releases)
#      INSTALL_TIMEOUT (seconds for the Intelbrew installer, default 2400)
#
# Driving approach: the repo's own harness (Scripts/e2e.sh: TANKARD_E2E=1 +
# TANKARD_SCRIPT, steps in Sources/TankardAppModel/ScriptSteps.swift). This
# script adds three steps for it: expect-installers, write-installer,
# wait-for-file. The harness cannot click "Open in Terminal"; the step
# write-installer calls the same HomebrewInstaller.writeScript the button
# does, and this script opens that very file in Terminal. So what runs in
# Terminal is the file Tankard wrote, but the button click itself is not
# exercised (see UNVERIFIED below).
#
# Preconditions (checked, step 0):
#   - Intel Mac (uname -m x86_64, not Rosetta), macOS 14 or newer, a CPU with
#     SSE4.2 POPCNT AES PCLMULQDQ (the installer's own gate)
#   - /usr/local/bin/brew and /opt/homebrew/bin/brew absent
#   - Command Line Tools installed; the user is an admin with passwordless
#     sudo (the VM's setup), so the installer does not stop for a password
#   - a logged-in GUI session (Terminal and Tankard need one)
#   - for screenshots: Screen Recording permission for the shell running this
#   - for the Terminal step: Automation permission to control Terminal
#
# Steps, each with its own exit code in OUT/results.tsv, screenshots in OUT/shots:
#   0 preconditions          1 Welcome shown, Intelbrew first, Homebrew second
#   2 installer script written, executable, runs in Terminal (INTELBREW_YES=1)
#   3 brew appears (timeout, positive check: brew --version works)
#   4 Check Again leaves Welcome            5 install the bottle through Tankard
#   6 verify it came from Intelbrew (core remote, root_url, tag sonoma, receipt)
#   7 teardown notes (nothing is undone; revert the VM snapshot)
#
# UNVERIFIED (nothing here has run):
#   - the steps' syntax against a live app, the osascript Terminal call,
#     INTELBREW_YES=1 reaching the installer through Terminal's shell, the
#     installer finishing in INSTALL_TIMEOUT, screencapture permissions,
#     brew's JSON field names used in step 6, and that Discover finds the
#     bottle by name in a first-launch VM.
#   - the click on "Open in Terminal" (harness limit); do it by hand once.
#   - Intel only. It was never run on real Intel hardware or a VM.
#
# Teardown: revert the VM to its pre-test snapshot. Otherwise remove
# /usr/local/{Homebrew,bin/brew,Cellar,...} with the installer's own revert
# (Tankard's Homebrew menu, Revert to Standard Homebrew, or intelbrew's docs).
set -uo pipefail

APP=dist/Tankard.app
OUT=./e2e-intel-intelbrew-out
BOTTLE=${BOTTLE:-lz4}
INSTALL_TIMEOUT=${INSTALL_TIMEOUT:-2400}
CONFIRMED=0
while [ $# -gt 0 ]; do
    case "$1" in
        --i-am-in-a-disposable-vm) CONFIRMED=1 ;;
        --app) APP=${2%/}; shift ;;
        --out) OUT=$2; shift ;;
        -h|--help) sed -n '2,60p' "$0"; exit 0 ;;
        *) echo "e2e-intel-intelbrew.sh: unknown option $1" >&2; exit 2 ;;
    esac
    shift
done
[ "$CONFIRMED" = 1 ] || { echo "Refusing: pass --i-am-in-a-disposable-vm (this installs Homebrew for real). See the header." >&2; exit 2; }

mkdir -p "$OUT/shots" "$OUT/app"
OUT=$(cd "$OUT" && pwd)
RESULTS="$OUT/results.tsv"
: > "$RESULTS"
FAILED=0
SUITE=net.mindtricks.tankard.e2e.$$
COPY_ID=net.mindtricks.tankard.e2e.app.$$
COPY_DIR=$(mktemp -d -t tankard-e2e-intel) && [ -d "$COPY_DIR" ] || { echo "e2e-intel-intelbrew.sh: mktemp -d failed" >&2; exit 1; }
APP_PID=

shot() { screencapture -x "$OUT/shots/$1.png" 2>>"$OUT/shots.err" || echo "    (no screenshot $1: Screen Recording permission?)" >&2; }
# step NAME CODE [detail]: record one step's exit code.
step() {
    printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >> "$RESULTS"
    if [ "$2" = 0 ]; then echo "PASS $1 ${3:-}"; else echo "FAIL $1 (exit $2) ${3:-}"; FAILED=1; fi
}
cleanup() {
    [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null
    defaults delete "$SUITE" >/dev/null 2>&1; rm -f ~/Library/Preferences/"$SUITE".plist
    defaults delete "$COPY_ID" >/dev/null 2>&1; rm -f ~/Library/Preferences/"$COPY_ID".plist
    rm -rf "$COPY_DIR"
}
trap cleanup EXIT
bail() { step "$1" "${2:-1}" "${3:-}"; echo "stopping: $1 failed"; exit 1; }

# MARK: 0 preconditions
pre=0; why=
[ "$(uname -m)" = x86_64 ] || { pre=1; why="$why not x86_64;"; }
[ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" != 1 ] || { pre=1; why="$why Rosetta;"; }
[ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" != 1 ] || { pre=1; why="$why arm64 CPU;"; }
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { pre=1; why="$why macOS older than 14;"; }
feat=" $(sysctl -n machdep.cpu.features 2>/dev/null) "
for f in SSE4.2 POPCNT AES PCLMULQDQ; do [[ "$feat" == *" $f "* ]] || { pre=1; why="$why CPU lacks $f;"; }; done
[ ! -e /usr/local/bin/brew ] || { pre=1; why="$why /usr/local/bin/brew exists;"; }
[ ! -e /opt/homebrew/bin/brew ] || { pre=1; why="$why /opt/homebrew/bin/brew exists;"; }
xcode-select -p >/dev/null 2>&1 || { pre=1; why="$why no Command Line Tools;"; }
sudo -n true 2>/dev/null || { pre=1; why="$why sudo needs a password;"; }
[ -x "$APP/Contents/MacOS/Tankard" ] || { pre=1; why="$why no app at $APP;"; }
[ "$pre" = 0 ] || bail "0-preconditions" 1 "$why"
step "0-preconditions" 0 "Intel, macOS $(sw_vers -productVersion), no brew"

# A copy with its own bundle id: a fresh preferences domain, never the real one.
ditto "$APP" "$COPY_DIR/Tankard.app" \
  && /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $COPY_ID" "$COPY_DIR/Tankard.app/Contents/Info.plist" \
  && codesign --force --deep --sign - "$COPY_DIR/Tankard.app" 2>/dev/null \
  || bail "0-app-copy" 1 "could not make the re-signed copy"
BIN="$COPY_DIR/Tankard.app/Contents/MacOS/Tankard"
defaults delete "$SUITE" >/dev/null 2>&1; defaults delete "$COPY_ID" >/dev/null 2>&1

# One launch for steps 1-6a: the app stays on Welcome while the installer runs
# in Terminal, then Check Again, then install.
INSTALLER_DIR="$OUT/installer"; mkdir -p "$INSTALLER_DIR"
BREW_UP="$OUT/brew-ready.flag"; rm -f "$BREW_UP"
cat > "$OUT/app/steps.txt" <<STEPS
expect-welcome
expect-installers intelbrew homebrew
write-installer intelbrew $INSTALLER_DIR
wait-for-file $BREW_UP $INSTALL_TIMEOUT
check-again
expect-ready
expect no-error
install formula $BOTTLE
expect installed $BOTTLE
STEPS
TANKARD_E2E=1 TANKARD_E2E_SUITE="$SUITE" TANKARD_SCRIPT="$OUT/app/steps.txt" TANKARD_SCRIPT_OUT="$OUT/app" \
    TANKARD_E2E_STATE="$OUT/app/state" "$BIN" -ApplePersistenceIgnoreState YES >"$OUT/app/app.log" 2>&1 &
APP_PID=$!

# MARK: 1-2 Welcome, installer script
for i in $(seq 1 120); do [ -s "$INSTALLER_DIR/installer-path.txt" ] && break; kill -0 "$APP_PID" 2>/dev/null || break; sleep 1; done
shot 01-welcome
[ -s "$INSTALLER_DIR/installer-path.txt" ] || bail "1-welcome-and-installer-script" 1 "no installer written; see $OUT/app/app.log"
grep -q "FAIL" "$OUT/app/app.log" && bail "1-welcome-and-installer-script" 1 "a check failed; see $OUT/app/app.log"
step "1-welcome-intelbrew-first" 0 "expect-welcome and expect-installers intelbrew homebrew passed (also eyeball shots/01-welcome.png)"
SCRIPT=$(head -1 "$INSTALLER_DIR/installer-path.txt")
ONE_LINER='/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/d4rkwyng/intelbrew/main/install.sh)"'
[ -x "$SCRIPT" ] && grep -qxF "$ONE_LINER" "$SCRIPT" && [ "$(stat -f %Lp "$SCRIPT")" = 700 ] \
    && step "2-script-executable-and-one-liner" 0 "$SCRIPT" || bail "2-script-executable-and-one-liner" 1 "$SCRIPT"

# Run the file Tankard wrote in Terminal, as Open in Terminal does, but with
# INTELBREW_YES=1 so the installer does not stop at its per-change questions.
osascript -e "tell application \"Terminal\" to activate" \
          -e "tell application \"Terminal\" to do script \"INTELBREW_YES=1 '$SCRIPT'; echo done-\$? > '$OUT/installer.exit'\"" >"$OUT/osascript.out" 2>&1
step "2-terminal-opened" $? "$(cat "$OUT/osascript.out")"
sleep 5; shot 02-terminal-installer-started

# MARK: 3 wait for brew (positive check)
waited=0
while [ $waited -lt "$INSTALL_TIMEOUT" ]; do
    if [ -x /usr/local/bin/brew ] && /usr/local/bin/brew --version >/dev/null 2>&1 && [ -f "$OUT/installer.exit" ]; then break; fi
    [ -f "$OUT/installer.exit" ] && [ "$(cat "$OUT/installer.exit")" != "done-0" ] && break
    sleep 10; waited=$((waited + 10))
done
shot 03-terminal-installer-done
if [ -x /usr/local/bin/brew ] && /usr/local/bin/brew --version >/dev/null 2>&1 && [ "$(cat "$OUT/installer.exit" 2>/dev/null)" = "done-0" ]; then
    step "3-brew-appeared" 0 "$(/usr/local/bin/brew --version | head -1) after ${waited}s"
else
    bail "3-brew-appeared" 1 "after ${waited}s; installer exit: $(cat "$OUT/installer.exit" 2>/dev/null || echo none)"
fi

# MARK: 4-5 Check Again, install the bottle (in the app, still on Welcome)
touch "$BREW_UP"
for i in $(seq 1 60); do grep -q "check-again\|expect-ready" "$OUT/app/results.jsonl" 2>/dev/null && break; sleep 2; done
sleep 3; shot 04-after-check-again
wait "$APP_PID"; APP_RC=$?; APP_PID=
shot 05-after-run
if [ "$APP_RC" = 0 ]; then
    step "4-check-again-leaves-welcome" 0 "expect-ready passed after check-again"
    step "5-install-$BOTTLE-through-tankard" 0 "expect installed $BOTTLE passed"
else
    step "4-5-check-again-and-install" "$APP_RC" "see $OUT/app/results.jsonl and app.log"
fi

# MARK: 6 it came from Intelbrew
BREW=/usr/local/bin/brew
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1
core=$("$BREW" --repository homebrew/core 2>/dev/null); remote=$(git -C "$core" remote get-url origin 2>/dev/null)
[ "$remote" = "https://github.com/d4rkwyng/intelbrew-core" ] \
    && step "6a-core-remote-is-intelbrew-core" 0 "$remote" || step "6a-core-remote-is-intelbrew-core" 1 "remote: ${remote:-none}"
"$BREW" config > "$OUT/brew-config.txt" 2>&1
grep -q "intelbrew-core" "$OUT/brew-config.txt" \
    && step "6b-brew-config-names-intelbrew" 0 || step "6b-brew-config-names-intelbrew" 1 "no intelbrew-core in brew config (HOMEBREW_CORE_GIT_REMOTE may show only in the profile; see $OUT/brew-config.txt)"
"$BREW" info --json=v2 "$BOTTLE" > "$OUT/info.json" 2>"$OUT/info.err"
/usr/bin/python3 -I - "$OUT/info.json" "$("$BREW" --cellar)/$BOTTLE" > "$OUT/verify6.txt" 2>&1 <<'PY'
import json, sys, glob, os
info = json.load(open(sys.argv[1]))
f = info["formulae"][0]
b = f["bottle"]["stable"]
tags = sorted(b["files"])
print("root_url:", b.get("root_url"), "tags:", tags)
ok = "intelbrew-core" in (b.get("root_url") or "") or any("intelbrew-core" in v.get("url", "") for v in b["files"].values())
ok = ok and "sonoma" in tags
inst = f["installed"][0]
print("poured_from_bottle:", inst.get("poured_from_bottle"))
ok = ok and inst.get("poured_from_bottle") is True
sys.exit(0 if ok else 1)
PY
step "6c-bottle-url-tag-sonoma-and-poured" $? "$(tr '\n' ' ' < "$OUT/verify6.txt")"
"$BREW" --cache "$BOTTLE" > "$OUT/cache-path.txt" 2>&1   # a cached download, if kept, is named ...sonoma.bottle...
ls -l "$("$BREW" --cache)/downloads" > "$OUT/downloads.txt" 2>&1; grep -i "$BOTTLE.*sonoma" "$OUT/downloads.txt" >/dev/null \
    && step "6d-cached-download-is-sonoma-bottle" 0 || step "6d-cached-download-is-sonoma-bottle" 0 "informational: no cached sonoma download listed (brew may have cleaned it): $OUT/downloads.txt"
"$BREW" test "$BOTTLE" >/dev/null 2>&1; echo "info: brew test $BOTTLE exit $?" >> "$OUT/verify6.txt"
shot 06-end

# MARK: 7 teardown
echo "7-teardown: nothing is undone. Revert the VM to its snapshot. Results: $RESULTS" | tee -a "$OUT/notes.txt"
[ "$FAILED" = 0 ] && echo "ALL STEPS PASSED" || echo "SOME STEPS FAILED"
exit "$FAILED"
