#!/bin/bash
# Date gate for one CHANGELOG heading. Sourced by changelog-section.sh and
# publish-release.sh. Defining these functions has no side effect.
#
# changelog_date_gate <changelog-file|-> <version> <today>
#   0  the heading is dated today, and both dates are real calendar dates
#   3  both dates are real and they differ
#      stdout: date-mismatch tag-date=YYYY-MM-DD today=YYYY-MM-DD
#      stderr: a human message
#   1  any other refusal (no file, no heading, no date, or a date that is not real)
#
# A file argument of "-" reads the changelog from stdin and skips the file test.
# Any other argument is a path that must exist.
#
# The heading is the first line that STARTS with "## [X.Y.Z]" (a leading "v" on
# the version is dropped). A carriage return at the end of that line is removed.
# BSD date -j -f is lenient (2026-02-30 becomes 2026-03-02), so a date counts as
# real only when /bin/date round-trips it to the same text. In UTC: date fills
# in the current time of day, which some real days skip in zones whose clocks change.

changelog_date_real() { # $1 candidate YYYY-MM-DD
    local got
    got=$(TZ=UTC /bin/date -j -f %Y-%m-%d "$1" +%Y-%m-%d 2>/dev/null) || return 1
    [ "$got" = "$1" ]
}

changelog_date_gate() {
    local file=$1 version=$2 today=$3 heading dated
    version=${version#v}
    if [ "$file" != "-" ] && [ ! -f "$file" ]; then
        echo "changelog-section: no such file $file" >&2
        return 1
    fi
    case "$today" in
        [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
        *) echo "changelog-section: today's date '$today' is not YYYY-MM-DD" >&2; return 1 ;;
    esac
    if ! changelog_date_real "$today"; then
        echo "changelog-section: today's date '$today' is not a real calendar date" >&2
        return 1
    fi
    # Anchored: index == 1, so prose or an earlier line that merely contains the heading does not count.
    # Read to EOF. An early exit closes a pipe and the writer dies with SIGPIPE.
    # A heading inside a ``` block is an example, not the section.
    # A NUL becomes \001: a shell variable drops it, and a heading with one would read as clean.
    heading=$(cat -- "$file" | LC_ALL=C tr '\000' '\001' | LC_ALL=C awk -v want="## [$version]" '/^ ? ? ?```/ { fence = !fence } !fence && index($0, want) == 1 && !found { sub(/\r$/, ""); print; found = 1 }')
    [ -n "$heading" ] || { echo "changelog-section: no '## [$version]' heading in $file" >&2; return 1; }
    dated=$(printf '%s\n' "$heading" | sed -n 's/^## \[[^]]*\] - \([0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\)$/\1/p')
    if [ -z "$dated" ]; then
        echo "changelog-section: refusing to publish $version: its heading '$heading' has no ' - YYYY-MM-DD' date" >&2
        return 1
    fi
    if ! changelog_date_real "$dated"; then
        echo "changelog-section: refusing to publish $version: its heading date '$dated' is not a real calendar date" >&2
        return 1
    fi
    if [ "$dated" != "$today" ]; then
        echo "changelog-section: refusing to publish $version: CHANGELOG.md dates it $dated but today is $today (America/Boise). Set the heading to '## [$version] - $today' and publish again." >&2
        echo "date-mismatch tag-date=$dated today=$today"
        return 3
    fi
    echo "changelog-section: $version is dated $dated, today in America/Boise: ok"
    return 0
}
