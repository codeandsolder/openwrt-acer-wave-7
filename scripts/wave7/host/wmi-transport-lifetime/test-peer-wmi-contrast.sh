#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$(realpath "$0")")"
script=$PWD/run-peer-wmi-contrast.sh
for scenario in normal bad-control bad-candidate boot-failure verified-rollback restore-failure; do
    fail(){ exit 17; }
    parent=normal-six; six=trace-six; five=trace-five; prev=parent-run
    transition(){
        printf '%s\n' "$4"
        case "$scenario:$4" in boot-failure:witness-five|restore-failure:restore-six) fail ;; esac
        next="$4-run"
        if [[ $scenario:$4 == verified-rollback:witness-five ]]; then return 2; fi
        case "$4" in
            witness-six) [[ $1 == "$six" && $2 == "$parent" && $3 == "$prev" ]] || fail ;;
            witness-five) [[ $1 == "$five" && $2 == "$six" && $3 == witness-six-run ]] || fail ;;
            restore-six) [[ $1 == "$six" && $2 == "$five" && $3 == witness-five-run ]] || fail ;;
            restore-parent) [[ $1 == "$parent" && $2 == "$six" && ( $3 == restore-six-run || $3 == witness-six-run || ( $scenario == verified-rollback && $3 == witness-five-run ) ) ]] || fail ;;
        esac
    }
    capture(){
        printf 'capture-%s\n' "$3"
        case "$scenario:$3" in bad-control:six|bad-candidate:five) return 1 ;; esac
    }
    rc=0
    log=$(source <(sed -n '/^transition "\$six" "\$parent"/,$p' "$script")) || rc=$?
    case $scenario in
        normal) [[ $rc == 0 && $log == *$'witness-six\ncapture-six\nwitness-five\ncapture-five\nrestore-six\nrestore-parent'* ]] ;;
        bad-control) [[ $rc == 17 && $log == $'witness-six\ncapture-six\nrestore-parent' ]] ;;
        bad-candidate) [[ $rc == 17 && $log == $'witness-six\ncapture-six\nwitness-five\ncapture-five\nrestore-six\nrestore-parent' ]] ;;
        boot-failure) [[ $rc == 17 && $log == $'witness-six\ncapture-six\nwitness-five' ]] ;;
        verified-rollback) [[ $rc == 17 && $log == $'witness-six\ncapture-six\nwitness-five\nrestore-parent' ]] ;;
        restore-failure) [[ $rc == 17 && $log == $'witness-six\ncapture-six\nwitness-five\ncapture-five\nrestore-six' ]] ;;
    esac
done
echo PEER_WMI_CONTRAST_SEQUENCE_PASS
