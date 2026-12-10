#!/usr/bin/env bash
# The real OpenWrt lock/copy recipe must not turn a failed RAM link or
# separate archive build into a successful stale kernel image.
set -euo pipefail
repo=$(git rev-parse --show-toplevel)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/kernel/arch/arm64/boot" "$work/kernel/usr" \
    "$work/root" "$work/host/bin" "$work/tmp" "$work/out" "$work/separate"
ln -s "$(command -v flock)" "$work/host/bin/flock"
# A real prior linked ELF and boot image exist before the next build.
cp /bin/true "$work/kernel/vmlinux"
objcopy -O binary "$work/kernel/vmlinux" "$work/kernel/arch/arm64/boot/Image"
printf 'CONFIG_MODULES=y\n' > "$work/kernel/.config"
cat > "$work/kernel/Makefile" <<'MAKE'
.PHONY: Image
Image:
	@test "$(FAIL)" = no
MAKE
cat > "$work/Makefile" <<'MAKE'
DUMP:=1
include $(TOPDIR)/rules.mk
include $(TOPDIR)/include/kernel-defaults.mk
CP:=cp -fpR
LINUX_DIR:=$(WORK)/kernel
KERNEL_BUILD_DIR:=$(OUTPUT)
LINUX_KERNEL:=$(KERNEL_BUILD_DIR)/vmlinux
LINUX_KARCH:=arm64
KERNELNAME:=Image
KERNEL_CROSS:=/usr/bin/
TARGET_DIR:=$(WORK)/root
KERNEL_MAKE=$(MAKE) -C $(LINUX_DIR) FAIL=$(FAIL)
.PHONY: ram
ram:
	$(call Kernel/CompileImage/Initramfs)
MAKE
run() {
    make --no-print-directory -s -f "$work/Makefile" TOPDIR="$repo" \
        WORK="$work" OUTPUT="$work/out" STAGING_DIR_HOST="$work/host" \
        TMP_DIR="$work/tmp" CONFIG_TARGET_ROOTFS_INITRAMFS=y V=s ram "$@"
}
if run FAIL=yes > "$work/rejected" 2>&1; then
    echo 'Failed linked RAM build was reported successful' >&2
    exit 1
fi
test ! -e "$work/out/vmlinux-initramfs"
run FAIL=no
test -s "$work/out/vmlinux-initramfs"
# The separate-cpio path enters a second lock shell. A failed copy
# must propagate through both locks, before any kernel output is copied.
if run CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE=y OUTPUT="$work/separate" \
    CONFIG_EXTERNAL_CPIO="$work/missing.cpio" > "$work/rejected" 2>&1; then
    echo 'Missing separate initramfs was reported successful' >&2
    exit 1
fi
test ! -e "$work/separate/vmlinux-initramfs"
printf 'archive' > "$work/input.cpio"
run CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE=y OUTPUT="$work/separate" \
    CONFIG_EXTERNAL_CPIO="$work/input.cpio"
cmp "$work/input.cpio" "$work/separate/initrd.cpio"
test -s "$work/separate/vmlinux-initramfs"
echo 'WAVE7_INITRAMFS_FAILURE_PROPAGATION_PASS'
