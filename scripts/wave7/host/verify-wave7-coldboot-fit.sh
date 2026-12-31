#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Verify the actual diagnostic RAM FIT and its linked root/config, not
# a production NAND image or a staging-tree-only assertion.
set -euo pipefail
umask 077
fail() { printf 'Wave7 cold-boot FIT: %s\n' "$*" >&2; exit 1; }
[[ $# == 8 || $# == 9 ]] || fail 'usage: FIT RAM_BINARY RAM_DEBUG RAM_DTB OPENWRT_CONFIG BUILT_RAM_CONFIG STAGED_ROOT KERNEL_SOURCE [AP_MODULE_BUILD_DIRECTORY]'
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
firmware="$repo/scripts/wave7/stage-firmware.sh"
band=$("$firmware" selected-band "$config")
if [[ $# == 9 ]]; then
    module_build=$(realpath -e "$9")
    module=wireless_ath12k_coldboot_native
    rf_sha256=$("$firmware" selected-ap-rf-sha256 "$config")
    sha256sum "$module_build/.module.o.cmd" "$module_build/.firmware_helper.o.cmd" \
        "$module_build/$module.ko" "$root/lib/firmware/ath12k/IPQ5332/hw1.0/wave7-rf-v1.bin" \
        >> "$work/inputs.sha256"
    "$repo/scripts/wave7/host/check-native-wireless-kbuild.sh" "$module_build" "$module" 1 0 "$rf_sha256"
    "$repo/scripts/wave7/verify-native-coldboot-image.sh" "$config" "$ram_config" "$root" wave7-ap
    # The APK strip step preserves the linked module's identifying note.
    # Tie the command receipt to the very module in the archived RAM root.
    staged_module=("$root/lib/modules/"*/"$module.ko")
    module_build_id() {
        readelf -n "$1" | awk '/Build ID:/ { n++; id=$3 }
            END { if (n!=1 || id !~ /^[0-9a-f]+$/) exit 1; print id }'
    }
    build_id=$(module_build_id "$module_build/$module.ko") || fail 'missing linked AP module build ID'
    [[ $(module_build_id "${staged_module[0]}") == "$build_id" ]] || fail 'staged AP module differs from linked module'
    sha256sum "${staged_module[0]}" >> "$work/inputs.sha256"
else
    "$repo/scripts/wave7/verify-native-coldboot-image.sh" "$config" "$ram_config" "$root"
    "$firmware" verify-root "$root" "$band"
fi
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
