#!/bin/sh
# Private VDEV-channel trace armed before ath12k module registration. No
# change to radio setup, regulatory configuration, bootargs or global tracing.
set -eu
[ "$#" -eq 6 ] || exit 2
action=$1 boot=$2 rev=$3 builder=$4 kernel=$5 module_sha=$6
case "$boot" in *[!0-9a-f-]*|'') exit 2 ;; esac
[ "${#boot}" -eq 36 ]
[ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ]
root=/sys/kernel/tracing
inst="$root/instances/wave7_boot_wmi_$boot"
event=ath12k_mgmt/ath12k_wmi_vdev_channel
selector=ath12k_mgmt:ath12k_wmi_vdev_channel:mod:ath12k
cleanup(){
    echo 0 > "$inst/tracing_on" || return 1
    rmdir "$inst"
}
case "$action" in
    discard)
        [ ! -d "$inst" ] || cleanup
        exit 0 ;;
    arm|collect) ;;
    *) exit 2 ;;
esac
[ "$(cat /rom/etc/openwrt_version)" = "$rev" ]
[ "$(cat /etc/openwrt_version)" = "$rev" ]
[ "$(sed -n 's/^builder_commit=//p' /rom/etc/wave7-role-profile)" = "$builder" ]
[ "$(uname -r)" = "$kernel" ]
for base in /rom /; do
    got=$(sha256sum "$base/lib/modules/$kernel/ath12k.ko")
    [ "${got%% *}" = "$module_sha" ]
done
case "$action" in
    arm)
        preprobe(){
            [ ! -e /sys/module/ath12k ] && [ ! -e /tmp/wave7-autoprobe-attempted ]
        }
        preprobe || { echo BOOT_WMI_LATE_ARM; exit 1; }
        # The existing autoprobe watchdog normally mounts tracefs just
        # before modprobe. Mount that same filesystem early for this witness.
        if ! grep -q " $root tracefs " /proc/mounts; then
            mount -t tracefs tracefs "$root"
        fi
        preprobe || { echo BOOT_WMI_ARM_RACE; exit 1; }
        [ ! -e "$inst" ]
        mkdir "$inst"
        trap 'cleanup || :' EXIT
        trap 'exit 143' HUP INT TERM
        echo 0 > "$inst/tracing_on"
        echo mono > "$inst/trace_clock"
        echo 64 > "$inst/buffer_size_kb"
        echo "$selector" > "$inst/set_event"
        grep -Fxq "$selector" "$inst/set_event"
        echo 1 > "$inst/tracing_on"
        preprobe || { echo BOOT_WMI_ARM_RACE; exit 1; }
        [ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ]
        printf 'BOOT_WMI_ARMED boot=%s module=%s\n' "$boot" "$module_sha"
        trap - EXIT HUP INT TERM
        ;;
    collect)
        [ -d "$inst" ]
        finish(){
            rc=$?
            trap - EXIT HUP INT TERM
            cleanup || rc=1
            printf 'BOOT_WMI_END rc=%s\n' "$rc"
            exit "$rc"
        }
        trap finish EXIT
        trap 'exit 143' HUP INT TERM
        [ "$(cat "$inst/events/$event/enable")" = 1 ]
        echo 0 > "$inst/tracing_on"
        printf 'BOOT_WMI_READY boot=%s module=%s\n' "$boot" "$module_sha"
        cat "$inst/trace"
        for stats in "$inst"/per_cpu/cpu*/stats; do
            printf '%s\n' "$stats"
            cat "$stats"
        done
        [ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ]
        ;;
esac
