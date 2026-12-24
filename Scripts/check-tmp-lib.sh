#!/bin/bash
# Shared temp-directory guard for the check harnesses. Sourced, not a test.
#
# check_tmp_guard <dir> returns 0 only when all of these hold:
#   the path is non-empty and absolute
#   it is an existing directory
#   it is empty, and the listing command succeeded (a failed listing is not "empty")
#   its physical path (cd -P && pwd -P) is strictly inside physical ${TMPDIR:-/tmp}
#     (the directory equal to that base is refused; a sibling such as ${base}2 is refused)

check_tmp_guard() { # dir
    local path=$1 phys base base_phys listing
    [ -n "${path:-}" ] || return 1
    case "$path" in
        /*) ;;
        *) return 1 ;;
    esac
    [ -d "$path" ] || return 1
    # The "x" keeps a name made only of newlines, which $(...) would drop.
    listing=$(ls -A "$path" && printf x) || return 1
    [ "$listing" = x ] || return 1
    phys=$(cd -P "$path" && pwd -P) || return 1
    base=${TMPDIR:-/tmp}
    [ -n "$base" ] && [ -d "$base" ] || return 1
    base_phys=$(cd -P "$base" && pwd -P) || return 1
    [ -n "$phys" ] && [ -n "$base_phys" ] || return 1
    [ "$phys" != "$base_phys" ] || return 1
    if [[ "$phys/" == "$base_phys"/* ]]; then
        return 0
    fi
    return 1
}
