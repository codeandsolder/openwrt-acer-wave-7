#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Requires the generated OpenWrt package metadata and scripts/config/conf
# from make defconfig. Write all three alternate configs outside the tree.
set -euo pipefail
source "$(dirname "$(realpath "$0")")/require-no-match.sh"
if (( $# != 1 )); then
    echo "usage: $0 SCRATCH_DIR" >&2
    exit 2
fi
cd "$(git rev-parse --show-toplevel)"
scratch=$(realpath "$1")
work=$(mktemp -d "$scratch/native-wireless-profile.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
base=scripts/wave7/acer-wave7.config
fragment=scripts/wave7/native-wireless-qualification.config
conf=scripts/config/conf
test -x "$conf"
test -s tmp/.config-package.in
cat "$base" "$fragment" > "$work/native.input"
"$conf" --defconfig "$work/native.input" -w "$work/native.config" Config.in
grep -Fxq 'CONFIG_RUST_TOOLCHAIN_PREBUILT=y' "$work/native.config"
grep -Fxq 'CONFIG_KERNEL_RUST=y' "$work/native.config"
grep -Fxq 'CONFIG_BUILD_BINDGEN=y' "$work/native.config"
grep -Fxq 'CONFIG_PACKAGE_kmod-wireless-redox-qualification=m' "$work/native.config"
# The actual hostapd Makefile gates AC/AX/BE on hidden selections made
# by driver packages. Retain them even when the C stack is entirely absent.
for feature in 11AC 11AX 11BE; do
    grep -Fxq "CONFIG_DRIVER_${feature}_SUPPORT=y" "$work/native.config"
done
for pkg in iw wifi-scripts wireless-regdb wpad-basic-mbedtls hostapd-common \
    ucode-mod-nl80211 ucode-mod-rtnl ucode-mod-ubus kmod-qrtr \
    kmod-qrtr-smd kmod-qrtr-mhi kmod-mhi-bus; do
    grep -Fxq "CONFIG_PACKAGE_$pkg=y" "$work/native.config"
done
grep -Fxq 'CONFIG_WIFI_SCRIPTS_UCODE=y' "$work/native.config"
require_no_match -Eq '^CONFIG_PACKAGE_kmod-qcom-qmi-helpers=[ym]' "$work/native.config"

require_no_match -Eq '^CONFIG_PACKAGE_kmod-(ath12k|ath|mac80211|cfg80211)=[ym]' "$work/native.config"
"$conf" --defconfig "$base" -w "$work/stock.config" Config.in
grep -Fxq 'CONFIG_PACKAGE_kmod-ath12k=y' "$work/stock.config"
grep -Fxq 'CONFIG_PACKAGE_kmod-cfg80211=y' "$work/stock.config"
grep -Fxq 'CONFIG_PACKAGE_kmod-mac80211=y' "$work/stock.config"
for feature in 11AC 11AX 11BE; do
    grep -Fxq "CONFIG_DRIVER_${feature}_SUPPORT=y" "$work/stock.config"
done
require_no_match -Eq '^CONFIG_PACKAGE_kmod-wireless-redox-qualification=[ym]' "$work/stock.config"
# Explicitly requesting the native package in the legacy image must fail
# to select it even when the Rust toolchain has been enabled.
cat "$base" > "$work/conflict.input"
printf '%s\n' CONFIG_RUST_TOOLCHAINOPTS=y CONFIG_RUST_TOOLCHAIN_PREBUILT=y \
    CONFIG_KERNEL_RUST=y CONFIG_PACKAGE_kmod-cfg80211=y \
    CONFIG_PACKAGE_kmod-wireless-redox-qualification=m >> "$work/conflict.input"
"$conf" --defconfig "$work/conflict.input" -w "$work/conflict.config" Config.in
grep -Fxq 'CONFIG_PACKAGE_kmod-cfg80211=y' "$work/conflict.config"
require_no_match -Eq '^CONFIG_PACKAGE_kmod-wireless-redox-qualification=[ym]' "$work/conflict.config"
# Production is a different image profile, not a package overlay of stock.
cat "$base" scripts/wave7/native-wireless-production.config > "$work/production.input"
"$conf" --defconfig "$work/production.input" -w "$work/production.config" Config.in
grep -Fxq 'CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native=y' "$work/production.config"
grep -Fxq 'CONFIG_TARGET_PROFILE="DEVICE_acer_wave7_native"' "$work/production.config"
rf=scripts/wave7/stage-firmware.sh
test "$("$rf" selected-band "$work/production.config")" = 5g
sed 's/^CONFIG_WAVE7_NATIVE_RF_5GHZ=y$/CONFIG_WAVE7_NATIVE_RF_6GHZ=y/' "$work/production.input" > "$work/production-6g.input"
"$conf" --defconfig "$work/production-6g.input" -w "$work/production-6g.config" Config.in
test "$("$rf" selected-band "$work/production-6g.config")" = 6g
grep -Fxq 'CONFIG_PACKAGE_kmod-wireless-redox-ath12k=y' "$work/production-6g.config"
cat "$base" > "$work/stock-6g.input"
printf '%s
' CONFIG_WAVE7_NATIVE_RF_6GHZ=y >> "$work/stock-6g.input"
"$conf" --defconfig "$work/stock-6g.input" -w "$work/stock-6g.config" Config.in
test "$("$rf" selected-band "$work/stock-6g.config")" = 5g
for feature in TARGET_ROOTFS_SQUASHFS TARGET_ROOTFS_INITRAMFS TARGET_INITRAMFS_COMPRESSION_LZMA; do
    rg -Fxq "CONFIG_$feature=y" "$work/production.config"
done
rg -Fxq 'CONFIG_EXTERNAL_CPIO=""' "$work/production.config"
require_no_match -Eq '^CONFIG_TARGET_(PER_DEVICE_ROOTFS|ROOTFS_INITRAMFS_SEPARATE)=y' "$work/production.config"
grep -Fxq 'CONFIG_KERNEL_RUST=y' "$work/production.config"
grep -Fxq 'CONFIG_BUILD_BINDGEN=y' "$work/production.config"
grep -Fxq 'CONFIG_RUST_TOOLCHAIN_PREBUILT=y' "$work/production.config"
grep -Fxq 'CONFIG_PACKAGE_kmod-wireless-redox-ath12k=y' "$work/production.config"
grep -Fxq 'CONFIG_PACKAGE_kmod-crypto-cmac=y' "$work/production.config"
grep -Fxq 'CONFIG_PACKAGE_wireless-dfs-store=y' "$work/production.config"
grep -Fxq 'CONFIG_PACKAGE_wireless-dfs-store=y' "$work/production-6g.config"
for profile in production production-6g; do
    grep -Fxq 'CONFIG_BUSYBOX_DEFAULT_STAT=y' "$work/$profile.config"
    grep -Fxq 'CONFIG_BUSYBOX_DEFAULT_FEATURE_STAT_FORMAT=y' "$work/$profile.config"
done
for profile in stock native conflict; do
    require_no_match -Eq '^CONFIG_PACKAGE_wireless-dfs-store=[ym]' "$work/$profile.config"
done
require_no_match -Eq '^CONFIG_TARGET_(MULTI_PROFILE|qualcommbe_ipq53xx_DEVICE_acer_wave7)=y' "$work/production.config"
require_no_match -Eq '^CONFIG_PACKAGE_kmod-(ath12k|ath|mac80211|cfg80211|qcom-qmi-helpers|wireless-redox-qualification)=[ym]' "$work/production.config"
for feature in 11AC 11AX 11BE; do
    grep -Fxq "CONFIG_DRIVER_${feature}_SUPPORT=y" "$work/production.config"
done
for pkg in iw wifi-scripts wireless-regdb wpad-basic-mbedtls hostapd-common \
    ucode-mod-nl80211 ucode-mod-rtnl ucode-mod-ubus kmod-qrtr \
    kmod-qrtr-smd kmod-qrtr-mhi kmod-mhi-bus; do
    grep -Fxq "CONFIG_PACKAGE_$pkg=y" "$work/production.config"
done
grep -Fxq 'CONFIG_WIFI_SCRIPTS_UCODE=y' "$work/production.config"
for profile in stock native conflict; do
    require_no_match -Eq '^CONFIG_PACKAGE_kmod-wireless-redox-ath12k=[ym]' "$work/$profile.config"
done
# Explicitly request the production driver while retaining the legacy stack.
printf '%s\n' CONFIG_PACKAGE_kmod-wireless-redox-ath12k=y >> "$work/conflict.input"
"$conf" --defconfig "$work/conflict.input" -w "$work/production-conflict.config" Config.in
grep -Fxq 'CONFIG_PACKAGE_kmod-cfg80211=y' "$work/production-conflict.config"
require_no_match -Eq '^CONFIG_PACKAGE_kmod-wireless-redox-ath12k=[ym]' "$work/production-conflict.config"
# A production package may not be manually installed into a stock profile,
# even if the C wireless family was explicitly deselected.
cat "$base" "$fragment" > "$work/stock-native.input"
printf '%s\n' '# CONFIG_PACKAGE_kmod-wireless-redox-qualification is not set' \
    CONFIG_PACKAGE_kmod-wireless-redox-ath12k=y >> "$work/stock-native.input"
"$conf" --defconfig "$work/stock-native.input" -w "$work/stock-native.config" Config.in
grep -Fxq 'CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7=y' "$work/stock-native.config"
require_no_match -Eq '^CONFIG_PACKAGE_kmod-wireless-redox-ath12k=[ym]' "$work/stock-native.config"
# The production profile cannot select the diagnostic even as an APK-only
# build. Verify both tristate requests against the real generated Kconfig.
for selection in m y; do
    cp "$work/production.input" "$work/dual.input"
    printf 'CONFIG_PACKAGE_kmod-wireless-redox-qualification=%s\n' "$selection" >> "$work/dual.input"
    "$conf" --defconfig "$work/dual.input" -w "$work/dual.config" Config.in
    grep -Fxq 'CONFIG_PACKAGE_kmod-wireless-redox-ath12k=y' "$work/dual.config"
    require_no_match -Eq '^CONFIG_PACKAGE_kmod-wireless-redox-qualification=[ym]' "$work/dual.config"
done
# Verify actual OpenWrt package metadata selects the native-only kernel
# feature. The real kernel's olddefconfig must resolve its providers.
for profile in production production-6g stock native; do
    scripts/package-metadata.pl kconfig tmp/.packageinfo "$work/$profile.config" 6.18 > "$work/$profile.kernel"
    case "$profile" in
        production|production-6g)
            grep -Fxq 'CONFIG_WIRELESS_REDOX_REGDB_VERIFY=y' "$work/$profile.kernel"
            grep -Fxq 'CONFIG_FILE_LOCKING=y' "$work/$profile.kernel" ;;
        *) require_no_match -Eq '^CONFIG_WIRELESS_REDOX_REGDB_VERIFY=[ym]$' "$work/$profile.kernel" ;;
    esac
done
# Cold boot is an independent RAM-only profile. The production/stock
# profiles cannot select its module, and the diagnostic cannot select
# either normal driver or registration-only diagnostic.
cat "$base" scripts/wave7/native-wireless-coldboot.config > "$work/coldboot.input"
for band in 5g 6g; do
    if [[ $band == 6g ]]; then
        sed -i 's/^CONFIG_WAVE7_NATIVE_RF_5GHZ=y$/CONFIG_WAVE7_NATIVE_RF_6GHZ=y/' "$work/coldboot.input"
    fi
    "$conf" --defconfig "$work/coldboot.input" -w "$work/coldboot-$band.config" Config.in
    cfg="$work/coldboot-$band.config"
    rg -Fxq 'CONFIG_TARGET_PROFILE="DEVICE_acer_wave7_native_coldboot"' "$cfg"
    rg -Fxq 'CONFIG_PACKAGE_kmod-wireless-redox-ath12k-coldboot=y' "$cfg"
    rg -Fxq 'CONFIG_TARGET_ROOTFS_INITRAMFS=y' "$cfg"
    rg -Fxq 'CONFIG_TARGET_INITRAMFS_COMPRESSION_LZMA=y' "$cfg"
    rg -Fxq 'CONFIG_PACKAGE_wireless-dfs-store=y' "$cfg"
    require_no_match -Eq '^CONFIG_(TARGET_(MULTI_PROFILE|PER_DEVICE_ROOTFS|ROOTFS_(SQUASHFS|INITRAMFS_SEPARATE|TARGZ|CPIOGZ|EXT4FS|EROFS|JFFS2))|PACKAGE_kmod-(wireless-redox-ath12k|wireless-redox-qualification|ath12k|ath|mac80211|cfg80211))=[ym]$' "$cfg"
    test "$("$rf" selected-band "$cfg")" = "$band"
    for selection in m y; do
        cp "$work/coldboot.input" "$work/coldboot-conflict.input"
        printf 'CONFIG_PACKAGE_kmod-wireless-redox-ath12k=%s\nCONFIG_PACKAGE_kmod-wireless-redox-qualification=%s\n' \
            "$selection" "$selection" >> "$work/coldboot-conflict.input"
        "$conf" --defconfig "$work/coldboot-conflict.input" -w "$work/coldboot-conflict.config" Config.in
        rg -Fxq 'CONFIG_PACKAGE_kmod-wireless-redox-ath12k-coldboot=y' "$work/coldboot-conflict.config"
        require_no_match -Eq '^CONFIG_PACKAGE_kmod-wireless-redox-(ath12k|qualification)=[ym]$' "$work/coldboot-conflict.config"
    done
    scripts/package-metadata.pl kconfig tmp/.packageinfo "$cfg" 6.18 > "$work/coldboot-$band.kernel"
    rg -Fxq 'CONFIG_WIRELESS_REDOX_REGDB_VERIFY=y' "$work/coldboot-$band.kernel"
    rg -Fxq 'CONFIG_FILE_LOCKING=y' "$work/coldboot-$band.kernel"
done
for profile in production stock native; do
    cp "$work/$profile.config" "$work/coldboot-forbidden.input"
    printf 'CONFIG_PACKAGE_kmod-wireless-redox-ath12k-coldboot=y\n' >> "$work/coldboot-forbidden.input"
    "$conf" --defconfig "$work/coldboot-forbidden.input" -w "$work/coldboot-forbidden.config" Config.in
    require_no_match -Eq '^CONFIG_PACKAGE_kmod-wireless-redox-ath12k-coldboot=[ym]$' "$work/coldboot-forbidden.config"
done
echo 'WAVE7_NATIVE_WIRELESS_PROFILE_PASS'
