#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
set -eu
repo=$(git rev-parse --show-toplevel)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
# shellcheck source=/dev/null
. "$repo/target/linux/qualcommbe/ipq53xx/base-files/lib/functions/wave7-native-radio.sh"
# shellcheck source=/dev/null
. "$repo/package/utils/wireless-dfs-store/files/wireless-dfs-store.init"
reject() {
    if "$@"; then
        echo 'Unexpected persistent storage admission' >&2
        exit 1
    fi
}
cat > "$work/mountinfo" <<'MOUNTS'
13 24 254:0 / /rom ro,relatime - squashfs /dev/root ro,errors=continue
21 24 0:21 / /overlay rw,noatime - ubifs ubi1:openwrt_data rw,assert=read-only,ubi=1,vol=1
24 1 0:22 / / rw,noatime - overlay overlayfs:/overlay rw,lowerdir=/,upperdir=/overlay/upper,workdir=/overlay/work,xino=off
MOUNTS
printf 'root=mtd:ubi_rootfs root=/dev/ubiblock0_2\n' > "$work/nand"
printf 'root=/dev/ubiblock0_2 root=/dev/ram0\n' > "$work/ram"
wave7_dfs_storage_mount_ready "$work/nand" "$work/mountinfo"
reject wave7_dfs_storage_mount_ready "$work/ram" "$work/mountinfo"
for replacement in 's@ubi1:openwrt_data@ubi1:rootfs_data@' \
    's@/overlay rw@/overlay ro@' 's@ubi1:openwrt_data rw@ubi1:openwrt_data ro@' \
    's@/ /overlay rw@/other /overlay rw@'; do
    sed "$replacement" "$work/mountinfo" > "$work/bad"
    reject wave7_dfs_storage_mount_ready "$work/nand" "$work/bad"
done
printf '99 21 0:42 / /overlay/persistent rw - tmpfs tmpfs rw\n' > "$work/extra"
cat "$work/mountinfo" "$work/extra" > "$work/bad"
reject wave7_dfs_storage_mount_ready "$work/nand" "$work/bad"
sed 's@/overlay/persistent@/overlay/persistent/wireless-redox-dfs@' "$work/extra" > "$work/bad-child"
cat "$work/mountinfo" "$work/bad-child" > "$work/bad"
reject wave7_dfs_storage_mount_ready "$work/nand" "$work/bad"
cp "$work/mountinfo" "$work/bad"
sed -n '/ \/overlay /p' "$work/mountinfo" >> "$work/bad"
reject wave7_dfs_storage_mount_ready "$work/nand" "$work/bad"
# Actual directory permission and symlink tests run in a disposable root.
mkdir "$work/overlay"
wave7_dfs_storage_directory_ready "$work/overlay"
test "$(stat -c '%u:%a' "$work/overlay/persistent")" = 0:700
mkdir -m 700 "$work/overlay/persistent/wireless-redox-dfs"
printf 'journal\n' > "$work/overlay/persistent/wireless-redox-dfs/key"
wave7_dfs_storage_directory_ready "$work/overlay"
test "$(cat "$work/overlay/persistent/wireless-redox-dfs/key")" = journal
chmod 777 "$work/overlay/persistent"
reject wave7_dfs_storage_directory_ready "$work/overlay"
chmod 700 "$work/overlay/persistent"
chown 1234 "$work/overlay/persistent"
reject wave7_dfs_storage_directory_ready "$work/overlay"
chown 0 "$work/overlay/persistent"
mv "$work/overlay/persistent/wireless-redox-dfs" "$work/old-journal"
ln -s "$work/old-journal" "$work/overlay/persistent/wireless-redox-dfs"
reject wave7_dfs_storage_directory_ready "$work/overlay"
rm "$work/overlay/persistent/wireless-redox-dfs"
mv "$work/overlay/persistent" "$work/old-parent"
ln -s "$work/old-parent" "$work/overlay/persistent"
reject wave7_dfs_storage_directory_ready "$work/overlay"
test "$(cat "$work/old-journal/key")" = journal
echo WAVE7_DFS_STORAGE_ADMISSION_PASS
