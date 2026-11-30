#!/bin/sh
# Wave7: pin each EDMA TX completion to its CPU-indexed producer queue.
# Only change the nonzero CPU queues; restore exact original masks.
set -eu
[ "$#" -eq 2 ]
boot=$1
[ "$2" = 335 ]
check_boot(){ [ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ]; }
check_boot
[ "$(id -u)" = 0 ]
[ "$(cat /sys/devices/system/cpu/online)" = 0-3 ]
[ -z "$(pidof irqbalance || :)" ]
[ -z "$(iw dev ap-mld0 station dump)" ]
for p in 0 1 2; do
    [ "$(cat /sys/class/remoteproc/remoteproc$p/state)" = running ]
done
plan=''
ids=''
for ring in 4 5 6 7 8 9 10 11 12 13 14 15; do
    irq=$(awk -v name="txcmpl_$ring" '$NF == name {sub(/:$/, "", $1); print $1}' /proc/interrupts)
    case "$irq" in ''|*[!0-9]*) exit 2 ;; esac
    case " $ids " in *" $irq "*) exit 2 ;; esac
    ids="$ids $irq"
    [ "$(cat "/proc/irq/$irq/smp_affinity_list")" = 0-3 ]
    [ "$(cat "/proc/irq/$irq/effective_affinity_list")" = 0 ]
    cpu=$(( (ring - 4) % 4 ))
    printf 'EDMA_TX_ORIGINAL ring=%s irq=%s configured=0-3 effective=0\n' "$ring" "$irq"
    if [ "$cpu" != 0 ]; then
        plan="$plan $irq:$ring:$cpu"
    fi
done
changed=''
cleanup(){
    rc=$?
    trap - EXIT HUP INT TERM
    if check_boot; then
        for entry in $changed; do
            irq=${entry%%:*}
            rest=${entry#*:}
            ring=${rest%%:*}
            if ! { printf '0\n' > "/proc/irq/$irq/smp_affinity_list" &&
                   printf '0-3\n' > "/proc/irq/$irq/smp_affinity_list" &&
                   [ "$(cat "/proc/irq/$irq/smp_affinity_list")" = 0-3 ] &&
                   [ "$(cat "/proc/irq/$irq/effective_affinity_list")" = 0 ]; }; then
                rc=1
            else
                printf 'EDMA_TX_RESTORE ring=%s irq=%s configured=0-3 effective=0\n' "$ring" "$irq"
            fi
        done
    else
        rc=1
    fi
    printf 'EDMA_TX_END rc=%s\n' "$rc"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' HUP INT TERM
for entry in $plan; do
    irq=${entry%%:*}
    rest=${entry#*:}
    ring=${rest%%:*}
    cpu=${entry##*:}
    changed="$entry $changed"
    printf '%s\n' "$cpu" > "/proc/irq/$irq/smp_affinity_list"
    [ "$(cat "/proc/irq/$irq/smp_affinity_list")" = "$cpu" ]
    [ "$(cat "/proc/irq/$irq/effective_affinity_list")" = "$cpu" ]
    printf 'EDMA_TX_APPLIED ring=%s irq=%s cpu=%s\n' "$ring" "$irq" "$cpu"
done
printf 'EDMA_TX_READY boot=%s seconds=335\n' "$boot"
sleep 335
