#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Only executed as PID 1 of the disposable test VM.
set -Eeuo pipefail
[[ $$ == 1 ]] || exit 2
export PATH=/usr/bin:/bin LC_ALL=C
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev
exec </dev/console >/dev/console 2>&1
mount -t tmpfs -o mode=755 tmpfs /run
finish() {
    rc=$?
    trap - EXIT
    if (( rc == 0 )); then echo BRIDGE_GUEST_TEST_PASS; else echo "BRIDGE_GUEST_TEST_FAIL rc=$rc"; fi
    # No disk is attached. QEMU -no-reboot exits on this guest-only reboot.
    sleep 1
    echo b > /proc/sysrq-trigger
}
trap finish EXIT
online=$(cat /sys/devices/system/cpu/online)
[[ $online == 0-1 ]]
echo "BRIDGE_GUEST_CPU_ONLINE=$online"
bash /wave7/test-netns.sh baseline /wave7/echo-peer all --split-cpus
bash /wave7/test-netns.sh accelerated /wave7/echo-peer all --split-cpus
