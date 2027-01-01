#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Only the explicit RAM-only diagnostic profile may use the coldboot module.
# Never permit this candidate to pass ordinary production image admission.
set -eu
[ "$#" -eq 3 ] || [ "$#" -eq 4 ] || {
    echo "usage: $0 OPENWRT_CONFIG KERNEL_CONFIG IMAGE_ROOT [wave7-ap]" >&2
    exit 2
}
config=$1
kernel=$2
root=$3
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
fail() { echo "Wave7 cold-boot image: $*" >&2; exit 1; }
mode=${4-}
case "$mode" in
    '') profile=acer_wave7_native_coldboot; package=wireless-redox-ath12k-coldboot
        incompatible_profile=acer_wave7_native_coldboot_ap; incompatible_package=wireless-redox-ath12k-coldboot-ap ;;
    wave7-ap) profile=acer_wave7_native_coldboot_ap; package=wireless-redox-ath12k-coldboot-ap
        incompatible_profile=acer_wave7_native_coldboot; incompatible_package=wireless-redox-ath12k-coldboot ;;
    *) exit 2 ;;
esac
for setting in "CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_$profile=y" \
    "CONFIG_TARGET_PROFILE=\"DEVICE_$profile\"" CONFIG_TARGET_ROOTFS_INITRAMFS=y \
    CONFIG_TARGET_INITRAMFS_COMPRESSION_LZMA=y CONFIG_EXTERNAL_CPIO=\"\" \
    "CONFIG_PACKAGE_kmod-$package=y" CONFIG_SIGNED_PACKAGES=y \
    CONFIG_SIGNATURE_CHECK=y CONFIG_SIGN_EACH_PACKAGE=y CONFIG_EXTERNAL_SCCACHE=y \
    CONFIG_EXTERNAL_SCCACHE_COMMAND=\"/usr/local/libexec/sccache-client\"; do
    rg -Fxq "$setting" "$config" || fail "missing $setting"
done
if rg -q '^CONFIG_(TARGET_(MULTI_PROFILE|PER_DEVICE_ROOTFS|ROOTFS_(SQUASHFS|INITRAMFS_SEPARATE|TARGZ|CPIOGZ|EXT4FS|EROFS|JFFS2)|qualcommbe_ipq53xx_DEVICE_acer_wave7(_native)?)|IB|PACKAGE_kmod-(wireless-redox-ath12k|wireless-redox-qualification|ath12k|ath|mac80211|cfg80211|qcom-qmi-helpers))=[ym]$' "$config"; then
    fail 'conflicting profile, persistent filesystem or wireless package'
else
    test "$?" -eq 1
fi
if rg -q "^CONFIG_(TARGET_qualcommbe_ipq53xx_DEVICE_$incompatible_profile|PACKAGE_kmod-$incompatible_package)=[ym]$" "$config"; then
    fail 'conflicting cold-boot profile or module package'
else
    test "$?" -eq 1
fi
"$here/host/check-native-coldboot-kernel.sh" "$kernel"
"$here/verify-native-radio-image.sh" "$root" coldboot
printf '%s\n' 'wireless_ath12k_coldboot_native separate' | cmp -s - "$root/etc/wave7/native-radio-policy" ||
    fail 'noncanonical diagnostic marker'
panic_policy="$root/etc/sysctl.d/99-wave7-coldboot.conf"
[ -f "$panic_policy" ] && [ ! -L "$panic_policy" ] &&
    printf '%s\n' 'kernel.panic=0' | cmp -s - "$panic_policy" ||
    fail 'missing or incorrect diagnostic panic policy'
[ -L "$root/etc/rc.d/S99wave7-firstboot-failsafe" ] &&
    [ "$(readlink "$root/etc/rc.d/S99wave7-firstboot-failsafe")" = ../init.d/wave7-firstboot-failsafe ] ||
    fail 'late diagnostic boot policy is not enabled'
set -- "$root/lib/modules/"*/wireless_ath12k_coldboot_native.ko
[ "$#" -eq 1 ] && [ "$(modinfo -F name "$1")" = wireless_ath12k_coldboot_native ] ||
    fail 'incorrect diagnostic module identity'
vermagic=$(modinfo -F vermagic "$1") || fail 'missing diagnostic vermagic'
release=${1%/*}
release=${release##*/}
case "$vermagic" in
    "$release "*) ;;
    *) fail 'diagnostic module release mismatch' ;;
esac
case " $vermagic " in
    *" mod_unload "*) fail 'diagnostic module is unloadable' ;;
esac
actual_rf_sha256=$(modinfo -F wave7_rf_sha256 "$1") || fail 'cannot read module RF metadata'
ap_manifest="$root/etc/wave7/native-radio-firmware-ap.sha256"
ap_helper="$root/lib/functions/wave7-native-ap.sh"
ap_command="$root/sbin/wave7-native-ap"
ap_renderer="$root/lib/wave7/wave7-native-ap-config.uc"
ap_source="$here/../../package/kernel/wireless-redox/files"
if [ "$mode" = wave7-ap ]; then
    if rg -Fxq 'CONFIG_WAVE7_COLD_BOOT_LIVE_UMAC_TEST=y' "$config"; then
        fail 'integrated AP and live UMAC modes are mutually exclusive'
    else
        test "$?" -eq 1
    fi
    expected_rf_sha256=$("$here/stage-firmware.sh" selected-ap-rf-sha256 "$config")
    [ "$actual_rf_sha256" = "$expected_rf_sha256" ] || fail 'linked AP module RF digest differs from its profile'
    "$here/stage-firmware.sh" verify-ap-root "$root" "$config"
    [ -f "$ap_manifest" ] && [ ! -L "$ap_manifest" ] || fail 'missing exact AP RF file pin'
    "$here/stage-firmware.sh" ap-manifest "$config" | cmp -s - "$ap_manifest" ||
        fail 'AP RF file pin differs from its profile'
    for path in "$ap_helper" "$ap_command" "$ap_renderer"; do
        if ! { [ -f "$path" ] && [ ! -L "$path" ] && cmp -s "$path" "$ap_source/${path##*/}"; }; then
            fail "AP helper differs from its package source: ${path##*/}"
        fi
    done
    [ -x "$ap_command" ] || fail 'AP operator command is not executable'
    echo 'Wave7 RAM-only integrated AP diagnostic image policy verified'
else
    [ -z "$actual_rf_sha256" ] || fail 'integrated AP module in ordinary cold boot'
    rf_file="$root/lib/firmware/ath12k/IPQ5332/hw1.0/wave7-rf-v1.bin"
    for path in "$rf_file" "$ap_manifest" "$ap_helper" "$ap_command" "$ap_renderer"; do
        [ ! -e "$path" ] && [ ! -L "$path" ] || fail 'integrated AP payload in ordinary cold boot'
    done
    echo 'Wave7 RAM-only diagnostic image policy verified'
fi
