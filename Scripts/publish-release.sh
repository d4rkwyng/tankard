#!/bin/bash
# Publishes a Tankard draft release, after the CHANGELOG date gate.
#
#   Scripts/publish-release.sh [--date-mismatch-ok "<reason>"] X.Y.Z     (a leading "v" is dropped)
#
# release.yml makes a DRAFT at the tag; it is published by hand only after the notarized-zip
# VM pass on macOS 15 and 26. This is that hand step. It reads CHANGELOG.md FROM THE TAG
# (`git show vX.Y.Z:CHANGELOG.md`: what shipped, not the working tree), refuses when the tag does not
# exist, runs `changelog-section.sh --check-date` on it, and refuses (nothing is published, gh is not
# called) when the version's heading is not dated today in America/Boise. Then it runs
# `gh release edit vX.Y.Z --draft=false`. Run it from a clone with the tag fetched, gh signed in.
#
# A date mismatch never means re-tagging, rebuilding or re-notarizing. The remedy: fix the date on main
# (a CHANGELOG-only commit), edit the draft release's notes to match, then publish with
#   --date-mismatch-ok "<reason, quoting HK-47's OK>"
# which still prints the mismatch, appends one line to release-overrides.log at the repo root
# (ISO time, version, tag date, today, reason, git user.name), and then publishes. It overrides ONLY
# a date mismatch: a missing tag, heading or date, or a bad version, still refuses. An empty reason is
# refused (exit 2). Commit release-overrides.log with the next CHANGELOG commit.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
usage() { echo "usage: publish-release.sh [--date-mismatch-ok \"<reason>\"] X.Y.Z" >&2; exit 2; }
override=0 reason=""
while [ $# -gt 0 ]; do
    case "$1" in
        --date-mismatch-ok)
            [ $# -ge 2 ] || { echo "publish-release: --date-mismatch-ok needs a reason" >&2; exit 2; }
            override=1 reason=$2; shift 2 ;;
        -*) echo "publish-release: unknown option $1" >&2; usage ;;
        *) break ;;
    esac
done
[ $# -eq 1 ] || usage
ver=${1#v}
[[ $ver =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || { echo "publish-release: '$ver' is not a version like 0.9.15 or 0.9.15-rc1" >&2; exit 2; }
if [ "$override" = 1 ]; then
    trimmed=$(printf '%s' "$reason" | tr -d '[:space:]')
    [ -n "$trimmed" ] || { echo "publish-release: --date-mismatch-ok needs a non-empty reason (quote HK-47's OK)" >&2; exit 2; }
    case "$reason" in *[$'\n\r']*) echo "publish-release: the reason must be one line" >&2; exit 2 ;; esac
fi
# CHANGELOG_TODAY replaces today's date for the tests only; a real publish never honours it (the tests set
# PUBLISH_RELEASE_TEST=1). GH_REPO is dropped too: the check reads THIS clone's tag, so gh must act on
# this clone's repository, not one an inherited GH_REPO names.
[ "${PUBLISH_RELEASE_TEST:-}" = 1 ] || unset CHANGELOG_TODAY
unset GH_REPO
tag="v$ver"
git -C "$root" rev-parse -q --verify "refs/tags/$tag^{commit}" >/dev/null || { echo "publish-release: NOT published: no tag $tag in $root (fetch it; never publish a draft whose tag this clone cannot see)." >&2; exit 1; }
tmp=$(mktemp -d) && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "publish-release: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
git -C "$root" show "$tag:CHANGELOG.md" > "$tmp/CHANGELOG.md" || { echo "publish-release: NOT published: $tag has no CHANGELOG.md" >&2; exit 1; }
base=${ver%%-*}   # 0.3.1-rc1 -> 0.3.1, as release.yml does
rc=0
out=$("$here/changelog-section.sh" --check-date "$base" "$tmp/CHANGELOG.md") || rc=$?
printf '%s\n' "$out" | grep -v '^date-mismatch ' || true
if [ "$rc" = 3 ] && [ "$override" = 1 ]; then
    tagdate=$(printf '%s\n' "$out" | sed -n 's/^date-mismatch tag-date=\([0-9-]*\) today=.*/\1/p')
    today=$(printf '%s\n' "$out" | sed -n 's/^date-mismatch tag-date=[0-9-]* today=\([0-9-]*\)$/\1/p')
    [ -n "$tagdate" ] && [ -n "$today" ] || { echo "publish-release: NOT published: could not read the two dates from the check" >&2; exit 1; }
    user=$(git -C "$root" config user.name 2>/dev/null || true); user=${user:-unknown}
    echo "publish-release: DATE MISMATCH OVERRIDDEN: $tag's CHANGELOG dates $base $tagdate, today is $today (America/Boise). Reason: $reason" >&2
    printf '%s version=%s tag-date=%s today=%s reason="%s" user="%s"\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$ver" "$tagdate" "$today" "${reason//\"/\'}" "${user//\"/\'}" >> "$root/release-overrides.log" \
        || { echo "publish-release: NOT published: could not write $root/release-overrides.log" >&2; exit 1; }
elif [ "$rc" != 0 ]; then
    echo "publish-release: NOT published (the CHANGELOG date gate refused)." >&2
    [ "$rc" = 3 ] && echo "publish-release: remedy, never a re-tag: fix the date on main (CHANGELOG-only commit), edit the draft's notes to match, then publish with --date-mismatch-ok \"<reason quoting HK-47's OK>\"." >&2
    exit 1
fi
exec gh release edit "$tag" --draft=false
