#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Actual platform upgrade preparation over a private fixture filesystem.
# Only mount/unmount and injected I/O failures are substituted.
set -euo pipefail
repo=$(git rev-parse --show-toplevel)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# shellcheck disable=SC2034
RAMFS_COPY_BIN=
# shellcheck source=/dev/null
source "$repo/target/linux/qualcommbe/base-files/lib/upgrade/platform.sh"
volume="$work/volume"
target="$work/mount"
mountinfo="$work/mountinfo"
backup="$work/backup.tgz"
events="$work/events"
mode=normal
printf '%s\n' '24 1 0:22 / / rw,noatime - tmpfs tmpfs rw' > "$work/ram.mountinfo"
prepare() {
    rm -rf "$volume" "$target" "$work/config"
    mkdir -p "$volume/upper/etc/config" "$volume/work" "$volume/persistent/wireless-redox-dfs" "$work/config/etc/config"
    printf 'old firmware configuration\n' > "$volume/upper/etc/config/wireless"
    printf 'stale package data\n' > "$volume/upper/installed"
    printf 'ordinary working data\n' > "$volume/work/stale"
    printf 'stable installation history\n' > "$volume/persistent/wireless-redox-dfs/journal"
    printf 'previous backup\n' > "$volume/sysupgrade.tgz"
    printf 'replacement configuration\n' > "$work/config/etc/config/wireless"
    ln -s 2 "$volume/.fs_state"
    tar czf "$backup" -C "$work/config" etc
    cp "$work/ram.mountinfo" "$mountinfo"
    : > "$events"
    mode=normal
}
mount() {
    [[ "$*" == "-t ubifs -o rw,noatime ubi1:openwrt_data $target" ]]
    printf 'mount\n' >> "$events"
    [[ "$mode" != mount-failure ]] || return 1
    rmdir "$target"
    mv "$volume" "$target"
    local root=/ opts=rw,noatime source=ubi1:openwrt_data super=rw,assert=read-only,ubi=1,vol=1
    case "$mode" in
        read-only) opts=ro,noatime;;
        wrong-source) source=ubi1:rootfs_data; super=rw,ubi=1,vol=0;;
        subtree) root=/upper;;
    esac
    printf '21 24 0:21 %s %s %s shared:7 - ubifs %s %s\n' "$root" "$target" "$opts" "$source" "$super" >> "$mountinfo"
    if [[ "$mode" == stacked ]]; then
        printf '99 24 0:99 / %s rw - tmpfs tmpfs rw\n' "$target" >> "$mountinfo"
    elif [[ "$mode" == child-mount ]]; then
        printf '99 24 0:99 / %s/upper rw - tmpfs tmpfs rw\n' "$target" >> "$mountinfo"
    fi
}
umount() {
    [[ "$*" == "$target" ]]
    printf 'umount\n' >> "$events"
    [[ "$mode" != unmount-failure ]] || return 1
    mv "$target" "$volume"
    mkdir "$target"
    cp "$work/ram.mountinfo" "$mountinfo"
}
# The real ordering is observable: failure before the durable pending
# marker leaves old upper/work; failure after it cannot permit flashing.
sync() {
    printf 'sync\n' >> "$events"
    if [[ "$mode" == first-sync-failure ]]; then return 1; fi
    if [[ "$mode" == pending-sync-failure && $(readlink "$target/.fs_state") == 1 ]]; then return 1; fi
    command sync
}
preserved() {
    [[ "$(cat "$volume/persistent/wireless-redox-dfs/journal")" == 'stable installation history' ]]
}
unchanged() {
    preserved
    [[ $(readlink "$volume/.fs_state") == 2 ]]
    [[ -f "$volume/upper/etc/config/wireless" && -f "$volume/work/stale" ]]
    [[ "$(cat "$volume/sysupgrade.tgz")" == 'previous backup' ]]
}
cleared() {
    preserved
    [[ $(readlink "$volume/.fs_state") == 1 ]]
    [[ ! -e "$volume/upper" && ! -e "$volume/work" && ! -e "$target" ]]
}
reject() {
    if wave7_upgrade_prepare_overlay "$target" "$1" "$mountinfo"; then
        echo "unexpected upgrade preparation: $mode" >&2
        exit 1
    fi
}
# No config preservation: old upper, work and backup all disappear.
prepare
wave7_upgrade_prepare_overlay "$target" "" "$mountinfo"
cleared
[[ ! -e "$volume/sysupgrade.tgz" ]]
# Standard and explicitly supplied config archives use the same path.
prepare
wave7_upgrade_prepare_overlay "$target" "$backup" "$mountinfo"
cleared
cmp "$backup" "$volume/sysupgrade.tgz"
[[ $(stat -c %a "$volume/sysupgrade.tgz") == 600 ]]
tar xOzf "$volume/sysupgrade.tgz" etc/config/wireless | grep -Fxq 'replacement configuration'
# Invalid archives and archived live installation state must not change anything.
prepare
printf invalid > "$backup"
reject "$backup"
unchanged
prepare
mkdir -p "$work/config/overlay/persistent"
printf 'stale journal\n' > "$work/config/overlay/persistent/journal"
tar czf "$backup" -C "$work/config" .
reject "$backup"
unchanged
# Correct volume is never mounted twice, even via its device path alias.
prepare
printf '21 24 0:21 / /overlay rw - ubifs /dev/ubi1_1 rw,ubi=1,vol=1\n' >> "$mountinfo"
reject "$backup"
unchanged
[[ ! -s "$events" ]]
for failure in mount-failure read-only wrong-source subtree stacked child-mount first-sync-failure; do
    prepare
    mode=$failure
    reject "$backup"
    unchanged
done
# Once the backup is published and pending is visible, the next boot
# must recover even if we fail before clearing the old configuration.
prepare
mode=pending-sync-failure
reject "$backup"
preserved
[[ $(readlink "$volume/.fs_state") == 1 ]]
[[ -f "$volume/upper/etc/config/wireless" ]]
cmp "$backup" "$volume/sysupgrade.tgz"
prepare
mode=unmount-failure
reject "$backup"
[[ -d "$target/persistent" && ! -e "$target/upper" ]]
cmp "$backup" "$target/sysupgrade.tgz"
echo WAVE7_UPGRADE_OVERLAY_PASS
