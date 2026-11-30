#!/bin/sh
# Same-boot reversible test of Ethernet RPS masks. No persistent UCI edits.
set -eu
[ "$#" -eq 3 ]
boot=$1
seconds=$2
mask=$3
[ "$seconds" = 335 ]
case "$mask" in 0|f) ;; *) exit 2 ;; esac
check_boot(){ [ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ]; }
check_boot
[ "$(id -u)" = 0 ]
[ "$(cat /sys/devices/system/cpu/online)" = 0-3 ]
[ "$(cat /proc/sys/net/core/rps_sock_flow_entries)" = 0 ]
[ -z "$(iw dev ap-mld0 station dump)" ]
for p in 0 1 2; do
    [ "$(cat /sys/class/remoteproc/remoteproc$p/state)" = running ]
done
paths=''
for dev in lan switch; do
    d=/sys/class/net/$dev
    idx=$(cat "$d/ifindex")
    case "$idx" in ''|*[!0-9]*) exit 2 ;; esac
    n=0
    for q in "$d"/queues/rx-*; do
        [ -d "$q" ] || exit 1
        [ "$(cat "$q/rps_cpus")" = 1 ]
        [ "$(cat "$q/rps_flow_cnt")" = 0 ]
        paths="$paths $dev:${q##*/}:$idx"
        printf 'RPS_PROFILE_ORIGINAL dev=%s queue=%s ifindex=%s mask=1\n' "$dev" "${q##*/}" "$idx"
        n=$((n+1))
    done
    [ "$n" = 4 ]
done
changed=''
cleanup(){
    rc=$?
    trap - EXIT HUP INT TERM
    if check_boot; then
        for entry in $changed; do
            dev=${entry%%:*}; rest=${entry#*:}; q=${rest%%:*}; idx=${rest#*:}
            d=/sys/class/net/$dev
            if ! { [ "$(cat "$d/ifindex")" = "$idx" ] &&
                   printf '1\n' > "$d/queues/$q/rps_cpus" &&
                   [ "$(cat "$d/queues/$q/rps_cpus")" = 1 ]; }; then
                rc=1
            else
                printf 'RPS_PROFILE_RESTORE dev=%s queue=%s ifindex=%s mask=1\n' "$dev" "$q" "$idx"
            fi
        done
    else
        rc=1
    fi
    printf 'RPS_PROFILE_END rc=%s\n' "$rc"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' HUP INT TERM
for entry in $paths; do
    dev=${entry%%:*}; rest=${entry#*:}; q=${rest%%:*}; idx=${rest#*:}
    d=/sys/class/net/$dev
    [ "$(cat "$d/ifindex")" = "$idx" ]
    changed="$entry $changed"
    printf '%s\n' "$mask" > "$d/queues/$q/rps_cpus"
    [ "$(cat "$d/queues/$q/rps_cpus")" = "$mask" ]
    printf 'RPS_PROFILE_APPLIED dev=%s queue=%s ifindex=%s mask=%s\n' "$dev" "$q" "$idx" "$mask"
done
printf 'RPS_PROFILE_READY boot=%s mask=%s seconds=%s\n' "$boot" "$mask" "$seconds"
sleep "$seconds"
