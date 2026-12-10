#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Structural fixtures: exercise actual admission and preinit dispatch,
# never arm the host watchdog or load the fixture module.
set -euo pipefail
repo=$(git rev-parse --show-toplevel)
base="$repo/target/linux/qualcommbe/ipq53xx/base-files"
# shellcheck source=../../../target/linux/qualcommbe/ipq53xx/base-files/lib/functions/wave7-native-radio.sh
source "$base/lib/functions/wave7-native-radio.sh"
boot_hook_add() { :; }
# shellcheck disable=SC1090
source <(sed '1{/^\. \/lib\/functions\/wave7-native-radio.sh$/d;}' "$base/lib/preinit/05_wave7_firstboot_watchdog")
# shellcheck source=../../../target/linux/qualcommbe/ipq53xx/base-files/lib/preinit/81_wave7_native_payload
source "$base/lib/preinit/81_wave7_native_payload"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
reject() {
    if "$@" > "$work/rejected" 2>&1; then
        printf 'unexpected acceptance: %s\n' "$*" >&2
        exit 1
    fi
}
marker="$work/root/etc/wave7/native-radio-policy"
root="$work/root"
mkdir -p "$(dirname "$marker")" "$work/sys/class/watchdog"
cmdline='root=mtd:ubi_rootfs root=/dev/ram0 rdinit=/init panic=0 wave7.coldboot=1 clk_ignore_unused ubi.no_autoattach=1'
printf '%s\n' 'wireless_ath12k_coldboot_native separate' > "$marker"
wave7_native_coldboot_intent "$marker" "$cmdline"
wave7_native_coldboot_valid "$marker" "$cmdline"
printf '%s\n' 'wireless_ath12k_coldboot_native  separate' > "$marker"
wave7_native_coldboot_intent "$marker" "$cmdline"
reject wave7_native_coldboot_valid "$marker" "$cmdline"
printf '%s\n' 'wireless_ath12k_coldboot_native separate' > "$marker"
for bad in "$cmdline root=/dev/ubiblock0_2" "$cmdline panic=10" \
    "$cmdline wave7.autoprobe=1" "$cmdline reboot=panic_w" "$cmdline wave7.defer_wifi=1" \
    "$cmdline wave7.coldboot=1" "$cmdline ubi.no_autoattach=0" \
    "${cmdline/wave7.coldboot=1/wave7.coldboot=0}" "${cmdline/wave7.coldboot=1/}"; do
    wave7_native_coldboot_intent "$marker" "$bad"
    reject wave7_native_coldboot_valid "$marker" "$bad"
done
# Exercise the real early dispatcher with only the physical side effects
# replaced. No shell is allowed to arm a timer in the test host.
events=()
# Assigned by the sourced actual preinit dispatcher.
wave7_coldboot_boot=none
wave7_native_boot_selected=0
wave7_firstboot_arm_autoprobe() { events+=(probe); }
wave7_firstboot_arm_recovery() { events+=(recovery); }
wave7_firstboot_defer_wifi_autoload() { events+=(defer); }
wave7_firstboot_arm_watchdog_for_policy "$marker" "$cmdline"
[[ $wave7_coldboot_boot == valid && $wave7_native_boot_selected == 1 && ${#events[@]} == 0 ]]
wave7_firstboot_arm_watchdog_for_policy "$marker" "$cmdline panic=10"
[[ $wave7_coldboot_boot == invalid && $wave7_native_boot_selected == 1 && ${#events[@]} == 0 ]]
reject wave7_firstboot_native_payload_gate "$marker" "$root/etc" 6.18.64 "$work/receipt"
printf '%s\n' 'wireless_ath12k_native separate' > "$marker"
wave7_firstboot_arm_watchdog_for_policy "$marker" "$cmdline"
[[ $wave7_coldboot_boot == invalid && ${#events[@]} == 0 ]]
wave7_firstboot_arm_watchdog_for_policy "$marker" 'root=/dev/ram0 wave7.autoprobe=1'
[[ $wave7_coldboot_boot == none && $wave7_native_boot_selected == 1 && "${events[*]}" == 'probe recovery' ]]
events=()
rm "$marker"
INITRAMFS=1 wave7_firstboot_arm_watchdog_for_policy "$marker" 'root=/dev/ram0'
[[ $wave7_coldboot_boot == none && $wave7_native_boot_selected == 0 && "${events[*]}" == 'defer probe recovery' ]]
printf '%s\n' 'wireless_ath12k_coldboot_native separate' > "$marker"

# Real filesystem admission: reserve one original attempt, independent
# of the requested output/receipt name. Denials do not consume it.
printf '0\n' > "$work/panic"
admit() {
    wave7_native_coldboot_admit "$marker" "$cmdline" "$work/sys" "$work/panic" \
        "$work/ready" "$work/hard-pid" "$work/mountinfo" "$work/attempt"
}
reject admit
touch "$work/ready"
printf '10\n' > "$work/panic"
reject admit
printf '0\n' > "$work/panic"
touch "$work/hard-pid"
reject admit
rm "$work/hard-pid"
ln -s "$work/nonexistent" "$work/sys/class/watchdog/watchdog0"
reject admit
rm "$work/sys/class/watchdog/watchdog0"
printf '%s\n' '12 1 0:4 / /sys rw,nosuid,nodev - sysfs sysfs rw' > "$work/mountinfo"
reject admit
printf '%s\n' '12 1 0:4 / /sys ro,nosuid,nodev - sysfs sysfs rw' > "$work/mountinfo"
reject admit
printf '%s\n' '12 1 0:4 / /sys ro,nosuid,nodev - sysfs sysfs ro' \
    '13 1 0:4 / /sys-alias rw,nosuid,nodev - sysfs sysfs ro' > "$work/mountinfo"
reject admit
printf '%s\n' '12 1 0:4 / /sys ro,nosuid,nodev - sysfs sysfs ro' \
    '13 12 0:5 / /sys/kernel/debug ro - debugfs debugfs ro' > "$work/mountinfo"
reject admit
printf '%s\n' '12 1 0:4 / /sys ro,nosuid,nodev - sysfs sysfs ro' \
    '13 12 0:5 / /sys/kernel/tracing ro - tracefs tracefs ro' > "$work/mountinfo"
reject admit
printf '%s\n' '12 1 0:4 / /sys ro,nosuid,nodev - sysfs sysfs ro' \
    '14 1 0:6 / /proc rw,nosuid,nodev - proc proc rw' > "$work/mountinfo"
[[ ! -e $work/attempt ]]
admit
[[ -d $work/attempt ]]
reject admit

# Use a real ARM64 ELF module metadata fixture; it is never loadable
# native-driver evidence. The production marker and guard remain strict.
moddir="$root/lib/modules/6.18.64"
mkdir -p "$moddir" "$root/etc/modules.d" "$root/etc/modules-boot.d" "$root/lib/firmware"
printf 'regdb fixture' > "$root/lib/firmware/regulatory.db"
printf 'signature fixture' > "$root/lib/firmware/regulatory.db.p7s"
for band in 5g 6g; do
    "$repo/scripts/wave7/stage-firmware.sh" manifest "$band" > "$root/etc/wave7/native-radio-firmware-$band.sha256"
done
for path in lib/functions/wave7-native-radio.sh lib/preinit/05_wave7_firstboot_watchdog \
    lib/preinit/81_wave7_native_payload etc/init.d/wave7-firstboot-failsafe; do
    mkdir -p "$root/$(dirname "$path")"
    cp "$base/$path" "$root/$path"
done
module() {
    printf '.section .modinfo,"a"\n.asciz "name=%s"\n.asciz "vermagic=%s"\n' "$1" "$2" |
        llvm-mc -triple=aarch64 -filetype=obj -o "$moddir/wireless_ath12k_coldboot_native.ko"
}
module wireless_ath12k_coldboot_native '6.18.64 SMP'
cat > "$work/profile" <<'CONFIG'
CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native_coldboot=y
CONFIG_TARGET_PROFILE="DEVICE_acer_wave7_native_coldboot"
CONFIG_TARGET_ROOTFS_INITRAMFS=y
CONFIG_TARGET_INITRAMFS_COMPRESSION_LZMA=y
CONFIG_EXTERNAL_CPIO=""
CONFIG_PACKAGE_kmod-wireless-redox-ath12k-coldboot=y
CONFIG_SIGNED_PACKAGES=y
CONFIG_SIGNATURE_CHECK=y
CONFIG_SIGN_EACH_PACKAGE=y
CONFIG_EXTERNAL_SCCACHE=y
CONFIG_EXTERNAL_SCCACHE_COMMAND="/usr/local/libexec/sccache-client"
CONFIG
cat > "$work/kernel" <<'CONFIG'
CONFIG_MODULES=y
CONFIG_RUST=y
CONFIG_IKCONFIG=y
CONFIG_IKCONFIG_PROC=y
CONFIG_PANIC_TIMEOUT=0
CONFIG_FRAME_WARN=2048
CONFIG_WERROR=y
CONFIG
guard="$repo/scripts/wave7/verify-native-coldboot-image.sh"
mkdir -p "$root/etc/sysctl.d" "$root/etc/rc.d"
reject "$guard" "$work/profile" "$work/kernel" "$root"
printf 'kernel.panic=3\n' > "$root/etc/sysctl.d/99-wave7-coldboot.conf"
reject "$guard" "$work/profile" "$work/kernel" "$root"
printf 'kernel.panic=0\n' > "$root/etc/sysctl.d/99-wave7-coldboot.conf"
reject "$guard" "$work/profile" "$work/kernel" "$root"
ln -s ../init.d/wave7-firstboot-failsafe "$root/etc/rc.d/S99wave7-firstboot-failsafe"
"$guard" "$work/profile" "$work/kernel" "$root"
reject "$repo/scripts/wave7/verify-native-radio-image.sh" "$root"
for bad in MODULE_UNLOAD WATCHDOG QCOM_WDT MAGIC_SYSRQ KEXEC KEXEC_FILE KEXEC_CORE CRASH_DUMP OF_DYNAMIC OF_OVERLAY DEBUG_FS; do
    cp "$work/kernel" "$work/bad-kernel"
    printf 'CONFIG_%s=y\n' "$bad" >> "$work/bad-kernel"
    reject "$guard" "$work/profile" "$work/bad-kernel" "$root"
done
for bad in TARGET_ROOTFS_SQUASHFS TARGET_ROOTFS_TARGZ TARGET_ROOTFS_INITRAMFS_SEPARATE \
    TARGET_MULTI_PROFILE IB PACKAGE_kmod-wireless-redox-ath12k PACKAGE_kmod-ath12k; do
    cp "$work/profile" "$work/bad-profile"
    printf 'CONFIG_%s=y\n' "$bad" >> "$work/bad-profile"
    reject "$guard" "$work/bad-profile" "$work/kernel" "$root"
done
module wireless_ath12k_coldboot_native '6.18.64 SMP mod_unload'
reject "$guard" "$work/profile" "$work/kernel" "$root"
module wireless_ath12k_coldboot_native '6.18.65 SMP'
reject "$guard" "$work/profile" "$work/kernel" "$root"
module wireless_ath12k_native '6.18.64 SMP'
reject "$guard" "$work/profile" "$work/kernel" "$root"
module wireless_ath12k_coldboot_native '6.18.64 SMP'
printf '%s\n' wireless_ath12k_coldboot_native > "$root/etc/modules.d/90-bad"
reject "$guard" "$work/profile" "$work/kernel" "$root"
rm "$root/etc/modules.d/90-bad"
"$guard" "$work/profile" "$work/kernel" "$root"
echo 'WAVE7_COLD_BOOT_POLICY_PASS'
