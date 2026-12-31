#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# An older Kbuild can ignore a requested option. Check the actual Rust command.
set -eu
[ "$#" -eq 4 ] || [ "$#" -eq 5 ] || {
    echo "usage: $0 MODULE_DIRECTORY MODULE_NAME COLD_BOOT LIVE_UMAC_TEST [WAVE7_AP_RF_SHA256]" >&2
    exit 2
}
command_file=$1/.module.o.cmd
firmware_command=$1/.firmware_helper.o.cmd
module=$1/$2.ko
cold_boot=$3
live_test=$4
case "$cold_boot:$live_test" in
    0:0|1:0|1:1) ;;
    *) exit 2 ;;
esac
wave7_ap=0
expected_rf=${5-}
if [ "$#" -eq 5 ]; then
    if [ "$cold_boot:$live_test" != 1:0 ] || [ "${#expected_rf}" -ne 64 ]; then
        echo 'Wave7 AP Kbuild requires cold boot and an exact RF digest' >&2
        exit 2
    fi
    case "$expected_rf" in *[!0-9a-f]*) exit 2 ;; esac
    wave7_ap=1
    [ -s "$firmware_command" ] || { echo "Missing Wave7 AP Kbuild command: $firmware_command" >&2; exit 1; }
fi
[ -s "$command_file" ] || { echo "Missing native wireless Kbuild command: $command_file" >&2; exit 1; }

check_cfg() {
    cfg=$1
    expected=$2
    present=0
    if rg -q -- "(^|[[:space:]])--cfg=wireless_redox_${cfg}([[:space:]]|$)" "$command_file"; then
        present=1
    else
        [ "$?" -eq 1 ] || return 1
    fi
    [ "$present" -eq "$expected" ] || {
        echo "Native wireless Kbuild: wireless_redox_$cfg has value $present, expected $expected" >&2
        return 1
    }
}

check_cfg cold_boot "$cold_boot"
check_cfg live_umac_recovery "$live_test"
check_cfg live_umac_test "$live_test"
check_cfg powered_diagnostic 0
check_cfg powered_idle_trial 0
check_cfg powered_pas_trial 0
check_cfg composition_check 0
check_cfg wave7_ap "$wave7_ap"

rf_define=
if [ -f "$firmware_command" ]; then
    rf_define=$(awk '{ for (i=1; i<=NF; i++) if ($i ~ /^-DWIRELESS_REDOX_WAVE7_RF_SHA256(=|$)/) print $i }' \
        "$firmware_command")
fi
expected_define=${expected_rf:+-DWIRELESS_REDOX_WAVE7_RF_SHA256=$expected_rf}
[ "$rf_define" = "$expected_define" ] || {
    echo 'Wave7 AP firmware Kbuild digest differs from its profile' >&2
    exit 1
}

[ "$(modinfo -F name "$module")" = "$2" ] || {
    echo "Native wireless Kbuild: wrong linked module name in $module" >&2
    exit 1
}

[ "$(modinfo -F wave7_rf_sha256 "$module")" = "$expected_rf" ] || {
    echo 'Wave7 AP linked module RF digest differs from its profile' >&2
    exit 1
}
