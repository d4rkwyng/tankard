#!/bin/bash
# Scripts/l10n-gate.sh: called by Scripts/verify.sh. Runs the full Scripts/l10n-lockguard-check.sh
# only when Scripts/l10n.py or that check differs from origin/main (it runs a few python processes
# and copies the lane scripts, so it is not run on every verify). The check uses PRIVATE lane copies under a temp
# dir, never the fleet lanes, so it cannot queue behind other jobs. Fails closed: if the diff cannot be computed
# (no origin/main), the check runs. A failing check, including its 60-second private-lane grant budget, fails the gate.
set -u
cd "$(dirname "$0")/.." || exit 1
if git diff --quiet origin/main...HEAD -- Scripts/l10n.py Scripts/l10n-lockguard-check.sh; then
    echo "l10n-gate: Scripts/l10n.py and l10n-lockguard-check.sh unchanged vs origin/main; guard check skipped"
    exit 0
fi
echo "l10n-gate: l10n.py or l10n-lockguard-check.sh differs from origin/main (or cannot be compared); running Scripts/l10n-lockguard-check.sh"
exec Scripts/l10n-lockguard-check.sh
