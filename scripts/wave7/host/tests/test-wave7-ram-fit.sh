#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Real historical paired NAND/RAM images. The historical debug ELF is
# unavailable; the test reconstructs an ELF symbol fixture from the real
# RAM binary and independently recorded archive boundaries. Production
# always uses the actual Kbuild debug ELF instead.
set -euo pipefail
umask 077
[[ $# == 6 ]] || { echo 'usage: STOCK_NAND STOCK_RAM HOST_TOOLS ARCHIVE_OFFSET ARCHIVE_SIZE SCRATCH' >&2; exit 2; }
nand=$(realpath -e "$1")
ram=$(realpath -e "$2")
tools=$(realpath -e "$3")
start=$(( $4 ))
size=$(( $5 ))
scratch=$(realpath -e "$6")
repo=$(cd -- "$(dirname -- "$0")/../../../.." && pwd)
work=$(mktemp -d "$scratch/native-ram-test.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
fit="$work/nand.itb"
tar xOf "$nand" sysupgrade-acer_wave7/kernel > "$fit"
tar xOf "$nand" sysupgrade-acer_wave7/root > "$work/squashfs"
"$tools/fwtool" -i "$work/metadata" "$nand"
jq '.supported_devices=["acer,wave7"]' "$work/metadata" > "$work/canonical"
TOPDIR="$repo" sh "$repo/scripts/sysupgrade-tar.sh" --board acer_wave7 \
    --kernel "$fit" --rootfs "$work/squashfs" "$work/nand.bin"
"$tools/fwtool" -I "$work/canonical" "$work/nand.bin"
payloads() {
    local source=$1 prefix=$2
    fdtget -t bx "$source" /images/kernel-1 data |
        sed -E 's/\b([0-9a-f])\b/0\1/g' | xxd -r -p |
        xz --format=lzma -dc > "$prefix.raw"
    fdtget -t bx "$source" /images/fdt-1 data |
        sed -E 's/\b([0-9a-f])\b/0\1/g' | xxd -r -p > "$prefix.dtb"
}
payloads "$fit" "$work/nand"
payloads "$ram" "$work/ram"
"$repo/scripts/wave7/host/extract-wave7-sysupgrade.sh" "$work/nand.bin" "$tools" \
    "$work/nand.raw" "$work/nand.dtb" "$work/extracted"
root="$work/extracted/root"
size_at=$(( (start+size+7) & ~7 ))
fixture() {
    local output=$1 start_at=$2 length_at=$3
    llvm-objcopy -I binary -O elf64-littleaarch64 -B aarch64 \
        --add-symbol=_text=.data:0,global \
        "--add-symbol=__initramfs_start=.data:$start_at,global" \
        "--add-symbol=__initramfs_size=.data:$length_at,global" \
        "$work/ram.raw" "$output"
}
fixture "$work/debug" "$start" "$size_at"
verify="$repo/scripts/wave7/host/verify-wave7-ram-fit.sh"
"$verify" "$ram" "$work/ram.raw" "$work/debug" "$work/ram.dtb" "$root" "$work"
# Reject corruption of the emitted image independently of the archive.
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
}
cp --reflink=auto "$ram" "$work/bad-alignment"
printf '\000' >> "$work/bad-alignment"
reject 'RAM FIT alignment' "$verify" "$work/bad-alignment" "$work/ram.raw" "$work/debug" "$work/ram.dtb" "$root" "$work"
cp --reflink=auto "$ram" "$work/bad-padding"
# The real test fixture has nonempty outer FIT padding.
printf '\001' | dd of="$work/bad-padding" bs=1 seek=$(( $(stat -c %s "$ram")-1 )) conv=notrunc status=none
reject 'RAM FIT nonzero padding' "$verify" "$work/bad-padding" "$work/ram.raw" "$work/debug" "$work/ram.dtb" "$root" "$work"
fixture "$work/bad-symbols" "$start" "$((size_at+8))"
# Test the linked-archive and root behavior once, without repeatedly
# decompressing the much larger outer FIT for each local mutation.
uv run --offline --no-project python -B - "$repo" "$work" <<'PY'
from pathlib import Path
import runpy
import sys
import lzma
repo, work = map(Path, sys.argv[1:])
api = runpy.run_path(str(repo/'scripts/wave7/host/verify-wave7-initramfs.py'))
root = work/'extracted/root'
extra = repo/'target/linux/generic/image/initramfs-base-files.txt'
init = repo/'target/linux/generic/other-files/init'
binary, debug = work/'ram.raw', work/'debug'
blob = api['linked_archive'](binary, debug, work)
data = api['decompress'](blob)
entries = api['inventory'](data)
checks = 0


def reject(reason, call, *args):
    global checks
    try:
        call(*args)
    except (ValueError, lzma.LZMAError) as error:
        assert reason in str(error), str(error)
        checks += 1
    else:
        raise AssertionError(f'accepted {reason}')


def compare():
    api['compare_root'](entries, root, extra, init)


reject('invalid linked initramfs size', api['linked_archive'], binary, work/'bad-symbols', work)
reject('linked ELF does not match', api['linked_archive'], work/'nand.raw', debug, work)
reject('invalid or oversized linked LZMA', api['decompress'], blob+b'\0')
reject('extra archive after newc trailer', api['inventory'], data+b'X')
assert b'bin/ash\0' in data
reject('invalid or duplicate newc path', api['inventory'], data.replace(b'bin/ash\0', b'../oops\0', 1))
reject('invalid or duplicate newc path', api['inventory'], data.replace(b'bin/ash\0', b'bin/cat\0', 1))
file = root/'etc/openwrt_version'
original = file.read_bytes()
file.write_bytes(original+b'X')
reject('RAM/NAND file bytes differ', compare)
file.write_bytes(original)
mode = file.stat().st_mode & 0o7777
file.chmod(mode ^ 0o100)
reject('RAM/NAND inode mode differs', compare)
file.chmod(mode)
link = root/'bin/ash'
target = link.readlink()
link.unlink()
link.symlink_to('wrong-target')
reject('RAM/NAND link differs', compare)
link.unlink()
link.symlink_to(target)
file.unlink()
reject('RAM/NAND file inventory differs', compare)
file.write_bytes(original)
file.chmod(mode)
unexpected = root/'unexpected'
unexpected.touch()
reject('RAM/NAND file inventory differs', compare)
unexpected.unlink()
compare()
print(f'{checks} linked-archive and root rejection tests passed')
PY
echo WAVE7_REAL_RAM_FIT_REGRESSION_PASS
