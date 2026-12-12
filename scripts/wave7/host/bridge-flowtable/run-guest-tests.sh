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
here=$(cd -- "$(dirname -- "$0")" && pwd)
# Do not accept a stale archive that reports the old case count or invents
# distinct but unintended case names.
expected=$(bash "$here/test-netns.sh" --list-cases)
printf '%s\n' "$expected" | LC_ALL=C sort > "$out/expected-cases.txt"
count=$(wc -l < "$out/expected-cases.txt")
[[ $count -gt 0 ]]
sha256sum "$kernel" "$initramfs" > "$out/inputs.sha256"
# No disks, shared filesystem, network device, monitor or host port forwarding.
timeout 600 qemu-system-x86_64 -machine accel=kvm -cpu host -smp 2 -m 512 \
    -nodefaults -display none -serial stdio -monitor none -nic none -no-reboot \
    -kernel "$kernel" -initrd "$initramfs" \
    -append 'console=ttyS0 loglevel=5 rdinit=/init panic=1' 2>&1 | tee "$out/serial.log"
# Serial console uses CRLF. Require actual test witnesses, not only QEMU exit.
tr -d '\r' < "$out/serial.log" > "$out/result.log"
rg -qx 'BRIDGE_GUEST_CPU_ONLINE=0-1' "$out/result.log"
for mode in baseline accelerated; do
    rg -qx "BRIDGE_FLOWTABLE_TEST_PASS mode=$mode cases=$count" "$out/result.log"
    awk -v mode="$mode" '$1=="PASS" && $2==mode && NF==3 { print $3 }' "$out/result.log" |
        LC_ALL=C sort > "$out/$mode-cases.txt"
    cmp "$out/expected-cases.txt" "$out/$mode-cases.txt"
done
rg -qx 'BRIDGE_GUEST_TEST_PASS' "$out/result.log"
if rg -q 'BRIDGE_(GUEST_TEST|FLOWTABLE)_FAIL|Kernel panic|BUG:|WARNING: CPU:' "$out/result.log"; then exit 1; fi
echo BRIDGE_GUEST_RUN_PASS
