#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Run the actual FIT construction macro even when PATH has no usable mkimage.
set -euo pipefail
[[ $# == 2 ]] || { echo "usage: $0 MKIMAGE DTC" >&2; exit 2; }
repo=$(git rev-parse --show-toplevel)
mkimage=$(realpath -e "$1")
dtc=$(realpath -e "$2")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/host/bin" "$work/kernel/scripts/dtc" "$work/poison" "$work/tmp"
ln -s "$mkimage" "$work/host/bin/mkimage"
ln -s "$dtc" "$work/kernel/scripts/dtc/dtc"
ln -s "$(command -v flock)" "$work/host/bin/flock"
printf '%s\n' '#!/bin/sh' 'exit 97' > "$work/poison/mkimage"
chmod +x "$work/poison/mkimage"
printf 'real FIT payload\n' > "$work/kernel.bin"
printf '%s\n' '/dts-v1/;' '/ { compatible = "acer,wave7"; };' > "$work/board.dts"
"$dtc" -I dts -O dtb -o "$work/board.dtb" "$work/board.dts"
"$repo/scripts/mkits.sh" -A arm64 -C none -a 0x41000000 -e 0x41000000 \
    -v 6.18.64 -D acer_wave7 -c config-1 -k "$work/kernel.bin" \
    -d "$work/board.dtb" -o "$work/board.itb.its"
cat > "$work/Makefile" <<'MAKE'
DUMP:=1
include $(TOPDIR)/rules.mk
include $(TOPDIR)/include/image-commands.mk
LINUX_DIR:=$(WORK)/kernel
.PHONY: fit
fit: $(WORK)/board.itb
$(WORK)/board.itb:
	$(call Build/fit-image,none $(WORK)/board.dtb)
MAKE
make --no-print-directory -s -f "$work/Makefile" TOPDIR="$repo" WORK="$work" \
    STAGING_DIR_HOST="$work/host" TMP_DIR="$work/tmp" "PATH=$work/poison:$PATH" V=s fit
test -s "$work/board.itb"
test "$(fdtget -t s "$work/board.itb" /configurations default)" = config-1
test "$(fdtget -t x "$work/board.itb" /images/kernel-1 load)" = 41000000
fdtget -t bx "$work/board.itb" /images/kernel-1 data | awk '{for (i=1; i<=NF; i++) printf "%s%s", length($i)==1 ? "0" : "", $i}' | xxd -r -p > "$work/extracted.bin"
cmp "$work/kernel.bin" "$work/extracted.bin"
echo WAVE7_STAGED_FIT_TOOL_PASS
