# Sourced (not run) by layout-check.sh, panel-check.sh and settings-check.sh.
#
#   wait_snapshot_app PID LIMIT_SECONDS NAME
#
# Waits for a background snapshot launch (TANKARD_SNAPSHOT_QUIT=1: the app
# quits itself once it has written its snapshot) and fails closed. Returns 0
# only when the app exited on its own, within LIMIT_SECONDS, with status 0.
# Returns 1, printing why on stderr, when it was still running at the limit
# (it is then killed and reaped) or when it exited non-zero (a crash on the
# way out, a failed quit). These checks used to kill it and `wait ... || true`,
# so a hang or a non-zero exit passed as long as the check lines had printed.
wait_snapshot_app() {
    local pid=$1 limit=$2 name=$3 i rc=0
    for i in $(seq 1 "$limit"); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    if kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        echo "$name: FAIL the app was still running after ${limit}s (it should quit by itself); killed it" >&2
        return 1
    fi
    wait "$pid" 2>/dev/null || rc=$?
    if [ "$rc" != 0 ]; then
        echo "$name: FAIL the app exited with status $rc" >&2
        return 1
    fi
    return 0
}
