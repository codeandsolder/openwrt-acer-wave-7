#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Extract and attest the actual NAND sysupgrade image, not its staging root.
# Uses the same physical-board tar contract as the target upgrader.
set -euo pipefail
umask 077
fail() { printf 'Wave7 sysupgrade: %s\n' "$*" >&2; exit 1; }
[[ $# == 5 ]] || fail 'usage: IMAGE HOST_TOOLS NORMAL_KERNEL_BINARY NORMAL_DTB NEW_OUTPUT_DIR'
image=$(realpath -e "$1")
tools=$(realpath -e "$2")
kernel=$(realpath -e "$3")
dtb=$(realpath -e "$4")
out=$(realpath -m "$5")
repo=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
for file in "$image" "$kernel" "$dtb"; do
    [[ -f $file && -s $file ]] || fail "missing input: $file"
done
for tool in fwtool unsquashfs4; do
    [[ -x $tools/$tool ]] || fail "missing OpenWrt host tool: $tool"
done
# Both sizes must fit the board's known physical UBI envelope. The live
# upgrader additionally checks the actual slot's reserved LEB capacities.
[[ ! -e $out && ! -L $out ]] || fail 'output must not exist'
mkdir -- "$out"
complete=0
cleanup() { if (( ! complete )); then rm -rf -- "$out"; fi; }
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
sha256sum "$image" "$kernel" "$dtb" > "$out/inputs.sha256"
sh -c 'RAMFS_COPY_BIN=; . "$1"; wave7_check_tar "$2"' sh \
    "$repo/target/linux/qualcommbe/base-files/lib/upgrade/platform.sh" "$image" ||
    fail 'physical board archive identity'
# The target's exact inventory check also rejects duplicates. In addition
# reject non-regular payloads before streaming them into local files.
tar tvf "$image" > "$out/tar.list"
awk 'NR==1 {if (substr($0,1,1)!="d") exit 1; next}
     {if (substr($0,1,1)!="-") exit 1}
     END {if (NR!=4) exit 1}' "$out/tar.list" || fail 'unexpected archive member type'
tar xOf "$image" sysupgrade-acer_wave7/kernel > "$out/kernel.itb"
tar xOf "$image" sysupgrade-acer_wave7/root > "$out/root.squashfs"
kernel_bytes=$(stat -c %s "$out/kernel.itb")
root_bytes=$(stat -c %s "$out/root.squashfs")
(( kernel_bytes > 0 && kernel_bytes < 71434240 && root_bytes > 0 && root_bytes <= 29204480 )) ||
    fail 'image exceeds physical UBI envelope'
"$tools/fwtool" -i "$out/metadata.json" "$image"
revision=$(jq -er '
    select(.version.board=="acer_wave7" and
           .version.target=="qualcommbe/ipq53xx" and
           .supported_devices==["acer,wave7"]) |
    .version.revision | select(type=="string" and length>0)
' "$out/metadata.json") || fail 'board metadata'

# shellcheck source=scripts/wave7/host/wave7-fit.sh
source "$repo/scripts/wave7/host/wave7-fit.sh"
wave7_verify_fit nand "$out/kernel.itb" "$kernel" "$dtb" "$out" "$repo"
"$tools/unsquashfs4" -ll "$out/root.squashfs" > "$out/root.list"
# The extracted files have builder ownership, so compare real archive
# ownership before extracting. Wave7's image recipe uses all-root.
awk '/^[-dlcbps]/ && $2 != "root/root" {exit 1}' "$out/root.list" ||
    fail 'unexpected NAND inode ownership'
# A regular user can extract the actual root without mknod. Only the
# known /dev/console special node may be omitted.
awk '/^[cbps]/ {if ($0 !~ /^crw-------[[:space:]]+root\/root[[:space:]]+5,[[:space:]]*1[[:space:]].* squashfs-root\/dev\/console$/) exit 1; count++}
     END {if (count!=1) exit 1}' "$out/root.list" || fail 'unexpected special node inventory'
printf 'dev/console\n' > "$out/excluded"
(umask 000; "$tools/unsquashfs4" -no-progress -d "$out/root" -exclude-file "$out/excluded" "$out/root.squashfs") > "$out/extract.log"
rg -q '^created 0 devices$' "$out/extract.log" || fail 'unexpected extracted devices'
[[ -f $out/root/etc/openwrt_version && ! -L $out/root/etc/openwrt_version &&
   $(cat "$out/root/etc/openwrt_version") == "$revision" ]] ||
    fail 'root revision differs from image metadata'
sha256sum -c "$out/inputs.sha256"
sha256sum "$out/kernel.itb" "$out/root.squashfs" "$out/board.dtb"
# Keep only the extracted root and attestations for subsequent package
# and userspace validation. The surrounding caller owns output cleanup.
rm -f -- "$out/kernel.itb" "$out/kernel.lzma" "$out/root.squashfs"
complete=1
echo WAVE7_NAND_SYSUPGRADE_EXTRACTION_PASS
