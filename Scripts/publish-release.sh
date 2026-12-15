#!/bin/bash
# Publishes a Tankard draft release, after the CHANGELOG date gate.
#
#   Scripts/publish-release.sh 0.9.15 [CHANGELOG.md]     (a leading "v" is dropped)
#
# release.yml makes a DRAFT at the tag; it is published by hand only after the notarized-zip
# VM pass on macOS 15 and 26. This is that hand step: it first runs
# `changelog-section.sh --check-date`, and refuses (nothing is published, gh is not called) when the
# version's CHANGELOG heading is not dated today in America/Boise; then it runs
# `gh release edit v<version> --draft=false`. Fix the heading date and run it again.
# Run it from a clone whose CHANGELOG.md is the tagged one, with gh signed in.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
ver=${1:?usage: publish-release.sh X.Y.Z [CHANGELOG.md]}
ver=${ver#v}
[[ $ver =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || { echo "publish-release: '$ver' is not a version like 0.9.15 or 0.9.15-rc1" >&2; exit 2; }
# CHANGELOG_TODAY replaces today's date for the tests only; a real publish never honours it (the tests set
# PUBLISH_RELEASE_TEST=1). GH_REPO is dropped too: the check reads THIS clone's CHANGELOG, so gh must act on
# this clone's repository, not one an inherited GH_REPO names.
[ "${PUBLISH_RELEASE_TEST:-}" = 1 ] || unset CHANGELOG_TODAY
unset GH_REPO
file=${2:-$here/../CHANGELOG.md}
base=${ver%%-*}   # 0.3.1-rc1 -> 0.3.1, as release.yml does
"$here/changelog-section.sh" --check-date "$base" "$file" || { echo "publish-release: NOT published (the CHANGELOG date gate refused)." >&2; exit 1; }
exec gh release edit "v$ver" --draft=false
