#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Run the actual ARM64 fstools binary and library against private
# regular-file fixtures. Only device/mount operations are intercepted.
# TARGET_ROOT is either the extracted signed APK (preferred for release
# acceptance) or the real selected CMake targets with their target runtime.
set -euo pipefail
[[ $# == 3 ]] || { echo "usage: $0 OPENWRT TARGET_ROOT SCRATCH" >&2; exit 2; }
tree=$(realpath -e "$1")
root=$(realpath -e "$2")
scratch=$(realpath -e "$3")
here=$(dirname "$(realpath "$0")")
work=$(mktemp -d "$scratch/fstools-reset.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
arch=$(sed -n 's/^CONFIG_TARGET_ARCH_PACKAGES="\(.*\)"$/\1/p' "$tree/.config")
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
# OpenWrt strips section headers from installed DSOs; the linker needs
# the unstripped development libraries, while QEMU loads the actual root.
cc=(/usr/local/libexec/sccache-client "$gcc" -I"$src" -I"$staging/usr/include" -L"$sdk/lib" -L"$src" -L"$staging/usr/lib" "-Wl,-rpath-link,$staging/usr/lib" -Wall -Wextra -Werror)
"${cc[@]}" -fPIC -shared "$here/fstools/reset-boundary.c" -ldl -o "$work/boundary.so"
"${cc[@]}" "$here/fstools/recover.c" -lfstools -o "$work/recover"
"${cc[@]}" "$here/fstools/restore.c" -lfstools -o "$work/restore"
"${cc[@]}" "$here/fstools/lookup.c" -lfstools -o "$work/lookup"
loader="$root/lib/ld-musl-aarch64.so.1"
test -x "$loader"
target_runner=(qemu-aarch64 -L "$root" -E "LD_PRELOAD=$work/boundary.so" "$loader"
    --library-path "$root/lib:$root/usr/lib")
run_target() {
    "${target_runner[@]}" "$@"
}
# The actual libfstools binds its internal functions directly. Isolate
# the real /tmp/overlay path rather than substituting internal cleanup.
run_recovery() {
    test ! -e "$root/tmp/overlay"
    # Positional arguments are for the isolated child shell.
    # shellcheck disable=SC2016
    unshare -Ur -m sh -c '
        mount --make-rprivate / &&
        mount --bind "$1" /tmp &&
        test ! -e /sbin/block || exit 91
        shift
        exec "$@"
    ' sh "$fixture" "${target_runner[@]}" "$@"
}
fixture="$work/fixture"
prepare() {
    rm -rf "$fixture"
    mkdir -p "$fixture/overlay/upper/etc/persistent" "$fixture/overlay/work" \
        "$fixture/overlay/persistent/wireless-redox-dfs"
    cd "$fixture"
    mkdir -p proc/self dev sys/class/ubi/ubi1/ubi1_0 sys/class/ubi/ubi1/ubi1_1
    ln -s ubi1/ubi1_0 sys/class/ubi/ubi1_0
    ln -s ubi1/ubi1_1 sys/class/ubi/ubi1_1
    printf 'rootfs_data\n' > sys/class/ubi/ubi1/ubi1_0/name
    printf 'openwrt_data\n' > sys/class/ubi/ubi1/ubi1_1/name
    printf '7110656\n' > sys/class/ubi/ubi1/ubi1_1/data_bytes
    printf '4194304\n' > sys/class/ubi/ubi1/ubi1_0/data_bytes
    printf 'nodev\toverlay\n\tubifs\n' > proc/filesystems
    : > proc/mtd
    printf 'root=/dev/ubiblock0_2 fstools_overlay_name=openwrt_data\n' > proc/cmdline
    cat > proc/self/mountinfo <<'MOUNTS'
13 24 254:0 / /rom ro,relatime - squashfs /dev/root ro,errors=continue
21 24 0:21 / /overlay rw,noatime - ubifs ubi1:openwrt_data rw,assert=read-only,ubi=1,vol=1
24 1 0:22 / / rw,noatime - overlay overlayfs:/overlay rw,lowerdir=/,upperdir=/overlay/upper,workdir=/overlay/work,xino=off
MOUNTS
    cat > proc/mounts <<'MOUNTS'
/dev/root /rom squashfs ro,relatime,errors=continue 0 0
ubi1:openwrt_data /overlay ubifs rw,noatime,assert=read-only,ubi=1,vol=1 0 0
overlayfs:/overlay / overlay rw,noatime,lowerdir=/,upperdir=/overlay/upper,workdir=/overlay/work,xino=off 0 0
MOUNTS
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
}
reject_reset() {
    local status=0
    run_target "$root/sbin/factoryreset" -y || status=$?
    [[ "$status" == 255 ]]
    sha256sum -c original.sha256
    test -f overlay/upper/etc/persistent/stale
    if test -f events && grep -Eq '^(delete|raw-volume)$' events; then echo "unexpected deletion" >&2; exit 1; fi
}
prepare
run_target "$root/sbin/factoryreset" -y
retained
grep -Fxq delete events
# Linux mountinfo may contain optional propagation fields and long mount
# options. These do not change the identity of the actual volume.
prepare
sed -i 's@/overlay rw,noatime -@/overlay rw,noatime shared:8 master:2 -@' proc/self/mountinfo
run_target "$root/sbin/factoryreset" -y
retained
# An unrelated earlier whole-volume bind is not the selected overlay.
prepare
sed -i '1i 20 24 0:21 / /other-overlay rw - ubifs ubi1:openwrt_data rw,ubi=1,vol=1' proc/self/mountinfo
run_target "$root/sbin/factoryreset" -y
retained
# Long optional fields must not truncate the source name.
prepare
long=$(printf 'x%.0s' {1..300})
sed -i "s@/overlay rw,noatime -@/overlay rw,noatime future:$long -@" proc/self/mountinfo
run_target "$root/sbin/factoryreset" -y
retained
# The generic parser must decode actual mountinfo path escapes.
prepare
printf '%s\n' '88 24 0:42 / /data\040dir rw - ext4 /dev/with\040space rw' >> proc/self/mountinfo
run_target "$work/lookup" '/data dir' '/dev/with space'
# Boot after an interrupted factory reset must not delete installation
# state when cleaning the pending configuration upperdir.
for state in pending unknown; do
    prepare
    rm overlay/.fs_state
    [[ "$state" != pending ]] || ln -s 1 overlay/.fs_state
    : > proc/self/mountinfo
    printf 'backup\n' > overlay/sysupgrade.tgz
    run_recovery "$work/recover"
    retained
    test "$(cat overlay/sysupgrade.tgz)" = backup
    grep -Fxq recovery-complete events
done
# A pending named overlay must never run the old upperdir's extroot
# executable before cleanup. The actual loader sees the real file.
prepare_extroot() {
    prepare
    : > proc/self/mountinfo
    : > .preinit
    mkdir -p overlay/upper/sbin
    cat > overlay/upper/sbin/block <<'BLOCK'
#!/bin/sh
printf '%s\n' 'stale extroot ran' > extroot-called
exit 1
BLOCK
    chmod 755 overlay/upper/sbin/block
}
prepare_extroot
rm overlay/.fs_state
ln -s 1 overlay/.fs_state
run_recovery "$root/sbin/mount_root" start
retained
test ! -e extroot-called
prepare_extroot
run_recovery "$root/sbin/mount_root" start
sha256sum -c original.sha256
test -f overlay/upper/etc/persistent/stale
test ! -e extroot-called
# A normal unnamed overlay still tries its actual extroot program.
prepare_extroot
printf 'root=/dev/root\n' > proc/cmdline
run_recovery "$root/sbin/mount_root" start
test "$(cat extroot-called)" = 'stale extroot ran'
test -f overlay/upper/etc/persistent/stale
# READY recovery keeps both configuration and installation state.
prepare
: > proc/self/mountinfo
run_recovery "$work/recover"
sha256sum -c original.sha256
grep -Fxq recovery-complete events
test -f overlay/upper/etc/persistent/stale
if grep -Fxq delete events; then echo "unexpected deletion" >&2; exit 1; fi
# Exercise the real stage2 configuration preparation followed by
# actual fstools recovery and archive handoff to the new overlay.
# shellcheck disable=SC2034
RAMFS_COPY_BIN=
# shellcheck source=/dev/null
source "$tree/target/linux/qualcommbe/base-files/lib/upgrade/platform.sh"
for save in keep discard; do
    prepare
    mkdir -p backup-input/etc/config
    printf 'replacement config\n' > backup-input/etc/config/wireless
    tar czf upgrade.tgz -C backup-input etc
    archive=
    [[ "$save" != keep ]] || archive="$fixture/upgrade.tgz"
    wave7_upgrade_stage_config "$fixture/overlay" "$archive"
    : > proc/self/mountinfo
    : > .preinit
    run_recovery "$root/sbin/mount_root" start
    retained
    run_recovery "$work/restore"
    grep -Fxq backup-ready events
    test -d overlay/upper
    test -d overlay/work
    test ! -e overlay/upper/etc
    test ! -e overlay/sysupgrade.tgz
    if [[ "$save" == keep ]]; then
        cmp upgrade.tgz overlay/upper/sysupgrade.tgz
        mkdir restored
        tar xzf overlay/upper/sysupgrade.tgz -C restored
        cmp backup-input/etc/config/wireless restored/etc/config/wireless
    else
        test ! -e overlay/upper/sysupgrade.tgz
    fi
    sha256sum -c original.sha256
done
# Missing named overlay never falls back to the vendor volume.
prepare
rm -r sys/class/ubi/ubi1/ubi1_1
# A fallback to the vendor volume would now erase this active fixture.
sed -i 's/ubi1:openwrt_data/ubi1:rootfs_data/g; s/vol=1/vol=0/g' proc/self/mountinfo proc/mounts
reject_reset
prepare
: > proc/self/mountinfo
reject_reset
prepare
sed -i 's@ /overlay rw@ /not-the-overlay rw@' proc/self/mountinfo
reject_reset
prepare
sed -i 's@overlayfs:/overlay@overlayfs:/tmp/root@' proc/self/mountinfo proc/mounts
reject_reset
# A bind mount of only the installation subtree is not the overlay root.
prepare
sed -i 's@0:21 / /overlay@0:21 /persistent /overlay@' proc/self/mountinfo
reject_reset
# A different mount stacked over the correct one is ambiguous.
prepare
printf '%s\n' '99 24 0:42 / /overlay rw - tmpfs tmpfs rw' >> proc/self/mountinfo
reject_reset
prepare
printf '%s\n' '99 24 0:42 / / rw - tmpfs tmpfs rw' >> proc/self/mountinfo
reject_reset
# Even the explicit raw-mark alias must not erase a named volume.
prepare
ln -s "$root/sbin/factoryreset" "$work/jffs2mark"
status=0
run_target "$work/jffs2mark" -y || status=$?
[[ "$status" == 255 ]]
if test -f events && grep -Fxq raw-volume events; then echo "unexpected raw erase" >&2; exit 1; fi
sha256sum -c original.sha256
test -f overlay/upper/etc/persistent/stale
# A non-named legacy overlay keeps its ordinary reset behavior.
prepare
printf 'root=/dev/root\n' > proc/cmdline
sed -i 's/ubi1:openwrt_data/ubi1:rootfs_data/g; s/vol=1/vol=0/g' proc/self/mountinfo proc/mounts
run_target "$root/sbin/factoryreset" -y
test ! -e overlay/persistent
test ! -e overlay/upper
grep -Fxq delete events
echo WAVE7_REAL_FSTOOLS_RESET_PASS
