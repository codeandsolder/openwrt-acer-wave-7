#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Actual signed target package, runtime and package-owned file lifecycle.
set -euo pipefail
umask 077
[[ $# == 5 ]] || { echo "usage: $0 OPENWRT DFS_APK LIBC_APK LIBGCC_APK SCRATCH" >&2; exit 2; }
tree=$(realpath -e "$1")
package=$(realpath -e "$2")
libc=$(realpath -e "$3")
libgcc=$(realpath -e "$4")
scratch=$(realpath -e "$5")
apk="$tree/staging_dir/host/bin/apk"
work=$(mktemp -d "$scratch/native-dfs-apk-test.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
root="$work/root"
mkdir -p "$root/etc/apk/keys"
cp "$tree/public-key.pem" "$root/etc/apk/keys/"
arch=$(sed -n 's/^CONFIG_TARGET_ARCH_PACKAGES="\(.*\)"$/\1/p' "$tree/.config")
test -n "$arch"
"$tree/scripts/wave7/host/verify-wave7-apk-signatures.sh" "$tree" "$root" "$work" "$package"
options=(--root "$root" --arch "$arch" --network=no --logfile=no --repositories-file /dev/null --allow-untrusted)
"$apk" "${options[@]}" add --usermode --initdb --no-scripts "$libc" "$libgcc" "$package"
# Package installation must never initialize or own the installation journal.
journal="$root/overlay/persistent/wireless-redox-dfs"
[[ ! -e "$root/overlay/persistent" && ! -L "$root/overlay/persistent" ]]
[[ ! -e "$root/etc/wireless-redox-dfs" && ! -L "$root/etc/wireless-redox-dfs" ]]
mkdir -p "$root/overlay"
mkdir -m 700 "$root/overlay/persistent"
binary="$root/usr/sbin/wireless-dfs-store"
loader="$root/lib/ld-musl-aarch64.so.1"
test -x "$binary" && test -x "$loader"
llvm-readelf -h "$binary" > "$work/elf"
rg -q 'Machine:.*AArch64' "$work/elf"
llvm-readelf -d "$binary" > "$work/needed"
rg -q 'Shared library: \[libc.so\]' "$work/needed"
if rg -q 'libstd-' "$work/needed"; then
    echo 'Unexpected shared Rust runtime dependency' >&2
    exit 1
fi
run_target() {
    qemu-aarch64 -L "$root" "$loader" --library-path "$root/lib:$root/usr/lib" "$binary" "$@"
}
first=01010101010101010101010101010101
second=02020202020202020202020202020202
run_target install "$first" "$journal"
run_target install "$second" "$journal"
[[ $(stat -c %a "$journal") == 700 ]]
for name in "$first" "$second" .lock; do
    [[ -f "$journal/$name" && $(stat -c %a "$journal/$name") == 600 ]]
done
sha256sum "$journal/$first" "$journal/$second" > "$work/journals.sha256"
"$apk" "${options[@]}" del --no-scripts wireless-dfs-store
[[ ! -e "$binary" ]]
sha256sum -c "$work/journals.sha256"
"$apk" "${options[@]}" add --usermode --no-scripts "$package"
sha256sum -c "$work/journals.sha256"
# Explicit relocation must change only the selected journal.
run_target install "$first" "$journal"
if sha256sum -c "$work/journals.sha256" --status; then
    echo 'Explicit installation reset did not change journal' >&2
    exit 1
fi
tail -1 "$work/journals.sha256" | sha256sum -c -
echo WAVE7_REAL_DFS_STORE_APK_LIFECYCLE_PASS
