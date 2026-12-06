#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# A negative assertion must fail on a match *or* a grep error. In Bash,
# standalone "! grep ..." is exempt from errexit.
require_no_match() {
    local result
    if grep "$@"; then
        printf 'Unexpected matching content: %s\n' "$*" >&2
        return 1
    else
        result=$?
        if (( result == 1 )); then
            return 0
        fi
        return "$result"
    fi
}
