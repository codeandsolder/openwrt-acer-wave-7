#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# A diagnostic kernel cannot provide the ordinary runtime removal or
# automatic watchdog/panic reboot mechanisms. Absence of these kernel
# mechanisms is NOT proof that the board's hardware watchdog is disarmed.
set -eu
[ "$#" = 1 ] && [ -f "$1" ] || exit 2
config=$1
for feature in MODULE_UNLOAD WATCHDOG QCOM_WDT MAGIC_SYSRQ KEXEC KEXEC_FILE KEXEC_CORE CRASH_DUMP OF_DYNAMIC OF_OVERLAY DEBUG_FS REMOTEPROC_CDEV; do
    if rg -q "^CONFIG_$feature=[ym]$" "$config"; then
        echo "Cold-boot diagnostic: enabled $feature" >&2
        exit 1
    else
        test "$?" -eq 1
    fi
done
for setting in CONFIG_MODULES=y CONFIG_RUST=y CONFIG_IKCONFIG=y CONFIG_IKCONFIG_PROC=y \
    CONFIG_PANIC_TIMEOUT=0 CONFIG_FRAME_WARN=2048 CONFIG_WERROR=y \
    CONFIG_REMOTEPROC=y CONFIG_REMOTEPROC_SYSFS_LOCK=y \
    CONFIG_QCOM_Q6V5_MPD=y CONFIG_QCOM_Q6V5_MPD_RETAINED=y \
    '# CONFIG_REMOTEPROC_CDEV is not set'; do
    rg -Fxq "$setting" "$config" || {
        echo "Cold-boot diagnostic: missing $setting" >&2
        exit 1
    }
done
