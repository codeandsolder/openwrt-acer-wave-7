#!/usr/bin/env bash
# Exercise real image copying and package stripping with linked ELF inputs.
set -euo pipefail
repo=$(git rev-parse --show-toplevel)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/kernel/arch/arm64/boot" "$work/out" "$work/fail"
cat > "$work/fixture.s" <<'ASM'
.section .text
.globl _text
_text:
.space 56
.ascii "ARM"
.byte 0x64
.space 4
.globl __initramfs_start
__initramfs_start:
.ascii "archive"
.balign 8, 0
.globl __initramfs_size
__initramfs_size:
.quad 7
.globl __this_module
__this_module:
.quad 0
ASM
cat > "$work/link.ld" <<'LD'
SECTIONS {
  . = 0x10000;
  .text : { *(.text) }
  .notes : { *(.note.gnu.build-id) }
  .data : { BYTE(0x5a) }
}
LD
as -o "$work/fixture.o" "$work/fixture.s"
ld --build-id=sha1 -T "$work/link.ld" -o "$work/kernel/vmlinux" "$work/fixture.o"
objcopy -O binary "$work/kernel/vmlinux" "$work/kernel/arch/arm64/boot/Image"
ld -r --build-id=sha1 -o "$work/module-original.ko" "$work/fixture.o"
objcopy --dump-section .notes="$work/notes" "$work/kernel/vmlinux"
objcopy --dump-section .note.gnu.build-id="$work/module-note" "$work/module-original.ko"
cat > "$work/Makefile" <<'MAKE'
DUMP:=1
include $(TOPDIR)/rules.mk
include $(TOPDIR)/target/linux/qualcommbe/ipq53xx/target.mk
include $(TOPDIR)/include/kernel-defaults.mk
CP:=cp -fpR
LINUX_DIR:=$(WORK)/kernel
KERNEL_BUILD_DIR:=$(WORK)/out
LINUX_KERNEL:=$(KERNEL_BUILD_DIR)/vmlinux
LINUX_KARCH:=arm64
KERNELNAME:=Image
KERNEL_CROSS:=$(TOOL_PREFIX)
.PHONY: image ram strip
image:
	$(call Kernel/CopyImage)
ram:
	$(call Kernel/CopyImage,-initramfs)
strip:
	$(RSTRIP) $(WORK)/module.ko
MAKE
run() {
    make --no-print-directory -s -f "$work/Makefile" TOPDIR="$repo" WORK="$work" TOOL_PREFIX=/usr/bin/ TARGET_CROSS=/usr/bin/ CONFIG_USE_STRIP=y CONFIG_NO_STRIP= CONFIG_KERNEL_KALLSYMS=y V=s "$@"
}
run image KERNEL_KEEP_NOTES=
! readelf -SW "$work/out/vmlinux.elf" | rg -q '\.notes '
cp "$work/out/vmlinux" "$work/stripped"
run image ram
for suffix in '' -initramfs; do
    objcopy --dump-section .notes="$work/copied" "$work/out/vmlinux${suffix}.elf"
    cmp "$work/notes" "$work/copied"
    cmp "$work/kernel/arch/arm64/boot/Image" "$work/out/vmlinux${suffix}"
done
! cmp -s "$work/stripped" "$work/out/vmlinux"
# The independent RAM verifier must accept the kept note, and reject
# the identical ELF flattened using the previous policy.
uv run --offline --no-project python -B - "$repo" "$work" <<'PYTHON'
import runpy
import sys
from pathlib import Path
repo, work = map(Path, sys.argv[1:])
linked = runpy.run_path(str(repo / 'scripts/wave7/host/verify-wave7-initramfs.py'))['linked_archive']
assert linked(work / 'out/vmlinux-initramfs', work / 'kernel/vmlinux', work) == b'archive'
try:
    linked(work / 'stripped', work / 'kernel/vmlinux', work)
except ValueError as exc:
    assert 'linked ELF does not match' in str(exc)
else:
    raise AssertionError('note-stripped image accepted')
PYTHON
# Valid unchanged inputs are skipped, but a missing output is regenerated.
touch -d @1000000000 "$work/out/vmlinux"
run image
test "$(stat -c %Y "$work/out/vmlinux")" = 1000000000
rm "$work/out/Image"
run image
test -s "$work/out/Image"
test "$(stat -c %Y "$work/out/vmlinux")" != 1000000000
# A failed conversion cannot leave a valid policy stamp.
printf '#!/bin/sh\nexit 1\n' > "$work/fail/objcopy"
chmod +x "$work/fail/objcopy"
if run image KERNEL_KEEP_NOTES= TOOL_PREFIX="$work/fail/"; then
    echo 'copy unexpectedly succeeded' >&2
    exit 1
fi
test ! -e "$work/out/vmlinux.strip"
run image
cmp "$work/kernel/arch/arm64/boot/Image" "$work/out/vmlinux"
# Check actual rstrip/strip-kmod, without overriding the linker-generated ID.
cp "$work/module-original.ko" "$work/module.ko"
run strip PKG_KEEP_BUILD_ID=1
objcopy --dump-section .note.gnu.build-id="$work/copied" "$work/module.ko"
cmp "$work/module-note" "$work/copied"
cp "$work/module-original.ko" "$work/module.ko"
run strip PKG_KEEP_BUILD_ID= PKG_BUILD_ID=
! readelf -SW "$work/module.ko" | rg -q '\.note.gnu.build-id '
echo 'Wave7 runtime build-ID retention passed'
