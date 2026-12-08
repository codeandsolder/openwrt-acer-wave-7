#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source scripts/wave7/host/require-no-match.sh
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
install -m755 tools/rust/files/kernel-compiler-wrapper.sh "$tmp/kernel-rustc"
cat > "$tmp/cache" <<'SH'
#!/bin/sh
printf '%s\n' "$@"
SH
chmod +x "$tmp/cache"
printf '%s\n' "$tmp/cache" > "$tmp/kernel-cache.command"
# The wrapper must preserve every argument, including whitespace and the
# compiler's metadata probes, and must not invoke rustc directly.
"$tmp/kernel-rustc" --version --print sysroot '-Clink-args=a b' > "$tmp/actual"
printf '%s\n' "$tmp/rustc" --version --print sysroot '-Clink-args=a b' > "$tmp/expected"
cmp "$tmp/expected" "$tmp/actual"
# Test the shared make variables with the real include, not a local clone.
cat > "$tmp/flags.mk" <<'MAKE'
empty:=
space:=$(empty) $(empty)
qstrip=$(subst ",,$(strip $(1)))
TOPDIR:=$(CURDIR)
INCLUDE_DIR:=$(TOPDIR)/include
STAGING_DIR_HOST:=/staging
HOSTCC:=managed cc
HOSTCXX:=managed c++
TARGET_CC:=managed target-gcc
TARGET_CXX:=managed target-g++
HOSTCC_NOCACHE:=cc
HOSTCXX_NOCACHE:=c++
TARGET_CC_NOCACHE:=target-gcc
TARGET_CXX_NOCACHE:=target-g++
TARGET_LINKER:=bfd
TARGET_LDFLAGS:=-L/sdk/lib -L/staging/usr/lib -znow
CONFIG_USE_RUST_TOOLCHAIN:=y
CONFIG_KERNEL_RUST:=y
DUMP:=1
__target_inc:=1
EXTERNAL_SCCACHE_COMMAND:=managed
EXTERNAL_SCCACHE_HOST_CC:=/usr/bin/cc
include include/kernel.mk
all:
	@printf '%s\n' '$(RUST_SCCACHE_VARS)' '$(RUST_TARGET_WRAPPER_VARS)' '$(KERNEL_MAKE_FLAGS)' '$(RUST_HOST_CC)' '$(RUST_TARGET_CC)' '$(RUSTC_TARGET_LINK_ARGS)'
MAKE
make --no-print-directory -f "$tmp/flags.mk" CONFIG_EXTERNAL_SCCACHE=y all > "$tmp/external"
grep -Fx 'RUSTC_WRAPPER=managed' "$tmp/external"
grep -F 'RUST_TARGET_WRAPPER_NEXT=managed' "$tmp/external"
grep -F 'RUSTC="/staging/bin/kernel-rustc"' "$tmp/external"
grep -F 'HOSTRUSTC_LINKER="/usr/bin/cc"' "$tmp/external"
grep -Fx 'managed cc' "$tmp/external"
grep -Fx 'managed target-gcc' "$tmp/external"
# Rust invokes GCC itself; all actual target library search directories
# must survive that boundary, including the externally provided SDK.
for flag in -Clink-arg=-L/sdk/lib -Clink-arg=-L/staging/usr/lib -Clink-arg=-znow; do
    grep -F -- "$flag" "$tmp/external"
done
require_no_match -q 'SCCACHE_SERVER_UDS=' "$tmp/external"
make --no-print-directory -f "$tmp/flags.mk" all > "$tmp/normal"
require_no_match -q 'HOSTRUSTC_LINKER=' "$tmp/normal"
require_no_match -q 'kernel-rustc' "$tmp/normal"
grep -Fx 'cc' "$tmp/normal"
grep -Fx 'target-gcc' "$tmp/normal"
make --no-print-directory -f "$tmp/flags.mk" CONFIG_RUST_SCCACHE=y all > "$tmp/private"
grep -F 'RUSTC_WRAPPER=/staging/bin/sccache' "$tmp/private"
grep -F 'RUST_TARGET_WRAPPER_NEXT=/staging/bin/sccache' "$tmp/private"
# Check the actual shared negative assertion on all three grep outcomes.
printf '%s\n' present > "$tmp/match"
require_no_match -Fxq absent "$tmp/match"
if require_no_match -Fxq present "$tmp/match"; then
    echo 'negative assertion accepted a match' >&2
    exit 1
fi
if require_no_match -Fxq absent "$tmp/missing"; then
    echo 'negative assertion accepted an unreadable input' >&2
    exit 1
fi
echo 'Wave 7 Rust cache fixtures passed'
