#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Use actual private firmware and donor bytes in an isolated projection.
set -euo pipefail
[[ $# == 3 ]] || { echo "usage: $0 STOCK_VENDOR_TREE EXTERNAL_6G_DONOR SCRATCH" >&2; exit 2; }
source_tree=$(realpath -e "$1")
donor=$(realpath -e "$2")
scratch=$(realpath -e "$3")
repo=$(git rev-parse --show-toplevel)
work=$(mktemp -d "$scratch/native-firmware-stage.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
mkdir -p "$work/project/scripts/wave7"
cp -a "$repo/scripts/wave7/"{stage-firmware.sh,firmware.sha256,firmware-6ghz.sha256,diagnostic-firmware.sha256,diagnostic-firmware} "$work/project/scripts/wave7/"
project="$work/project"
tool="$project/scripts/wave7/stage-firmware.sh"
root="$project/files"
digest() {
    (cd "$root/lib/firmware/ath12k"; find . -type f -print0 | sort -z | xargs -0 sha256sum)
}
reject() {
    if "$@" > "$work/rejected" 2>&1; then
        echo 'Unexpected firmware staging acceptance' >&2
        exit 1
    fi
    digest | cmp -s - "$work/valid.sha256"
}
printf '%s\n' CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7=y > "$project/.config"
test "$("$tool" selected-band "$project/.config")" = 5g
"$tool" stage "$source_tree"
"$tool" verify-root "$root" 5g
digest > "$work/valid.sha256"
reject "$tool" stage "$source_tree" "$donor"
reject "$tool" verify-root "$root" 6g
printf '%s\n' CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native=y CONFIG_WAVE7_NATIVE_RF_6GHZ=y > "$project/.config"
test "$("$tool" selected-band "$project/.config")" = 6g
reject "$tool" stage "$source_tree"
"$tool" stage "$source_tree" "$donor"
"$tool" verify-root "$root" 6g
digest > "$work/valid.sha256"
reject "$tool" verify-root "$root" 5g
cp -a "$donor" "$work/bad-donor"
printf extra > "$work/bad-donor/extra"
reject "$tool" stage "$source_tree" "$work/bad-donor"
rm "$work/bad-donor/extra"
printf corrupt >> "$work/bad-donor/QCN6432/hw1.0/board.bin"
reject "$tool" stage "$source_tree" "$work/bad-donor"
rm "$work/bad-donor/QCN6432/hw1.0/board.bin"
ln -s "$donor/QCN6432/hw1.0/board.bin" "$work/bad-donor/QCN6432/hw1.0/board.bin"
reject "$tool" stage "$source_tree" "$work/bad-donor"
printf '%s\n' CONFIG_WAVE7_NATIVE_RF_5GHZ=y >> "$project/.config"
reject "$tool" stage "$source_tree" "$donor"
printf '%s\n' CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native=y CONFIG_WAVE7_NATIVE_RF_5GHZ=y > "$project/.config"
"$tool" stage "$source_tree"
"$tool" verify-root "$root" 5g
echo WAVE7_REAL_FIRMWARE_STAGE_PASS
