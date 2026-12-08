#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Exercise the real Device template, image metadata and sysupgrade-tar
# recipe against the real router-side tar validator.
set -euo pipefail
repo=$(git rev-parse --show-toplevel)
cd "$repo"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
# Payloads are opaque to the board identity check; use a real supplied
# known-good archive when available, otherwise minimal inert test data.
if (( $# == 1 )); then
    tar xOf "$1" sysupgrade-acer_wave7/kernel > "$work/kernel"
    tar xOf "$1" sysupgrade-acer_wave7/root > "$work/root"
elif (( $# == 0 )); then
    printf '\320\015\376\355' > "$work/kernel"
    printf 'hsqs' > "$work/root"
else
    exit 2
fi
# Import the actual generic parameter helpers without evaluating all the
# OpenWrt build-system prerequisites. Execute the real production macros.
sed -n '/^param_get = /p; /^param_get_default = /p' include/image.mk > "$work/params.mk"
cat > "$work/profile.mk" <<'MAKE'
empty:=
space:=$(empty) $(empty)
comma:=,
TOPDIR:=$(CURDIR)
export TOPDIR
include $(WORK)/params.mk
include include/image-commands.mk
include target/linux/qualcommbe/image/ipq53xx.mk
DEVICE_NAME:=$(PROFILE)
SUPPORTED_DEVICES:=$(subst _,$(comma),$(PROFILE))
$(eval $(call Device/$(PROFILE)))
TARGETID:=qualcommbe/ipq53xx
VERSION_DIST:=OpenWrt
VERSION_NUMBER:=SNAPSHOT
REVISION:=r-fixture
all: $(WORK)/$(PROFILE).bin
	@printf '%s\n' $(call metadata_json) > $(WORK)/$(PROFILE).json
	@printf '%s\n' '$(DEVICE_DTS)' '$(KERNEL)' '$(KERNEL_INITRAMFS)' > $(WORK)/$(PROFILE).recipe
$(WORK)/$(PROFILE).bin: $(WORK)/kernel $(WORK)/root
	$(call Build/sysupgrade-tar)
MAKE
# shellcheck source=/dev/null
# shellcheck disable=SC2034
RAMFS_COPY_BIN=
# shellcheck source=/dev/null
source target/linux/qualcommbe/base-files/lib/upgrade/platform.sh
for profile in acer_wave7 acer_wave7_native; do
    make --no-print-directory -f "$work/profile.mk" WORK="$work" PROFILE="$profile" all
    wave7_check_tar "$work/$profile.bin"
    cmp "$work/kernel" <(tar xOf "$work/$profile.bin" sysupgrade-acer_wave7/kernel)
    # The real recipe may pad squashfs to 1024-byte alignment.
    cmp -n "$(stat -c %s "$work/root")" "$work/root" <(tar xOf "$work/$profile.bin" sysupgrade-acer_wave7/root)
    jq -e '.version.board=="acer_wave7" and .version.target=="qualcommbe/ipq53xx" and .supported_devices==["acer,wave7"]' "$work/$profile.json" >/dev/null
done
# Both native RF selections must couple the firmware and DTB recipes;
# stock remains the original unprofiled 5 GHz hardware description.
rg -Fxq 'ipq5332-acer-wave7 ipq5332-acer-wave7-initramfs' "$work/acer_wave7.recipe"
for band in 5g 6g; do
    selection=
    [[ $band != 6g ]] || selection=y
    make --no-print-directory -f "$work/profile.mk" WORK="$work" PROFILE=acer_wave7_native CONFIG_WAVE7_NATIVE_RF_6GHZ="$selection" all
    recipe="$work/acer_wave7_native.recipe"
    rg -Fxq "ipq5332-acer-wave7-native-$band ipq5332-acer-wave7-native-$band-initramfs" "$recipe"
    test "$(rg -Fc "verify-wave7-firmware $band |" "$recipe")" = 2
    rg -Fq "verify-wave7-bootargs nand ipq5332-acer-wave7-native-$band |" "$recipe"
    rg -Fq "verify-wave7-bootargs ram ipq5332-acer-wave7-native-$band |" "$recipe"
done
# A profile name must never be accepted as the physical board name.
TOPDIR="$repo" sh scripts/sysupgrade-tar.sh --board acer_wave7_native --kernel "$work/kernel" --rootfs "$work/root" "$work/wrong.bin"
if wave7_check_tar "$work/wrong.bin"; then
    echo 'Profile name admitted as upgrade board' >&2
    exit 1
fi
echo WAVE7_UPGRADE_IDENTITY_PASS
