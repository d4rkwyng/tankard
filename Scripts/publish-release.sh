#!/bin/bash
# Publishes a Tankard draft release, after the CHANGELOG date gate.
#
#   Scripts/publish-release.sh [--date-mismatch-ok "<reason>"] X.Y.Z     (a leading "v" is dropped)
#
# release.yml makes a DRAFT at the tag; it is published by hand only after the notarized-zip
# VM pass on macOS 15 and 26. This is that hand step. It resolves the tag to one commit
# (`git --no-replace-objects rev-parse --verify refs/tags/vX.Y.Z^{commit}`), reads CHANGELOG.md
# from that commit into a shell variable
# (`git --no-replace-objects show <sha>:CHANGELOG.md`: what shipped, not the working tree, and not
# some other ref that happens to be named vX.Y.Z), and refuses when the tag does not exist or has
# no CHANGELOG.md. It reads today's calendar day once with /bin/date (TZ=America/Boise) and calls
# changelog_date_gate on that text. No environment variable changes today's date, the repository,
# or the host gh uses. The clock is read with /bin/date. An operator who edits this script or
# changelog-date-lib.sh is out of scope. Both dates must be real calendar dates. Then, from the
# repository root, it runs
# `gh release edit vX.Y.Z --repo github.com/d4rkwyng/tankard --draft=false`.
#
# A date mismatch never means re-tagging, rebuilding or re-notarizing. The remedy: fix the date on main
# (a CHANGELOG-only commit), edit the draft release's notes to match, then publish with
#   --date-mismatch-ok "<reason, quoting the maintainer's OK>"
# which still prints the mismatch, appends one line to release-overrides.log at the repo root
# (ISO time, version, tag date, today, reason, git user.name), and then publishes. It overrides ONLY
# a real date mismatch (exit 3 from the gate). A missing tag, heading or date, an invalid date, or a
# bad version still refuses. The reason is one non-empty line, has no control character, does not
# start with "-", and is not a version; the flag is given at most once (else exit 2). A user.name
# with a control character, or a UTC timestamp that cannot be read, refuses before the log is
# written and before gh runs. Commit release-overrides.log with the next CHANGELOG commit.
set -euo pipefail

# Inherited git locations and gh host/repo must not redirect the publish.
while IFS= read -r v; do
    case $v in GIT_*[!A-Za-z0-9_]*) ;; GIT_*) unset "$v" ;; esac   # an exported name can hold spaces or "-"
done < <(compgen -e)
unset GH_REPO GH_HOST

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"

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
    [ -n "$trimmed" ] || { echo "publish-release: --date-mismatch-ok needs a non-empty reason (quote the maintainer's OK)" >&2; exit 2; }
    case "$reason" in *[$'\n\r']*) echo "publish-release: the reason must be one line" >&2; exit 2 ;; esac
    reason_plain=$(printf '%s' "$reason" | tr -d '[:cntrl:]')
    [ "$reason_plain" = "$reason" ] || { echo "publish-release: the reason must not contain control characters" >&2; exit 2; }
    case "$reason" in -*) echo "publish-release: the reason must not start with '-'" >&2; exit 2 ;; esac
    if [[ $reason =~ ^v?[0-9]+\.[0-9]+\.[0-9]+[^[:space:]]*$ ]]; then
        echo "publish-release: the reason must not look like a version" >&2
        exit 2
    fi
fi
tag="v$ver"
ver_base=${ver%%-*}   # 0.3.1-rc1 -> 0.3.1, as release.yml does
# refs/tags/ only. A plain ref named vX.Y.Z must not win the lookup.
sha=$(git -C "$root" --no-replace-objects rev-parse --verify "refs/tags/$tag^{commit}") || { echo "publish-release: NOT published: no tag $tag in $root (fetch it; never publish a draft whose tag this clone cannot see)." >&2; exit 1; }
[ -n "$sha" ] || { echo "publish-release: NOT published: no tag $tag in $root (fetch it; never publish a draft whose tag this clone cannot see)." >&2; exit 1; }
changelog=$(git -C "$root" --no-replace-objects show "$sha:CHANGELOG.md") || { echo "publish-release: NOT published: $tag has no CHANGELOG.md" >&2; exit 1; }
# shellcheck source=changelog-date-lib.sh
. "$here/changelog-date-lib.sh"
today=$(TZ=America/Boise /bin/date +%F) || today=
[ -n "${today:-}" ] || { echo "publish-release: NOT published: could not read today's date in America/Boise" >&2; exit 1; }
rc=0
out=$(changelog_date_gate - "$ver_base" "$today" <<<"$changelog") || rc=$?
printf '%s\n' "$out" | grep -v '^date-mismatch ' || true
if [ "$rc" = 3 ] && [ "$override" = 1 ]; then
    tagdate=$(printf '%s\n' "$out" | sed -n 's/^date-mismatch tag-date=\([0-9-]*\) today=.*/\1/p')
    today=$(printf '%s\n' "$out" | sed -n 's/^date-mismatch tag-date=[0-9-]* today=\([0-9-]*\)$/\1/p')
    [ -n "$tagdate" ] && [ -n "$today" ] || { echo "publish-release: NOT published: could not read the two dates from the check" >&2; exit 1; }
    # Command substitution drops trailing newlines, so a name that ends with one would slip through.
    user=
    IFS= read -r -d '' user < <(git -C "$root" config -z --get user.name 2>/dev/null) || true
    [ -n "$user" ] || user=unknown
    user_plain=$(printf '%s' "$user" | tr -d '[:cntrl:]')
    [ "$user_plain" = "$user" ] || { echo "publish-release: NOT published: git user.name contains a control character" >&2; exit 1; }
    ts=$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ) || ts=
    [ -n "${ts:-}" ] || { echo "publish-release: NOT published: could not read the UTC timestamp" >&2; exit 1; }
    echo "publish-release: DATE MISMATCH OVERRIDDEN: $tag's CHANGELOG dates $ver_base $tagdate, today is $today (America/Boise). Reason: $reason" >&2
    printf '%s version=%s tag-date=%s today=%s reason="%s" user="%s"\n' "$ts" "$ver" "$tagdate" "$today" "${reason//\"/\'}" "${user//\"/\'}" >> "$root/release-overrides.log" \
        || { echo "publish-release: NOT published: could not write $root/release-overrides.log" >&2; exit 1; }
elif [ "$rc" != 0 ]; then
    echo "publish-release: NOT published (the CHANGELOG date gate refused)." >&2
    [ "$rc" = 3 ] && echo "publish-release: remedy, never a re-tag: fix the date on main (CHANGELOG-only commit), edit the draft's notes to match, then publish with --date-mismatch-ok \"<reason quoting the maintainer's OK>\"." >&2
    exit 1
fi
cd "$root"
exec gh release edit "$tag" --repo github.com/d4rkwyng/tankard --draft=false
