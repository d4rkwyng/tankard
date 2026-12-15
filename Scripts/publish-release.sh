#!/bin/bash
# Publishes a Tankard draft release, after the CHANGELOG date gate.
#
#   Scripts/publish-release.sh [--date-mismatch-ok "<reason>"] X.Y.Z     (a leading "v" is dropped)
#
# release.yml makes a DRAFT at the tag; it is published by hand only after the notarized-zip
# VM pass on macOS 15 and 26. This is that hand step. It resolves the tag to one commit
# (`git rev-parse --verify refs/tags/vX.Y.Z^{commit}`), reads CHANGELOG.md from that commit
# (`git show <sha>:CHANGELOG.md`: what shipped, not the working tree, and not some other ref
# that happens to be named vX.Y.Z), and refuses when the tag does not exist. It reads today's
# date once with `TZ=America/Boise date +%F` and calls changelog_date_gate. Nothing in the
# environment can change that date, the clock, or which repository is published. Both dates
# must be real calendar dates. Then, from the repository root, it runs
# `gh release edit vX.Y.Z --repo d4rkwyng/tankard --draft=false`.
#
# A date mismatch never means re-tagging, rebuilding or re-notarizing. The remedy: fix the date on main
# (a CHANGELOG-only commit), edit the draft release's notes to match, then publish with
#   --date-mismatch-ok "<reason, quoting HK-47's OK>"
# which still prints the mismatch, appends one line to release-overrides.log at the repo root
# (ISO time, version, tag date, today, reason, git user.name), and then publishes. It overrides ONLY
# a real date mismatch (exit 3 from the gate). A missing tag, heading or date, an invalid date, or a
# bad version still refuses. The reason is one non-empty line, has no control character, does not
# start with "-", and is not a version; the flag is given at most once (else exit 2). A user.name
# with a control character, or a UTC timestamp that cannot be read, refuses before the log is
# written and before gh runs. Commit release-overrides.log with the next CHANGELOG commit.
set -euo pipefail

# Inherited git locations must not redirect the tag read onto some other repo.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_CEILING_DIRECTORIES
unset GH_REPO

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"

# A temp directory may be removed only after this passes: non-empty path, existing
# empty directory, physical path strictly inside physical ${TMPDIR:-/tmp}.
require_safe_tmpdir() {
    local path=$1 phys base base_phys
    [ -n "$path" ] && [ -d "$path" ] || return 1
    [ -z "$(ls -A "$path")" ] || return 1
    phys=$(cd "$path" && pwd -P) || return 1
    base=${TMPDIR:-/tmp}
    [ -n "$base" ] && [ -d "$base" ] || return 1
    base_phys=$(cd "$base" && pwd -P) || return 1
    case "$phys/" in
        "$base_phys"/*) return 0 ;;
        *) return 1 ;;
    esac
}

usage() { echo "usage: publish-release.sh [--date-mismatch-ok \"<reason>\"] X.Y.Z" >&2; exit 2; }
override=0 reason="" seen_override=0
while [ $# -gt 0 ]; do
    case "$1" in
        --date-mismatch-ok)
            [ "$seen_override" = 0 ] || { echo "publish-release: --date-mismatch-ok may be given only once" >&2; exit 2; }
            seen_override=1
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
    reason_plain=$(printf '%s' "$reason" | tr -d '[:cntrl:]')
    [ "$reason_plain" = "$reason" ] || { echo "publish-release: the reason must not contain control characters" >&2; exit 2; }
    case "$reason" in -*) echo "publish-release: the reason must not start with '-'" >&2; exit 2 ;; esac
    if [[ $reason =~ ^v?[0-9]+\.[0-9]+\.[0-9]+ ]]; then
        echo "publish-release: the reason must not look like a version" >&2
        exit 2
    fi
fi
tag="v$ver"
ver_base=${ver%%-*}   # 0.3.1-rc1 -> 0.3.1, as release.yml does
# refs/tags/ only. A plain ref named vX.Y.Z must not win the lookup.
sha=$(git -C "$root" rev-parse --verify "refs/tags/$tag^{commit}") || { echo "publish-release: NOT published: no tag $tag in $root (fetch it; never publish a draft whose tag this clone cannot see)." >&2; exit 1; }
[ -n "$sha" ] || { echo "publish-release: NOT published: no tag $tag in $root (fetch it; never publish a draft whose tag this clone cannot see)." >&2; exit 1; }
# A template under TMPDIR: bare `mktemp -d` on macOS follows the user temp dir and ignores TMPDIR.
tmp_root=${TMPDIR:-/tmp}
tmp=$(mktemp -d "$tmp_root/publish-release.XXXXXX") || { echo "publish-release: mktemp -d failed" >&2; exit 1; }
if ! require_safe_tmpdir "$tmp"; then
    echo "publish-release: mktemp -d did not return an empty directory inside TMPDIR" >&2
    exit 1
fi
trap 'rm -rf "$tmp"' EXIT
git -C "$root" show "$sha:CHANGELOG.md" > "$tmp/CHANGELOG.md" || { echo "publish-release: NOT published: $tag has no CHANGELOG.md" >&2; exit 1; }
# shellcheck source=changelog-date-lib.sh
. "$here/changelog-date-lib.sh"
today=$(TZ=America/Boise date +%F) || today=
[ -n "${today:-}" ] || { echo "publish-release: NOT published: could not read today's date in America/Boise" >&2; exit 1; }
rc=0
out=$(changelog_date_gate "$tmp/CHANGELOG.md" "$ver_base" "$today") || rc=$?
printf '%s\n' "$out" | grep -v '^date-mismatch ' || true
if [ "$rc" = 3 ] && [ "$override" = 1 ]; then
    tagdate=$(printf '%s\n' "$out" | sed -n 's/^date-mismatch tag-date=\([0-9-]*\) today=.*/\1/p')
    today=$(printf '%s\n' "$out" | sed -n 's/^date-mismatch tag-date=[0-9-]* today=\([0-9-]*\)$/\1/p')
    [ -n "$tagdate" ] && [ -n "$today" ] || { echo "publish-release: NOT published: could not read the two dates from the check" >&2; exit 1; }
    user=$(git -C "$root" config user.name 2>/dev/null || true); user=${user:-unknown}
    user_plain=$(printf '%s' "$user" | tr -d '[:cntrl:]')
    [ "$user_plain" = "$user" ] || { echo "publish-release: NOT published: git user.name contains a control character" >&2; exit 1; }
    ts=$(date -u +%Y-%m-%dT%H:%M:%SZ) || { echo "publish-release: NOT published: could not read the UTC timestamp" >&2; exit 1; }
    [ -n "$ts" ] || { echo "publish-release: NOT published: could not read the UTC timestamp" >&2; exit 1; }
    echo "publish-release: DATE MISMATCH OVERRIDDEN: $tag's CHANGELOG dates $ver_base $tagdate, today is $today (America/Boise). Reason: $reason" >&2
    printf '%s version=%s tag-date=%s today=%s reason="%s" user="%s"\n' "$ts" "$ver" "$tagdate" "$today" "${reason//\"/\'}" "${user//\"/\'}" >> "$root/release-overrides.log" \
        || { echo "publish-release: NOT published: could not write $root/release-overrides.log" >&2; exit 1; }
elif [ "$rc" != 0 ]; then
    echo "publish-release: NOT published (the CHANGELOG date gate refused)." >&2
    [ "$rc" = 3 ] && echo "publish-release: remedy, never a re-tag: fix the date on main (CHANGELOG-only commit), edit the draft's notes to match, then publish with --date-mismatch-ok \"<reason quoting HK-47's OK>\"." >&2
    exit 1
fi
# Not exec: the EXIT trap has to remove the temp directory, then we exit with gh's status.
cd "$root"
set +e
gh release edit "$tag" --repo d4rkwyng/tankard --draft=false
gh_rc=$?
set -e
exit "$gh_rc"
