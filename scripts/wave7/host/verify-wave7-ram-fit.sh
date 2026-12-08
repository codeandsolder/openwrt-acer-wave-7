#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Verify the emitted RAM FIT against its independently built kernel and the
# already attested NAND filesystem. Never use a staged initramfs directory.
set -euo pipefail
umask 077
fail() { printf 'Wave7 RAM FIT: %s\n' "$*" >&2; exit 1; }
[[ $# == 6 ]] || fail 'usage: FIT RAM_KERNEL_BINARY RAM_KERNEL_DEBUG RAM_DTB NAND_ROOT SCRATCH'
fit=$(realpath -e "$1")
kernel=$(realpath -e "$2")
debug=$(realpath -e "$3")
dtb=$(realpath -e "$4")
root=$(realpath -e "$5")
scratch=$(realpath -e "$6")
repo=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
work=$(mktemp -d "$scratch/native-wave7-ram.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
sha256sum "$fit" "$kernel" "$debug" "$dtb" > "$work/inputs.sha256"
# shellcheck source=scripts/wave7/host/wave7-fit.sh
source "$repo/scripts/wave7/host/wave7-fit.sh"
wave7_verify_fit ram "$fit" "$kernel" "$dtb" "$work" "$repo"
uv run --offline --no-project python -B "$repo/scripts/wave7/host/verify-wave7-initramfs.py" \
    "$kernel" "$debug" "$root" "$repo/target/linux/generic/image/initramfs-base-files.txt" \
    "$repo/target/linux/generic/other-files/init" "$work"
sha256sum -c "$work/inputs.sha256"
echo WAVE7_RAM_FIT_PASS
