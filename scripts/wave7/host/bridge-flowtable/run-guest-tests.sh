#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -Eeuo pipefail
[[ $# == 3 ]] || { echo 'usage: run-guest-tests.sh BZIMAGE INITRAMFS NEW_OUTPUT' >&2; exit 2; }
kernel=$(realpath -e "$1")
initramfs=$(realpath -e "$2")
out=$(realpath -m "$3")
[[ -f $kernel && -f $initramfs && ! -e $out && ! -L $out ]]
command -v qemu-system-x86_64 >/dev/null
[[ -r /dev/kvm && -w /dev/kvm ]]
mkdir "$out"
sha256sum "$kernel" "$initramfs" > "$out/inputs.sha256"
# No disks, shared filesystem, network device, monitor or host port forwarding.
timeout 600 qemu-system-x86_64 -machine accel=kvm -cpu host -smp 2 -m 512 \
    -nodefaults -display none -serial stdio -monitor none -nic none -no-reboot \
    -kernel "$kernel" -initrd "$initramfs" \
    -append 'console=ttyS0 loglevel=5 rdinit=/init panic=1' 2>&1 | tee "$out/serial.log"
# Serial console uses CRLF. Require actual test witnesses, not only QEMU exit.
tr -d '\r' < "$out/serial.log" > "$out/result.log"
rg -qx 'BRIDGE_GUEST_CPU_ONLINE=0-1' "$out/result.log"
rg -q '^BRIDGE_FLOWTABLE_TEST_PASS mode=baseline cases=32$' "$out/result.log"
rg -q '^BRIDGE_FLOWTABLE_TEST_PASS mode=accelerated cases=32$' "$out/result.log"
for mode in baseline accelerated; do
    awk -v mode="$mode" '
        $1=="PASS" && $2==mode { if (seen[$3]++) exit 1; count++ }
        END { if (count!=32) exit 1 }
    ' "$out/result.log"
done
rg -qx 'BRIDGE_GUEST_TEST_PASS' "$out/result.log"
if rg -q 'BRIDGE_(GUEST_TEST|FLOWTABLE)_FAIL|Kernel panic|BUG:|WARNING: CPU:' "$out/result.log"; then exit 1; fi
echo BRIDGE_GUEST_RUN_PASS
