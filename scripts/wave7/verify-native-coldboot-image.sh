#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Only the explicit RAM-only diagnostic profile may use the coldboot module.
# Never permit this candidate to pass ordinary production image admission.
set -eu
[ "$#" -eq 3 ] || { echo "usage: $0 OPENWRT_CONFIG KERNEL_CONFIG IMAGE_ROOT" >&2; exit 2; }
config=$1
kernel=$2
root=$3
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
fail() { echo "Wave7 cold-boot image: $*" >&2; exit 1; }
for setting in CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native_coldboot=y \
    CONFIG_TARGET_PROFILE=\"DEVICE_acer_wave7_native_coldboot\" CONFIG_TARGET_ROOTFS_INITRAMFS=y \
    CONFIG_TARGET_INITRAMFS_COMPRESSION_LZMA=y CONFIG_EXTERNAL_CPIO=\"\" \
    CONFIG_PACKAGE_kmod-wireless-redox-ath12k-coldboot=y CONFIG_SIGNED_PACKAGES=y \
    CONFIG_SIGNATURE_CHECK=y CONFIG_SIGN_EACH_PACKAGE=y CONFIG_EXTERNAL_SCCACHE=y \
    CONFIG_EXTERNAL_SCCACHE_COMMAND=\"/usr/local/libexec/sccache-client\"; do
    rg -Fxq "$setting" "$config" || fail "missing $setting"
done
if rg -q '^CONFIG_(TARGET_(MULTI_PROFILE|PER_DEVICE_ROOTFS|ROOTFS_(SQUASHFS|INITRAMFS_SEPARATE|TARGZ|CPIOGZ|EXT4FS|EROFS|JFFS2)|qualcommbe_ipq53xx_DEVICE_acer_wave7(_native)?)|IB|PACKAGE_kmod-(wireless-redox-ath12k|wireless-redox-qualification|ath12k|ath|mac80211|cfg80211|qcom-qmi-helpers))=[ym]$' "$config"; then
    fail 'conflicting profile, persistent filesystem or wireless package'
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
echo 'Wave7 RAM-only diagnostic image policy verified'
