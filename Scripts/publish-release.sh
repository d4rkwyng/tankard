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
case "$ver" in
    [0-9]*.[0-9]*.[0-9]*) ;;
    *) echo "publish-release: '$ver' is not a version like 0.9.15" >&2; exit 2 ;;
esac
case "$ver" in *[!0-9A-Za-z.-]*) echo "publish-release: '$ver' is not a version like 0.9.15" >&2; exit 2 ;; esac
file=${2:-$here/../CHANGELOG.md}
base=${ver%%-*}   # 0.3.1-rc1 -> 0.3.1, as release.yml does
"$here/changelog-section.sh" --check-date "$base" "$file" || { echo "publish-release: NOT published (the CHANGELOG date gate refused)." >&2; exit 1; }
exec gh release edit "v$ver" --draft=false
