#!/bin/sh
# One bounded BE high-limit change, before association, with exact restoration.
set -eu
[ "$#" = 3 ]
boot=$1
seconds=$2
requested=$3
[ "$seconds" = 335 ]
case "$requested" in ''|*[!0-9]*) exit 2 ;; esac
[ "${#requested}" -le 9 ]
[ "$(id -u)" = 0 ]
phy=/sys/kernel/debug/ieee80211/phy0
same_boot(){ [ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ]; }
healthy(){
    same_boot || return 1
    for p in 0 1 2; do
        [ "$(cat /sys/class/remoteproc/remoteproc$p/state)" = running ] || return 1
    done
}
policy(){
    printf 'AQL_POLICY_BEGIN\n'
    cat "$phy/aql_enable" || return 1
    cat "$phy/aql_threshold" || return 1
    awk '{$1=$1;print}' "$phy/aql_txq_limit" || return 1
    printf 'AQL_POLICY_END\n'
}
drained(){
    local snapshot
    snapshot=$(read_debugfs_once "$phy/aql_pending") || return 1
    printf '%s\n' "$snapshot" | awk 'BEGIN {split("VO VI BE BK BC/MC total", names, " ")}
         NR==1 {if ($1!="AC" || $2!="AQL" || $3!="pending" || NF!=3) exit 1;next}
         NF!=3 || $1!=names[NR-1] || $2!="0" || $3!="us" {exit 1}
         END {if (NR!=7) exit 1}'
}
wait_drain(){
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        if drained; then return 0; fi
        sleep 1
    done
    return 1
}
write_be(){ printf '2 %s %s\n' "$1" "$2" > "$phy/aql_txq_limit"; }
healthy
iw phy phy0 info | grep -Fq 'Airtime Queue Limits (AQL)'
[ -z "$(iw dev ap-mld0 station dump)" ]
wait_drain
original=$(policy)
[ "$(printf '%s\n' "$original" | sed -n '2p')" = 1 ]
threshold=$(printf '%s\n' "$original" | sed -n '3p')
pair=$(printf '%s\n' "$original" | awk '$1=="BE" && NF==3 {print $2,$3; count++} END {if(count!=1)exit 1}')
set -- $pair
[ "$#" = 2 ]
low=$1
high=$2
for value in "$low" "$high" "$threshold"; do
    case "$value" in ''|*[!0-9]*) exit 2 ;; esac
    [ "${#value}" -le 9 ]
done
[ "$low" -le "$high" ]
[ "$high" -lt "$requested" ]
[ "$requested" -le "$threshold" ]
expected=$(printf '%s\n' "$original" | awk -v high="$requested" '$1=="BE" {$3=high} {print}')
cleanup(){
    rc=$?
    trap - EXIT HUP INT TERM
    if same_boot; then
        wait_drain || rc=1
        if write_be "$low" "$high" && restored=$(policy) && [ "$restored" = "$original" ]; then
            printf 'AQL_LIMIT_RESTORE\n%s\n' "$restored"
        else
            rc=1
        fi
    else
        rc=1
    fi
    printf 'AQL_LIMIT_END rc=%s\n' "$rc"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' HUP INT TERM
printf 'AQL_LIMIT_ORIGINAL\n%s\n' "$original"
write_be "$low" "$requested"
[ "$(policy)" = "$expected" ]
healthy
read -r now _ </proc/uptime
printf 'AQL_LIMIT_READY boot=%s uptime=%s high=%s seconds=%s\n' "$boot" "$now" "$requested" "$seconds"
sleep "$seconds"
healthy
[ "$(policy)" = "$expected" ]
read -r now _ </proc/uptime
printf 'AQL_LIMIT_STOP boot=%s uptime=%s\n' "$boot" "$now"
