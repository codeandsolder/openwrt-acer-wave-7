#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Package the native x86 test tools, without a host filesystem or NIC in the guest.
set -Eeuo pipefail
[[ $# == 2 ]] || { echo 'usage: build-guest-initramfs.sh ECHO_PEER NEW_OUTPUT' >&2; exit 2; }
peer=$(realpath -e "$1")
out=$(realpath -m "$2")
here=$(cd -- "$(dirname -- "$0")" && pwd)
[[ -x $peer && ! -e $out && ! -L $out && $(uname -m) == x86_64 ]]
for tool in cpio gzip readelf ldd; do command -v "$tool" >/dev/null; done
# The peer is built separately through managed sccache. Do not copy a dynamic peer.
headers=$(readelf -lW "$peer")
[[ $headers != *INTERP* ]]
mkdir "$out"
root=$out/root
mkdir -p "$root"/{bin,usr/bin,dev,proc,sys,run,var,tmp,etc,wave7}
chmod 1777 "$root/tmp"
ln -s ../run "$root/var/run"
# Copy the resolved library contents at the loader-reported paths. Avoid
# symlinking to any host path, and fail if a dependency cannot be resolved.
copy_dep() {
    local dep=$1
    [[ $dep == /* && -f $dep ]]
    mkdir -p "$root$(dirname -- "$dep")"
    cp -L -- "$dep" "$root$dep"
}
for tool in bash ip bridge nft tc awk sysctl mount umount sleep mkdir mktemp rm touch realpath cat taskset; do
    binary=$(type -P "$tool")
    [[ $binary == /* && -x $binary ]]
    cp -L -- "$binary" "$root/usr/bin/$tool"
    deps=$(LC_ALL=C ldd "$binary")
    while IFS= read -r line; do
        read -r first arrow path _ <<< "$line"
        if [[ $arrow == '=>' ]]; then
            [[ $path == /* ]] || { echo "unresolved dependency: $line" >&2; exit 1; }
            copy_dep "$path"
            if [[ $first == /* && $first != "$path" ]]; then copy_dep "$first"; fi
        elif [[ $first == /* ]]; then
            copy_dep "$first"
        elif [[ $first != linux-vdso.so.* ]]; then
            echo "unrecognized loader output: $line" >&2; exit 1
        fi
    done <<< "$deps"
done
ln -s ../usr/bin/bash "$root/bin/bash"
ln -s bash "$root/bin/sh"
cp -- "$peer" "$root/wave7/echo-peer"
cp -- "$here/test-netns.sh" "$root/wave7/test-netns.sh"
cp -- "$here/guest-init.sh" "$root/init"
chmod 755 "$root/init" "$root/wave7/echo-peer"
printf 'root:x:0:0:root:/root:/bin/bash\n' > "$root/etc/passwd"
printf 'root:x:0:\n' > "$root/etc/group"
(cd "$root"; find . -print0 | LC_ALL=C sort -z | cpio --null -o -H newc --owner=0:0 --quiet | gzip -n > "$out/initramfs.cpio.gz")
(cd "$out"; sha256sum initramfs.cpio.gz > initramfs.sha256)
echo BRIDGE_GUEST_INITRAMFS_PASS
