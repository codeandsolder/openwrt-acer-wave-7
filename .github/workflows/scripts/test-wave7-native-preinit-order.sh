#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -eo pipefail
repo=$(git rev-parse --show-toplevel)
generic="$repo/package/base-files/files/lib"
board="$repo/target/linux/qualcommbe/ipq53xx/base-files/lib"
# Use actual hook runner, not copied ordering strings.
source "$generic/functions/preinit.sh"
for hook in preinit_main preinit_mount_root initramfs; do
    boot_hook_init "$hook"
done
# The board helper's absolute target source is supplied by the test.
source "$board/functions/wave7-native-radio.sh"
source <(sed '1{/^\. \/lib\/functions\/wave7-native-radio.sh$/d;}' "$board/preinit/05_wave7_firstboot_watchdog")
source "$generic/preinit/70_initramfs_test"
source "$generic/preinit/80_mount_root"
source "$board/preinit/81_wave7_native_payload"
source "$generic/preinit/82_config_generate"
source "$generic/preinit/99_10_run_init"
# Actual hook registration is tested using inert hardware/service
# boundary callbacks. The payload predicate itself is exercised with
# real filesystem/DT fixtures in test-wave7-native-radio-boot.sh.
events=()
wave7_firstboot_arm_watchdog() { events+=(watchdog); }
initramfs_test() { events+=(mode); }
do_mount_root() { events+=(mount-and-restore); }
wave7_firstboot_native_payload_before_services() { events+=(preflight); }
do_config_generate() { events+=(config); }
run_init() { events+=(init); }
(
    boot_run_hook preinit_main
    [[ "${events[*]}" == "watchdog mode mount-and-restore preflight config init" ]]
)
(
    boot_run_hook initramfs
    [[ "${events[*]}" == "preflight config" ]]
)
echo WAVE7_NATIVE_PREINIT_ORDER_PASS
