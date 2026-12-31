#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Compose an exploratory RAM FIT from APKs built in an isolated worktree.
set -euo pipefail
umask 077

if [[ $# != 5 && $# != 6 ]]; then
    echo "usage: $0 OPENWRT VERIFIED_FIRMWARE_ROOT TEST_APK_KEY ARM64_CROSS_PREFIX JOBS [wave7-ap]" >&2
    exit 2
fi
tree=$(realpath -e -- "$1")
firmware=$(realpath -e -- "$2")
test_key=$(realpath -e -- "$3")
cross=$4
jobs=$5
mode=${6-}
fail() { printf 'Wave7 local FIT assembly: %s\n' "$*" >&2; exit 1; }
[[ $cross == /* && -x ${cross}gcc && -x ${cross}g++ ]] || fail 'missing local ARM64 cross compiler'
[[ $jobs =~ ^[1-9][0-9]*$ ]] || fail 'invalid job count'
[[ -f $tree/.config && -x $tree/scripts/wave7/stage-firmware.sh ]] || fail 'missing configured OpenWrt tree'
[[ $firmware != "$tree" && $firmware != "$tree/"* ]] || fail 'firmware root must be outside the compile worktree'
[[ $test_key != "$tree" && $test_key != "$tree/"* ]] || fail 'test APK key must be outside the compile worktree'
[[ -f $test_key && -f $tree/public-key.pem ]] || fail 'missing test APK key pair'
case "$mode" in
    '') profile=acer_wave7_native_coldboot ;;
    wave7-ap) profile=acer_wave7_native_coldboot_ap ;;
    *) fail 'invalid coldboot profile mode' ;;
esac
rg -Fxq "CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_$profile=y" "$tree/.config" ||
    fail 'select the requested RAM-only coldboot profile'
rg -Fxq 'CONFIG_TARGET_ROOTFS_INITRAMFS=y' "$tree/.config" || fail 'initramfs is required'
for option in CONFIG_SIGNED_PACKAGES CONFIG_SIGNATURE_CHECK CONFIG_SIGN_EACH_PACKAGE; do
    rg -Fxq "$option=y" "$tree/.config" || fail "$option=y is required"
done
for tool in apk openssl rustc; do
    [[ -x $tree/staging_dir/host/bin/$tool ]] || fail "missing staged host tool $tool"
done

firmware_overlay=$tree/files/lib/firmware/ath12k
[[ ! -e $firmware_overlay && ! -L $firmware_overlay ]] || fail 'the firmware overlay already exists'
[[ $(realpath -m -- "$firmware_overlay") == "$firmware_overlay" ]] || fail 'firmware overlay path contains a symlink'

cd -- "$tree"
REVISION=$(scripts/getver.sh)
SOURCE_DATE_EPOCH=$(git log -1 --format=%ct)
export REVISION SOURCE_DATE_EPOCH

# Also mask managed compiler sockets so this phase remains local even if a
# recipe accidentally invokes its configured managed compiler wrapper.
sandbox=(bwrap --die-with-parent --unshare-net --ro-bind / / --bind "$tree" "$tree"
    --tmpfs /run --tmpfs /tmp --dev /dev --proc /proc --chdir "$tree" --)
make_options=("KERNEL_CC=${cross}gcc" HOSTCC=/usr/bin/cc HOSTCXX=/usr/bin/c++
    "TARGET_CC=${cross}gcc" "TARGET_CXX=${cross}g++" "KERNEL_RUSTC=$tree/staging_dir/host/bin/rustc"
    "BUILD_KEY_APK_SEC=$test_key" RUST_CACHE_WRAPPER=)

exec 9>tmp/.wave7-local-fit.lock
flock -n 9 || fail 'another local FIT assembly is running'
# shellcheck disable=SC2016
"${sandbox[@]}" /bin/bash -eu -o pipefail -c '
    firmware=$1
    test_key=$2
    jobs=$3
    mode=$4
    shift 4
    export OPENSSL_CONF=/dev/null
    probe=$(mktemp)
    if ! chown 65534:65534 "$probe" || [[ $(stat -c "%u:%g" "$probe") != 65534:65534 ]]; then
        echo "Wave7 local FIT assembly: map root and the package owners before installing APKs" >&2
        exit 1
    fi
    staging_dir/host/bin/openssl pkey -in "$test_key" -pubout | cmp -s - public-key.pem || {
        echo "Wave7 local FIT assembly: APK test key does not match public-key.pem" >&2
        exit 1
    }
    band=$(scripts/wave7/stage-firmware.sh selected-band .config)
    verify_firmware() {
        if [[ $mode == wave7-ap ]]; then
            scripts/wave7/stage-firmware.sh verify-ap-root "$1" .config
        else
            scripts/wave7/stage-firmware.sh verify-root "$1" "$band"
        fi
    }
    verify_firmware "$firmware"
    overlay=files/lib/firmware/ath12k
    overlay_ready=
    created_parents=()
    witness_backup=
    kernel_backup=
    cleanup() {
        local result=$? directory
        if [[ -n $witness_backup ]]; then
            if [[ -n $kernel_backup ]]; then
                if [[ -d $normal_kernel ]] &&
                    ! mv -- "$normal_kernel" "$witness_backup/ram-kernel-work"; then
                    result=1
                fi
                if [[ -e $normal_kernel || -L $normal_kernel ]] ||
                    ! mkdir -p -- "${normal_kernel%/*}" ||
                    ! mv -- "$kernel_backup" "$normal_kernel"; then
                    echo "Wave7 local FIT assembly: kernel ABI witness preserved at $kernel_backup" >&2
                    result=1
                else
                    rm -rf -- "$witness_backup/ram-kernel-work" || result=1
                fi
            fi
            if [[ -d $witness_backup/${witness##*/} ]]; then
                if [[ -e $witness || -L $witness ]] ||
                    ! mkdir -p -- "${witness%/*}" ||
                    ! mv -- "$witness_backup/${witness##*/}" "$witness"; then
                    echo "Wave7 local FIT assembly: Kbuild witness preserved at $witness_backup" >&2
                    result=1
                fi
            fi
            if [[ ! -e $witness_backup/${witness##*/} ]]; then
                rmdir -- "$witness_backup" || result=1
            fi
        fi
        if [[ -n $overlay_ready ]]; then
            rm -rf -- "$overlay" || result=1
        fi
        for directory in "${created_parents[@]}"; do
            rmdir -- "$directory" || result=1
        done
        exit "$result"
    }
    trap cleanup EXIT
    umask 022
    for directory in files files/lib files/lib/firmware; do
        if [[ ! -e $directory ]]; then
            mkdir -- "$directory"
            created_parents=("$directory" "${created_parents[@]}")
        fi
        if [[ ! -d $directory || $(stat -c "%a" "$directory") != 755 ]]; then
            echo "Wave7 local FIT assembly: $directory must be a 0755 directory" >&2
            exit 1
        fi
    done
    mkdir -- "$overlay"
    overlay_ready=1
    cp -a -- "$firmware/lib/firmware/ath12k/." "$overlay/"
    verify_firmware files
    revision=$(sed -n "s/^WIRELESS_REDOX_SOURCE_VERSION:=//p" package/kernel/wireless-redox/source.mk)
    if [[ ! $revision =~ ^[0-9a-f]{40}$ ]]; then
        echo "Wave7 local FIT assembly: failed to identify the pinned driver source" >&2
        exit 1
    fi
    shopt -s nullglob
    witnesses=(build_dir/target-*/linux-qualcommbe_ipq53xx/wireless-redox-"$revision")
    if [[ ${#witnesses[@]} != 1 || ! -d ${witnesses[0]} || -L ${witnesses[0]} ]]; then
        echo "Wave7 local FIT assembly: expected one prepared Kbuild witness for $revision" >&2
        exit 1
    fi
    witness=${witnesses[0]}
    symvers=("${witness%/*}"/linux-*/Module.symvers)
    if [[ ${#symvers[@]} != 1 || ! -s ${symvers[0]} ]]; then
        echo "Wave7 local FIT assembly: expected one prepared normal kernel ABI" >&2
        exit 1
    fi
    normal_kernel=${symvers[0]%/*}
    make -j1 V=s "$@" package/install
    # A fresh target prepare deletes its entire build directory. Preserve the
    # normal kernel ABI and linked module separately from the local RAM build.
    witness_backup=$(mktemp -d tmp/.wave7-local-fit-witness.XXXXXXXX)
    mv -- "$witness" "$witness_backup/"
    cp -a --reflink=auto "$normal_kernel" "$witness_backup/"
    kernel_backup=$witness_backup/${normal_kernel##*/}
    make -C target/linux/qualcommbe TOPDIR="$PWD" TARGET_BUILD=1 "-j$jobs" V=s "$@" install
    install -m 0644 "$normal_kernel/.config" "${normal_kernel%/*}/vmlinux-initramfs.config"
    make -j1 V=s "$@" buildinfo checksum
' local-wave7-fit "$firmware" "$test_key" "$jobs" "$mode" "${make_options[@]}"
