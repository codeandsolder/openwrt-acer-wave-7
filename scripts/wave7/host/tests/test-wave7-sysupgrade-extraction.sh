#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Exercise the exact image gate with an existing real stock Wave7 artifact.
set -euo pipefail
umask 077
[[ $# == 3 ]] || { echo 'usage: STOCK_SYSUPGRADE HOST_TOOLS SCRATCH' >&2; exit 2; }
source_image=$(realpath -e "$1")
tools=$(realpath -e "$2")
scratch=$(realpath -e "$3")
repo=$(cd -- "$(dirname -- "$0")/../../../.." && pwd)
extract="$repo/scripts/wave7/host/extract-wave7-sysupgrade.sh"
work=$(mktemp -d "$scratch/native-image-test.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
tar xOf "$source_image" sysupgrade-acer_wave7/kernel > "$work/fit"
tar xOf "$source_image" sysupgrade-acer_wave7/root > "$work/squashfs"
"$tools/fwtool" -i "$work/metadata" "$source_image"
# Use the actual known stock FIT payload as the reference for this
# extraction regression; production uses the independent Kbuild outputs.
fdtget -t bx "$work/fit" /images/kernel-1 data |
    sed -E 's/\b([0-9a-f])\b/0\1/g' | xxd -r -p |
    xz --format=lzma -dc > "$work/kernel"
fdtget -t bx "$work/fit" /images/fdt-1 data |
    sed -E 's/\b([0-9a-f])\b/0\1/g' | xxd -r -p > "$work/dtb"
jq '.supported_devices=["acer,wave7"]' "$work/metadata" > "$work/canonical"
pack() {
    local output=$1 fit=$2 metadata=$3 board=$4
    TOPDIR="$repo" sh "$repo/scripts/sysupgrade-tar.sh" --board "$board" \
        --kernel "$fit" --rootfs "$work/squashfs" "$output" > /dev/null
    "$tools/fwtool" -I "$metadata" "$output"
}
verify() {
    "$extract" "$1" "$tools" "$2" "$3" "$work/result"
}
reject() {
    local reason=$1
    shift
    if "$@" > "$work/rejected" 2>&1; then
        echo "Unexpected acceptance: $reason" >&2
        exit 1
    fi
    if ! rg -Fq "$reason" "$work/rejected"; then
        cat "$work/rejected" >&2
        echo "Wrong rejection: $reason" >&2
        exit 1
    fi
    [[ ! -e $work/result ]]
}
pack "$work/good.bin" "$work/fit" "$work/canonical" acer_wave7
verify "$work/good.bin" "$work/kernel" "$work/dtb"
[[ $(cat "$work/result/root/etc/openwrt_version") == "$(jq -r '.version.revision' "$work/canonical")" ]]
if "$repo/scripts/wave7/verify-native-radio-image.sh" "$work/result/root"; then
    echo 'Stock root passed native production gate' >&2
    exit 1
fi
rm -rf -- "$work/result"
pack "$work/wrong-board.bin" "$work/fit" "$work/canonical" acer_wave7_native
reject 'physical board archive identity' verify "$work/wrong-board.bin" "$work/kernel" "$work/dtb"
jq '.supported_devices=["acer,wave7","acer,wave7"]' "$work/canonical" > "$work/wrong-meta"
pack "$work/wrong-meta.bin" "$work/fit" "$work/wrong-meta" acer_wave7
reject 'board metadata' verify "$work/wrong-meta.bin" "$work/kernel" "$work/dtb"
cp --reflink=auto "$work/fit" "$work/bad-fit"
fdtput -t bx "$work/bad-fit" /images/kernel-1/hash-1 value 0 0 0 0
pack "$work/bad-fit.bin" "$work/bad-fit" "$work/canonical" acer_wave7
reject 'FIT CRC32' verify "$work/bad-fit.bin" "$work/kernel" "$work/dtb"
cp --reflink=auto "$work/kernel" "$work/wrong-kernel"
printf '\000' >> "$work/wrong-kernel"
reject 'FIT kernel differs' verify "$work/good.bin" "$work/wrong-kernel" "$work/dtb"
cp --reflink=auto "$work/dtb" "$work/wrong-dtb"
printf '\000' >> "$work/wrong-dtb"
reject 'FIT DTB differs' verify "$work/good.bin" "$work/kernel" "$work/wrong-dtb"
jq '.version.revision="not-the-built-root"' "$work/canonical" > "$work/wrong-revision"
pack "$work/wrong-revision.bin" "$work/fit" "$work/wrong-revision" acer_wave7
reject 'root revision differs' verify "$work/wrong-revision.bin" "$work/kernel" "$work/dtb"
echo WAVE7_REAL_SYSUPGRADE_EXTRACTION_REGRESSION_PASS
