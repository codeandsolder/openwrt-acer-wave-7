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
    {
        printf '.section .modinfo,"a"\n.asciz "name=%s"\n.asciz "vermagic=%s"\n' "$1" "$2"
        if [[ $# == 3 ]]; then
            printf '.asciz "wave7_rf_sha256=%s"\n' "$3"
        fi
    } | llvm-mc -triple=aarch64 -filetype=obj -o "$moddir/wireless_ath12k_coldboot_native.ko"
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
CONFIG_REMOTEPROC=y
CONFIG_REMOTEPROC_SYSFS_LOCK=y
CONFIG_QCOM_Q6V5_MPD=y
CONFIG_QCOM_Q6V5_MPD_RETAINED=y
# CONFIG_REMOTEPROC_CDEV is not set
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
for bad in MODULE_UNLOAD WATCHDOG QCOM_WDT MAGIC_SYSRQ KEXEC KEXEC_FILE KEXEC_CORE CRASH_DUMP OF_DYNAMIC OF_OVERLAY DEBUG_FS REMOTEPROC_CDEV; do
    cp "$work/kernel" "$work/bad-kernel"
    printf 'CONFIG_%s=y\n' "$bad" >> "$work/bad-kernel"
    reject "$guard" "$work/profile" "$work/bad-kernel" "$root"
done
for needed in CONFIG_QCOM_Q6V5_MPD_RETAINED CONFIG_QCOM_Q6V5_MPD CONFIG_REMOTEPROC_CDEV CONFIG_REMOTEPROC_SYSFS_LOCK; do
    sed "/^$needed=/d; /^# $needed is not set$/d" "$work/kernel" > "$work/bad-kernel"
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

build_guard="$repo/scripts/wave7/host/check-native-wireless-kbuild.sh"
command_file="$moddir/.module.o.cmd"
printf 'savedcmd_module.o := rustc --cfg=wireless_redox_cold_boot module.rs\n' > "$command_file"
"$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 0
reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 1
printf 'savedcmd_module.o := rustc --cfg=wireless_redox_cold_boot --cfg=wireless_redox_live_umac_recovery --cfg=wireless_redox_live_umac_test module.rs\n' > "$command_file"
"$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 1
reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 0
reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 0 0
sed -i 's/ module.rs/ --cfg=wireless_redox_composition_check module.rs/' "$command_file"
reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 1

rf_pin=$(printf '%064x' 1)
wrong_pin=$(printf '%064x' 2)
cold_rust='savedcmd_module.o := rustc --cfg=wireless_redox_cold_boot'
firmware_command="$moddir/.firmware_helper.o.cmd"
printf '%s --cfg=wireless_redox_wave7_ap module.rs\n' "$cold_rust" > "$command_file"
printf 'savedcmd_firmware_helper.o := gcc -DWIRELESS_REDOX_WAVE7_RF_SHA256=%s firmware_helper.c\n' \
    "$rf_pin" > "$firmware_command"
module wireless_ath12k_coldboot_native '6.18.64 SMP' "$rf_pin"
"$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 0 "$rf_pin"
reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 0
reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 1 "$rf_pin"
reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 0 "$wrong_pin"
reject "$guard" "$work/profile" "$work/kernel" "$root"
module wireless_ath12k_coldboot_native '6.18.64 SMP' "$wrong_pin"
reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 0 "$rf_pin"
module wireless_ath12k_coldboot_native '6.18.64 SMP' "$rf_pin"
for other in live_umac_recovery live_umac_test powered_diagnostic powered_idle_trial powered_pas_trial composition_check; do
    printf '%s --cfg=wireless_redox_wave7_ap --cfg=wireless_redox_%s module.rs\n' "$cold_rust" "$other" > "$command_file"
    reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 0 "$rf_pin"
done
printf '%s --cfg=wireless_redox_wave7_ap module.rs\n' "$cold_rust" > "$command_file"
printf 'savedcmd_firmware_helper.o := gcc -DWIRELESS_REDOX_WAVE7_RF_SHA256=%s -DWIRELESS_REDOX_WAVE7_RF_SHA256=%s firmware_helper.c\n' \
    "$rf_pin" "$rf_pin" > "$firmware_command"
reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 0 "$rf_pin"
rm "$firmware_command"
reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 0 "$rf_pin"
printf '%s module.rs\n' "$cold_rust" > "$command_file"
reject "$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 0
module wireless_ath12k_coldboot_native '6.18.64 SMP'
"$build_guard" "$moddir" wireless_ath12k_coldboot_native 1 0
reject "$guard" "$work/profile" "$work/kernel" "$root" wave7-ap

# Exercise the packaged AP-only startup through the real startup function.
# Neither modprobe nor iw runs on the test host. The RF fixture has no
# factory or RF evidence and is deliberately unusable by the driver.
test_ap_startup() (
    local helper="$repo/package/kernel/wireless-redox/files/wave7-native-ap.sh"
    local sys="$work/ap-sys" platform="$work/ap-sys/bus/platform/devices" root="$work/ap-root"
    local marker="$work/ap-root/etc/wave7/native-radio-policy" trace="$work/ap-events"
    local firmware="$root/lib/firmware" manifest="$root/etc/wave7/native-radio-firmware-ap.sha256"
    local relative_rf=IPQ5332/hw1.0/wave7-rf-v1.bin mode=ready country=PL test_layout=integrated
    local rf="$firmware/ath12k/$relative_rf" pin cases check base_manifest="$root/etc/wave7/native-radio-firmware-5g.sha256"
    mkdir -p "$platform/ipq/of_node" "$platform/qcn/of_node" "$sys/class/ieee80211/phy0" \
        "$sys/class/ieee80211/phy1" "$sys/module/firmware_class/parameters" \
        "$root/etc/wave7" "$root/lib/functions" "$(dirname "$rf")"
    printf 'qcom,ipq5332-wifi\000' > "$platform/ipq/of_node/compatible"
    printf 'qcom,qcn6432-wifi\000' > "$platform/qcn/of_node/compatible"
    printf '\000\000\000\123' > "$platform/qcn/of_node/qcom,board_id"
    : > "$sys/module/firmware_class/parameters/path"
    printf 'firmware fixture' > "$firmware/ath12k/radio.bin"
    (cd "$firmware/ath12k" && sha256sum radio.bin) > "$base_manifest"
    ln -s "$platform/ipq" "$sys/class/ieee80211/phy0/device"
    ln -s "$platform/qcn" "$sys/class/ieee80211/phy1/device"
    printf 'phy0\n' > "$sys/class/ieee80211/phy0/name"
    printf 'phy1\n' > "$sys/class/ieee80211/phy1/name"
    printf '0\n' > "$sys/class/ieee80211/phy0/index"
    printf '1\n' > "$sys/class/ieee80211/phy1/index"
    printf '%s\n' 'wireless_ath12k_coldboot_native separate' > "$marker"
    cp "$helper" "$root/lib/functions/"
    write_rf() {
        local header=${1:-"W7RF\001\001\001\000$country\000\000"}
        { printf '%b' "$header"; dd if=/dev/zero bs=64 count=1 status=none; } > "$rf"
        pin=$(sha256sum "$rf")
        printf '%s  %s\n' "${pin%% *}" "$relative_rf" > "$manifest"
    }
    write_companion_rf() {
        local header=${1:-'W7RF\003\002\044\001PL\123\000W7\001\001'}
        {
            printf '%b' "$header"
            printf 'fixture-ART!'
            # Synthetic conducted/EIRP settings, source digest and antenna masks.
            printf '\170\005\000\000\320\007\000\000\050\000\000\000\000\000\000\000'
            printf '%032d' 1
            printf '\003\000\000\000\003\000\000\000'
        } > "$rf"
        pin=$(sha256sum "$rf")
        printf '%s  %s\n' "${pin%% *}" "$relative_rf" > "$manifest"
    }
    wave7_native_radio_preflight() {
        printf '%s\n' preflight >> "$trace"
        if [[ $test_layout == companion ]]; then guard_firmware >/dev/null; fi
    }
    wave7_native_coldboot_admit() { printf '%s\n' admit >> "$trace"; }
    wave7_native_radio_check() { printf '%s\n' ready >> "$trace"; }
    modprobe() { printf 'modprobe %s\n' "$*" >> "$trace"; }
    sleep() { test "$1" = 1; }
    timeout() { test "$1" = 3 && shift && "$@"; }
    iw() {
        printf '%s\n' "$*" >> "$trace"
        case "$*" in
            'reg set PL') [[ $mode != set-failed ]] ;;
            'reg get')
                if [[ $test_layout == companion ]]; then
                    printf 'global\ncountry PL: DFS-ETSI\nphy#0 (self-managed)\ncountry PL: DFS-ETSI\n'
                    if [[ $mode == wrong-country ]]; then
                        printf 'phy#1 (self-managed)\ncountry 00: DFS-UNSET\n'
                    else
                        printf 'phy#1 (self-managed)\ncountry PL: DFS-ETSI\n'
                    fi
                    return
                fi
                printf 'global\ncountry PL: DFS-ETSI\nphy#1 (self-managed)\ncountry PL: DFS-ETSI\n'
                case "$mode" in
                    unmanaged) printf 'phy#0\ncountry PL: DFS-ETSI\n' ;;
                    worldwide) printf 'phy#0 (self-managed)\ncountry 00: DFS-UNSET\n' ;;
                    global-only) : ;;
                    delayed)
                        if [[ $(grep -c '^reg get$' "$trace") -le 10 ]]; then
                            printf 'phy#0 (self-managed)\ncountry 00: DFS-UNSET\n'
                        else
                            printf 'phy#0 (self-managed)\ncountry PL: DFS-ETSI\n'
                        fi ;;
                    *) printf 'phy#0 (self-managed)\ncountry PL: DFS-ETSI\n' ;;
                esac ;;
            'phy phy0 info')
                if [[ $test_layout == companion ]]; then
                    printf 'Wiphy phy0\n\twiphy index: 0\n'
                    if [[ $mode == peer-ap ]]; then
                        printf '\tSupported interface modes:\n\t * AP\n'
                    fi
                    return
                fi
                printf 'Wiphy phy0\n\twiphy index: 0\n\tSupported interface modes:\n\t * AP\nBand 1:\n'
                case "$mode" in
                    blocked) printf '\t * 2412 MHz [1] (20.0 dBm) (no IR)\n' ;;
                    no20) printf '\t * 2412 MHz [1] (20.0 dBm) (no 20MHz)\n' ;;
                    *) printf '\t * 2412 MHz [1] (20.0 dBm)\n' ;;
                esac
                case "$mode" in
                    extra) printf '\t * 2417 MHz [2] (20.0 dBm)\n' ;;
                    *) printf '\t * 2417 MHz [2] (disabled)\n' ;;
                esac ;;
            'phy phy1 info')
                [[ $test_layout == companion ]] || return 1
                printf 'Wiphy phy1\n\twiphy index: 1\n\tSupported interface modes:\n'
                if [[ $mode == no-ap ]]; then printf '\t * monitor\n'; else printf '\t * AP\n'; fi
                printf 'Band 2:\n'
                case "$mode" in
                    companion-blocked) printf '\t * 5180 MHz [36] (20.0 dBm) (no IR)\n' ;;
                    companion-radar) printf '\t * 5180 MHz [36] (20.0 dBm) (radar detection)\n' ;;
                    companion-no20) printf '\t * 5180 MHz [36] (20.0 dBm) (no 20MHz)\n' ;;
                    companion-wrong-channel) printf '\t * 5180 MHz [40] (20.0 dBm)\n' ;;
                    *) printf '\t * 5180 MHz [36] (20.0 dBm)\n' ;;
                esac
                case "$mode" in
                    companion-extra) printf '\t * 5200 MHz [40] (20.0 dBm)\n' ;;
                    companion-extra-band) printf '\t * 2412 MHz [1] (20.0 dBm)\n' ;;
                    *) printf '\t * 5200 MHz [40] (disabled)\n' ;;
                esac ;;
            *) return 1 ;;
        esac
    }
    start() { wave7_native_radio_start "$marker" "$sys" "$root/etc" "$work/modprobe" "$work/ap-receipt"; }
    guard_firmware() { wave7_native_radio_firmware_guard "$marker" "$sys" "$firmware" 6.18.64; }
    local project="$work/ap-projection" tool="$work/ap-projection/scripts/wave7/stage-firmware.sh"
    mkdir -p "$(dirname "$tool")" "$project/package/kernel/wireless-redox/files"
    cp "$repo/scripts/wave7/"{stage-firmware,verify-native-radio-image,verify-native-coldboot-image}.sh "$(dirname "$tool")/"
    ln -s "$repo/target" "$project/target"
    mkdir -p "$project/scripts/wave7/host"
    cp "$repo/scripts/wave7/host/check-native-coldboot-kernel.sh" "$project/scripts/wave7/host/"
    cp "$helper" "$project/package/kernel/wireless-redox/files/"
    cp "$repo/package/kernel/wireless-redox/files/wave7-native-ap" \
        "$repo/package/kernel/wireless-redox/files/wave7-native-ap-config.uc" \
        "$project/package/kernel/wireless-redox/files/"
    cp "$base_manifest" "$project/scripts/wave7/firmware.sha256"
    cp "$base_manifest" "$project/scripts/wave7/firmware-6ghz.sha256"
    : > "$project/scripts/wave7/diagnostic-firmware.sha256"
    host_guard() {
        printf '%s\n' CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native_coldboot_ap=y \
            "CONFIG_WAVE7_NATIVE_RF_${1:-5}GHZ=y" "CONFIG_WAVE7_COLD_BOOT_AP_RF_SHA256=\"${pin%% *}\"" > "$project/.config"
        "$tool" verify-ap-root "$root" "$project/.config"
    }
    host_image_guard() (
        local image="$work/ap-image" moddir="$work/ap-image/lib/modules/6.18.64" selection=${1:-5}
        local stage_check="$project/scripts/wave7/verify-native-coldboot-image.sh"
        mkdir -p "$image/sbin" "$image/lib/wave7"
        cp -a "$work/root/." "$image/"
        cp -a "$root/lib/firmware/ath12k" "$image/lib/firmware/"
        cp "$helper" "$image/lib/functions/"
        cp "$repo/package/kernel/wireless-redox/files/wave7-native-ap" "$image/sbin/"
        cp "$repo/package/kernel/wireless-redox/files/wave7-native-ap-config.uc" "$image/lib/wave7/"
        cp "$manifest" "$image/etc/wave7/"
        for band in 5g 6g; do
            "$tool" manifest "$band" > "$image/etc/wave7/native-radio-firmware-$band.sha256"
        done
        sed -e 's/acer_wave7_native_coldboot/acer_wave7_native_coldboot_ap/g' \
            -e 's/kmod-wireless-redox-ath12k-coldboot=/kmod-wireless-redox-ath12k-coldboot-ap=/' \
            "$work/profile" > "$project/.config"
        printf '%s\n' "CONFIG_WAVE7_NATIVE_RF_${selection}GHZ=y" \
            "CONFIG_WAVE7_COLD_BOOT_AP_RF_SHA256=\"${pin%% *}\"" >> "$project/.config"
        module wireless_ath12k_coldboot_native '6.18.64 SMP' "${2:-${pin%% *}}"
        "$stage_check" "$project/.config" "$work/kernel" "$image" wave7-ap
    )
    guard_firmware
    start
    printf '%s\n' preflight admit 'modprobe wireless_ath12k_coldboot_native' ready | cmp -s - "$trace"
    : > "$trace"
    write_rf
    guard_firmware
    rm "$manifest"
    reject guard_firmware
    write_rf
    printf '%s\n' 'wireless_ath12k_native separate' > "$marker"
    reject guard_firmware
    printf '%s\n' 'wireless_ath12k_coldboot_native separate' > "$marker"
    mode=delayed
    : > "$trace"
    start
    {
        printf '%s\n' preflight admit 'modprobe wireless_ath12k_coldboot_native' ready 'reg set PL'
        for (( check = 0; check < 11; check++ )); do
            printf '%s\n' 'reg get' 'phy phy0 info'
        done
    } | cmp -s - "$trace"
    mode=ready
    for cases in 'W7RF\002\001\001\000PL\000\000' 'W7RF\002\002\001\000PL\000\000'; do
        : > "$trace"
        write_rf "$cases"
        guard_firmware
        host_guard
        start
        printf '%s\n' preflight admit 'modprobe wireless_ath12k_coldboot_native' ready \
            'reg set PL' 'reg get' 'phy phy0 info' | cmp -s - "$trace"
    done
    for cases in 'W7RF\002\000\001\000PL\000\000' 'W7RF\002\003\001\000PL\000\000' \
        'W7RF\002\001\002\000PL\000\000' 'W7RF\002\001\001\000DE\000\000' \
        'W7RF\002\001\001\001PL\000\000' 'W7RF\002\001\001\000PL\000\001'; do
        : > "$trace"
        write_rf "$cases"
        guard_firmware
        reject start
        printf '%s\n' preflight admit 'modprobe wireless_ath12k_coldboot_native' ready | cmp -s - "$trace"
    done
    write_rf
    for cases in unmanaged worldwide global-only blocked no20 extra; do
        mode=$cases
        : > "$trace"
        reject start
        [[ $(grep -c '^reg set PL$' "$trace") == 1 ]]
        [[ $(grep -c '^reg get$' "$trace") == 12 ]]
        [[ $(grep -c '^phy phy0 info$' "$trace") == 12 ]]
    done
    : > "$trace"
    mode=set-failed
    reject start
    [[ $(grep -c '^reg set PL$' "$trace") == 1 && $(wc -l < "$trace") == 5 ]]
    : > "$trace"
    printf 'torn' >> "$rf"
    reject start
    [[ $(wc -l < "$trace") == 4 ]]
    : > "$trace"
    country=pl
    write_rf
    reject start
    [[ $(wc -l < "$trace") == 4 ]]
    : > "$trace"
    dd if=/dev/zero of="$rf" bs=76 count=1 status=none
    pin=$(sha256sum "$rf")
    printf '%s  %s\n' "${pin%% *}" "$relative_rf" > "$manifest"
    guard_firmware
    reject start
    printf '%s\n' preflight admit 'modprobe wireless_ath12k_coldboot_native' ready | cmp -s - "$trace"
    : > "$trace"
    country=PL
    write_rf
    printf 'duplicate\n' >> "$manifest"
    reject start
    [[ $(wc -l < "$trace") == 4 ]]
    : > "$trace"
    write_rf
    mkdir "$sys/class/ieee80211/phy2"
    ln -s "$platform/ipq" "$sys/class/ieee80211/phy2/device"
    reject start
    [[ $(wc -l < "$trace") == 4 ]]
    rm -r "$sys/class/ieee80211/phy2"

    test_layout=companion
    mode=ready
    write_companion_rf
    guard_firmware
    host_guard
    host_image_guard
    reject host_guard 6
    reject host_image_guard 6
    reject host_image_guard 5 "$wrong_pin"
    : > "$trace"
    start
    printf '%s\n' preflight admit 'modprobe wireless_ath12k_coldboot_native' ready \
        'reg set PL' 'reg get' 'phy phy1 info' 'phy phy0 info' | cmp -s - "$trace"
    for cases in no-ap wrong-country companion-blocked companion-radar companion-no20 companion-wrong-channel \
        companion-extra companion-extra-band peer-ap; do
        mode=$cases
        : > "$trace"
        reject start
        [[ $(grep -c '^reg set PL$' "$trace") == 1 ]]
    done
    mode=ready
    for cases in 'W7RF\003\001\044\001PL\123\000W7\001\001' \
        'W7RF\003\002\045\001PL\123\000W7\001\001' \
        'W7RF\003\002\044\000PL\123\000W7\001\001' \
        'W7RF\003\002\044\001DE\123\000W7\001\001' \
        'W7RF\003\002\044\001PL\221\000W7\001\001' \
        'W7RF\003\002\044\001PL\123\000W7\001\000'; do
        write_companion_rf "$cases"
        reject host_guard
        : > "$trace"
        reject start
        [[ $(cat "$trace") == preflight ]]
    done
    write_rf 'W7RF\003\002\044\001PL\123\000'
    reject host_guard
    reject guard_firmware
    write_companion_rf
    cp "$base_manifest" "$root/etc/wave7/native-radio-firmware-6g.sha256"
    printf '\000\000\000\221' > "$platform/qcn/of_node/qcom,board_id"
    : > "$trace"
    reject start
    [[ $(cat "$trace") == preflight ]]
    printf '\000\000\000\123' > "$platform/qcn/of_node/qcom,board_id"
    mkdir "$sys/class/ieee80211/phy2"
    ln -s "$platform/qcn" "$sys/class/ieee80211/phy2/device"
    : > "$trace"
    reject start
    [[ $(wc -l < "$trace") == 4 ]]
)
test_ap_startup
echo 'WAVE7_COLD_BOOT_POLICY_PASS'
