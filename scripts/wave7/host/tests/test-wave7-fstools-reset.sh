#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Run the actual signed ARM64 fstools binary and library against private
# regular-file fixtures. Only device/mount operations are intercepted.
set -euo pipefail
[[ $# == 5 ]] || { echo "usage: $0 OPENWRT FSTOOLS_APK LIBC_APK LIBUBOX_APK SCRATCH" >&2; exit 2; }
tree=$(realpath -e "$1")
package=$(realpath -e "$2")
libc=$(realpath -e "$3")
libubox=$(realpath -e "$4")
scratch=$(realpath -e "$5")
here=$(dirname "$(realpath "$0")")
work=$(mktemp -d "$scratch/fstools-reset.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
root="$work/root"
mkdir -p "$root/etc/apk/keys"
cp "$tree/public-key.pem" "$root/etc/apk/keys/"
"$tree/scripts/wave7/host/verify-wave7-apk-signatures.sh" "$tree" "$root" "$work" "$package"
apk="$tree/staging_dir/host/bin/apk"
arch=$(sed -n 's/^CONFIG_TARGET_ARCH_PACKAGES="\(.*\)"$/\1/p' "$tree/.config")
# Extraction of the exact signed package, not rebuilding test sources
# in place of its installed binaries.
for input in "$libc" "$libubox" "$package"; do
    "$apk" --allow-untrusted extract --destination "$root" --no-chown "$input"
done
test -x "$root/sbin/factoryreset"
test -x "$root/sbin/mount_root"
test -s "$root/lib/libfstools.so"
[[ "$arch" = aarch64_cortex-a53 ]]
# Actual package preparation path and target compiler from the SDK.
src=$(find "$tree/build_dir/" -maxdepth 3 -type d -name 'fstools-2026.11.28~b5f65a44' -print -quit)
if [[ -z "$src" ]]; then
    src=$(find -L "$tree/build_dir" -maxdepth 3 -type d -name 'fstools-2026.11.28~b5f65a44' -print -quit)
fi
test -f "$src/libfstools/common.h"
sdk=$(sed -n 's/^CONFIG_TOOLCHAIN_ROOT="\(.*\)"$/\1/p' "$tree/.config")
target=$(sed -n 's/^CONFIG_TARGET_NAME="\(.*\)"$/\1/p' "$tree/.config")
staging="$tree/staging_dir/target-aarch64-openwrt-linux-musl_musl"
gcc="$sdk/bin/$target-gcc"
test -x "$gcc"
cc=(/usr/local/libexec/sccache-client "$gcc" -I"$src" -I"$staging/usr/include" -L"$sdk/lib" -L"$root/lib" -L"$root/usr/lib" "-Wl,-rpath-link,$root/lib" "-Wl,-rpath-link,$root/usr/lib" -Wall -Wextra -Werror)
"${cc[@]}" -fPIC -shared "$here/fstools/reset-boundary.c" -ldl -o "$work/boundary.so"
"${cc[@]}" "$here/fstools/recover.c" -lfstools -o "$work/recover"
loader="$root/lib/ld-musl-aarch64.so.1"
test -x "$loader"
run_target() {
    qemu-aarch64 -L "$root" -E LD_PRELOAD="$work/boundary.so" "$loader" \
        --library-path "$root/lib:$root/usr/lib" "$@"
}
fixture="$work/fixture"
prepare() {
    rm -rf "$fixture"
    mkdir -p "$fixture/overlay/upper/etc/persistent" "$fixture/overlay/work" \
        "$fixture/overlay/persistent/wireless-redox-dfs"
    cd "$fixture"
    printf 'root=/dev/ubiblock0_2 fstools_overlay_name=openwrt_data\n' > cmdline
    printf 'openwrt_data\n' > volume
    printf '/overlay\n' > mountpoint
    printf 'overlayfs:/overlay\n' > root-mount
    printf 'old-config\n' > overlay/upper/etc/persistent/stale
    printf 'temporary\n' > overlay/work/temporary
    printf 'actual installation journal\n' > overlay/persistent/wireless-redox-dfs/journal
    printf 'raw-volume-untouched\n' > fixture-volume
    ln -s 2 overlay/.fs_state
    sha256sum overlay/persistent/wireless-redox-dfs/journal fixture-volume > original.sha256
}
retained() {
    sha256sum -c original.sha256
    [[ ! -e overlay/upper && ! -e overlay/work ]]
    grep -Fxq openwrt_data events
    grep -Fxq delete events
    if grep -Fxq rootfs_data events; then echo "unexpected vendor lookup" >&2; exit 1; fi
}
reject_reset() {
    if run_target "$root/sbin/factoryreset" -y; then
        echo 'unexpected reset success' >&2
        exit 1
    fi
    sha256sum -c original.sha256
    test -f overlay/upper/etc/persistent/stale
    if grep -Fxq delete events; then echo "unexpected deletion" >&2; exit 1; fi
}
prepare
run_target "$root/sbin/factoryreset" -y
retained
# Boot after an interrupted factory reset must not delete installation
# state when cleaning the pending configuration upperdir.
for state in pending unknown; do
    prepare
    rm overlay/.fs_state
    [[ "$state" != pending ]] || ln -s 1 overlay/.fs_state
    : > mountpoint
    printf 'backup\n' > overlay/sysupgrade.tgz
    run_target "$work/recover"
    retained
    test "$(cat overlay/sysupgrade.tgz)" = backup
    grep -Fxq pivot events
done
# READY recovery keeps both configuration and installation state.
prepare
: > mountpoint
run_target "$work/recover"
sha256sum -c original.sha256
test -f overlay/upper/etc/persistent/stale
if grep -Fxq delete events; then echo "unexpected deletion" >&2; exit 1; fi
# Missing named overlay never falls back to the vendor volume.
prepare
printf 'rootfs_data\n' > volume
reject_reset
if grep -Fxq rootfs_data events; then echo "unexpected vendor lookup" >&2; exit 1; fi
prepare
: > mountpoint
reject_reset
prepare
printf '/not-the-overlay\n' > mountpoint
reject_reset
prepare
printf 'overlayfs:/tmp/root\n' > root-mount
reject_reset
# Even the explicit raw-mark alias must not erase a named volume.
prepare
ln -s "$root/sbin/factoryreset" "$work/jffs2mark"
if run_target "$work/jffs2mark" -y; then
    echo 'named raw mark unexpectedly succeeded' >&2; exit 1
fi
sha256sum -c original.sha256
test -f overlay/upper/etc/persistent/stale
# A non-named legacy overlay keeps its ordinary reset behavior.
prepare
printf 'root=/dev/root\n' > cmdline
printf 'rootfs_data\n' > volume
run_target "$root/sbin/factoryreset" -y
test ! -e overlay/persistent
test ! -e overlay/upper
grep -Fxq rootfs_data events
echo WAVE7_REAL_FSTOOLS_RESET_PASS
