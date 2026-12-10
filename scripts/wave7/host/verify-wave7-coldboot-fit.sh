#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Verify the actual diagnostic RAM FIT and its linked root/config, not
# a production NAND image or a staging-tree-only assertion.
set -euo pipefail
umask 077
fail() { printf 'Wave7 cold-boot FIT: %s\n' "$*" >&2; exit 1; }
[[ $# == 8 ]] || fail 'usage: FIT RAM_BINARY RAM_DEBUG RAM_DTB OPENWRT_CONFIG BUILT_RAM_CONFIG STAGED_ROOT KERNEL_SOURCE'
fit=$(realpath -e "$1")
kernel=$(realpath -e "$2")
debug=$(realpath -e "$3")
dtb=$(realpath -e "$4")
config=$(realpath -e "$5")
ram_config=$(realpath -e "$6")
root=$(realpath -e "$7")
kernel_source=$(realpath -e "$8")
repo=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
sha256sum "$fit" "$kernel" "$debug" "$dtb" "$config" "$ram_config" > "$work/inputs.sha256"
"$repo/scripts/wave7/verify-native-coldboot-image.sh" "$config" "$ram_config" "$root"
band=$("$repo/scripts/wave7/stage-firmware.sh" selected-band "$config")
"$repo/scripts/wave7/stage-firmware.sh" verify-root "$root" "$band"
uv run --offline --no-project python -B "$repo/scripts/wave7/host/verify-wave7-native-rf.py" "$band" "$dtb"
# shellcheck source=wave7-fit.sh
source "$repo/scripts/wave7/host/wave7-fit.sh"
wave7_verify_fit coldboot "$fit" "$kernel" "$dtb" "$work" "$repo"
uv run --offline --no-project python -B "$repo/scripts/wave7/host/verify-wave7-initramfs.py" \
    "$kernel" "$debug" "$root" "$repo/target/linux/generic/image/initramfs-base-files.txt" \
    "$repo/target/linux/generic/other-files/init" "$work"
# /proc/config.gz will carry the same embedded bytes. Do not rely on
# the configuration used to compile the normal kernel module ABI.
"$kernel_source/scripts/extract-ikconfig" "$kernel" | cmp - "$ram_config" ||
    fail 'embedded RAM kernel config differs from actual build config'
sha256sum -c "$work/inputs.sha256"
echo WAVE7_COLDBOOT_FIT_PASS
