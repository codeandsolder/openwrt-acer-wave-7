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
echo 'WAVE7_NATIVE_WIRELESS_PROFILE_PASS'
