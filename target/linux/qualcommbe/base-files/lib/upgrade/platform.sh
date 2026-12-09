#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Acer Wave 7: UBI0 has [wifi_fw, kernel, ubi_rootfs].
# UBI1 has vendor rootfs_data and our openwrt_data overlay.
# This same-slot upgrader modifies ONLY ubi0/kernel and ubi0/ubi_rootfs.
# Factory/vendor -> OpenWrt uses a different, supervised flash path.

WAVE7_UPGRADE_DIR=sysupgrade-acer_wave7
WAVE7_KERNEL=/dev/ubi0_1
WAVE7_ROOTFS=/dev/ubi0_2
RAMFS_COPY_BIN="$RAMFS_COPY_BIN /usr/sbin/ubiblock mktemp ln readlink"

wave7_volume_matches() {
	local dir="/sys/class/ubi/$1"

	[ -r "$dir/name" ] || return 1
	[ "$(cat "$dir/name")" = "$2" ] || return 1
	[ "$(cat "$dir/type")" = "$3" ] || return 1
	[ -r "$dir/reserved_ebs" ] && [ -r "$dir/usable_eb_size" ]
}

wave7_check_layout() {
	local rootfs_mtd overlay_mtd

	rootfs_mtd=$(find_mtd_index rootfs)
	overlay_mtd=$(find_mtd_index rootfs_overlay)
	[ -n "$rootfs_mtd" ] && [ -n "$overlay_mtd" ] || return 1
	[ "$(cat /sys/class/ubi/ubi0/mtd_num 2>/dev/null)" = "$rootfs_mtd" ] || return 1
	[ "$(cat /sys/class/ubi/ubi1/mtd_num 2>/dev/null)" = "$overlay_mtd" ] || return 1

	wave7_volume_matches ubi0_0 wifi_fw static || return 1
	wave7_volume_matches ubi0_1 kernel static || return 1
	wave7_volume_matches ubi0_2 ubi_rootfs dynamic || return 1
	wave7_volume_matches ubi1_0 rootfs_data dynamic || return 1
	wave7_volume_matches ubi1_1 openwrt_data dynamic || return 1
	[ -c "$WAVE7_KERNEL" ] && [ -c "$WAVE7_ROOTFS" ]
}

wave7_check_tar() {
	local image="$1"
	local entries control

	[ -f "$image" ] || return 1
	entries=$(tar tf "$image") || return 1
	[ "$entries" = "sysupgrade-acer_wave7/
sysupgrade-acer_wave7/CONTROL
sysupgrade-acer_wave7/kernel
sysupgrade-acer_wave7/root" ] || return 1
	control=$(tar xOf "$image" "$WAVE7_UPGRADE_DIR/CONTROL") || return 1
	[ "$control" = BOARD=acer_wave7 ]
}

wave7_check_image_payload() {
	local image="$1"
	local kernel_size root_size kernel_capacity root_capacity
	local kernel_magic root_magic

	wave7_check_tar "$image" || return 1
	wave7_check_layout || return 1

	kernel_size=$(tar xOf "$image" "$WAVE7_UPGRADE_DIR/kernel" | wc -c) || return 1
	root_size=$(tar xOf "$image" "$WAVE7_UPGRADE_DIR/root" | wc -c) || return 1
	kernel_capacity=$(($(cat /sys/class/ubi/ubi0_1/reserved_ebs) *
			   $(cat /sys/class/ubi/ubi0_1/usable_eb_size))) || return 1
	root_capacity=$(($(cat /sys/class/ubi/ubi0_2/reserved_ebs) *
			 $(cat /sys/class/ubi/ubi0_2/usable_eb_size))) || return 1
	[ "$kernel_size" -gt 0 ] && [ "$root_size" -gt 0 ] || return 1
	[ "$kernel_size" -le "$kernel_capacity" ] || return 1
	[ "$root_size" -le "$root_capacity" ] || return 1

	kernel_magic=$(tar xOf "$image" "$WAVE7_UPGRADE_DIR/kernel" |
		       dd bs=4 count=1 2>/dev/null | hexdump -v -e '4/1 "%02x"') || return 1
	root_magic=$(tar xOf "$image" "$WAVE7_UPGRADE_DIR/root" |
		     dd bs=4 count=1 2>/dev/null | hexdump -v -e '4/1 "%02x"') || return 1
	[ "$kernel_magic" = d00dfeed ] && [ "$root_magic" = 68737173 ]
}

wave7_check_running_system() {
	[ "$(board_name)" = acer,wave7 ] || return 1
	[ -e /tmp/wave7-keep-boot ] || return 1
	grep -q ' root=/dev/ubiblock0_2 ' /proc/cmdline || return 1
	grep -q ' - ubifs ubi1:openwrt_data ' /proc/self/mountinfo || return 1
	[ "$(fw_printenv -n bootfail 2>/dev/null)" = 0 ]
}

platform_check_image() {
	wave7_check_running_system || {
		echo "Wave 7: upgrade requires accepted NAND OpenWrt boot" >&2
		return 1
	}
	wave7_check_image_payload "$1" || {
		echo "Wave 7: unrecognized image or unexpected UBI volume layout" >&2
		return 1
	}
	return 0
}

platform_pre_upgrade() {
	# Called before switching to ramfs; arm factory APPSBL fallback.
	platform_check_image "$1" || exit 1
	if [ -n "${UPGRADE_BACKUP:-}" ] && ! wave7_upgrade_check_backup "$UPGRADE_BACKUP"; then
		echo "wave7-upgrade: invalid configuration backup" >&2
		exit 1
	fi
	fw_setenv bootfail 4 || exit 1
	[ "$(fw_printenv -n bootfail 2>/dev/null)" = 4 ] || exit 1
	echo "wave7-upgrade: bootfail armed" > /dev/kmsg
}

# Read the actual mount table, not a pathname prefix or the vendor
# partition. Before mounting, neither the selected volume nor the private
# mountpoint may already be mounted. Afterwards require its full writable
# root and no alias, stacked mount, or mounted subtree.
wave7_upgrade_overlay_mount() {
	awk -v target="$1" -v mounted="$2" '
		function opt(opts, key) { return index("," opts ",", "," key ",") != 0 }
		{
			for (i = 7; i <= NF && $i != "-"; i++);
			if (i + 3 > NF) { bad = 1; next }
			fs = $(i+1); source = $(i+2); opts = $(i+3)
			ours = fs == "ubifs" && (source == "ubi1:openwrt_data" ||
				(opt(opts, "ubi=1") && opt(opts, "vol=1")))
			if ($5 == target) {
				count++
				if (!ours || $4 != "/" || !opt($6, "rw") ||
				    !opt(opts, "rw") || source != "ubi1:openwrt_data" ||
				    !opt(opts, "ubi=1") || !opt(opts, "vol=1"))
					bad = 1
			} else if (ours || index($5, target "/") == 1) {
				bad = 1
			}
		}
		END { exit (bad || count != mounted) }
	' "$3"
}

# OpenWrt restores an ordinary config archive, not the live installation
# state. Reject archive members under the actual overlay mount, including
# accidentally exported journal history.
wave7_upgrade_check_backup() (
	set -o pipefail
	[ -f "$1" ] && [ ! -L "$1" ] && tar tzf "$1" | awk '
		{
			n = split($0, part, "/"); top = ""
			for (i = 1; i <= n; i++) {
				if (part[i] == "..") bad = 1
				if (part[i] != "" && part[i] != "." && top == "")
					top = part[i]
			}
			if (top == "overlay") bad = 1
		}
		END { exit bad ? 1 : 0 }
	'
)

# Use the same on-disk reset state as fstools. Once the backup is durable,
# mark pending before clearing upper/work, so power loss during cleanup
# still causes the normal recovery path. Clear those two directories here
# so stale upperdir extroot configuration cannot preempt recovery at boot.
# The separate top-level persistent/ installation state is never touched.
wave7_upgrade_stage_config() (
	local root="$1" backup="$2" tmp=""
	umask 077
	trap '[ -z "$tmp" ] || rm -f -- "$tmp"' EXIT
	[ ! -e "$root/sysupgrade.tgz" ] && [ ! -L "$root/sysupgrade.tgz" ] ||
		{ [ -f "$root/sysupgrade.tgz" ] && [ ! -L "$root/sysupgrade.tgz" ]; } ||
		return 1
	[ ! -e "$root/.fs_state" ] || [ -L "$root/.fs_state" ] || return 1

	if [ -n "$backup" ]; then
		wave7_upgrade_check_backup "$backup" || return 1
		tmp=$(mktemp "$root/.sysupgrade.XXXXXXXX") || return 1
		cp "$backup" "$tmp" || return 1
		sync || return 1
		mv -f "$tmp" "$root/sysupgrade.tgz" || return 1
		tmp=""
	else
		rm -f "$root/sysupgrade.tgz" || return 1
	fi
	sync || return 1
	rm -f "$root/.fs_state" || return 1
	ln -s 1 "$root/.fs_state" || return 1
	sync || return 1

	rm -rf -- "$root/upper" "$root/work" || return 1
	sync || return 1
)

wave7_upgrade_prepare_overlay() (
	local target="$1" backup="$2" mountinfo="$3"
	wave7_upgrade_overlay_mount "$target" 0 "$mountinfo" || return 1
	umask 077
	mkdir "$target" || return 1
	if ! mount -t ubifs -o rw,noatime ubi1:openwrt_data "$target"; then
		rmdir "$target"
		return 1
	fi
	local result=0
	if ! wave7_upgrade_overlay_mount "$target" 1 "$mountinfo" ||
	   ! wave7_upgrade_stage_config "$target" "$backup"; then
		result=1
	fi
	umount "$target" || return 1
	rmdir "$target" || return 1
	return "$result"
)

platform_do_upgrade() {
	local image="$1"
	local kernel_image=/tmp/wave7-new-kernel.itb
	local root_image=/tmp/wave7-new-root.squashfs
	local kernel_len root_len

	# Called after pivoting to the RAM root. Keep the existing UBI1 volumes.
	wave7_check_image_payload "$image" || exit 1
	[ "$(fw_printenv -n bootfail 2>/dev/null)" = 4 ] || exit 1

	tar xOf "$image" "$WAVE7_UPGRADE_DIR/root" > "$root_image" || exit 1
	tar xOf "$image" "$WAVE7_UPGRADE_DIR/kernel" > "$kernel_image" || exit 1
	root_len=$(wc -c < "$root_image")
	kernel_len=$(wc -c < "$kernel_image")
	[ "$root_len" -gt 0 ] && [ "$kernel_len" -gt 0 ] || exit 1
	[ "$(dd if="$root_image" bs=4 count=1 2>/dev/null |
		hexdump -v -e '4/1 "%02x"')" = 68737173 ] || exit 1
	[ "$(dd if="$kernel_image" bs=4 count=1 2>/dev/null |
		hexdump -v -e '4/1 "%02x"')" = d00dfeed ] || exit 1

	# /rom must have been unmounted before releasing its ubiblock device.
	if grep -q ' /rom ' /proc/self/mountinfo; then
		echo "wave7-upgrade: root is still mounted; refusing write" >&2
		exit 1
	fi
	# Honor the actual sysupgrade backup contract. The original upper/work
	# cannot be reused with a new immutable root (especially a new radio
	# owner). UBI1 stays allocated; only the ordinary configuration resets.
	if ! wave7_upgrade_prepare_overlay /tmp/wave7-upgrade-overlay "${UPGRADE_BACKUP:-}" /proc/self/mountinfo; then
		echo "wave7-upgrade: configuration overlay preparation failed" >&2
		exit 1
	fi

	ubiblock -r "$WAVE7_ROOTFS" || exit 1

	# Update existing volumes IN PLACE; do not create/remove any UBI
	# volumes and do not touch the vendor's wifi_fw or rootfs_data.
	ubiupdatevol "$WAVE7_ROOTFS" -s "$root_len" "$root_image" || exit 1
	ubiupdatevol "$WAVE7_KERNEL" -s "$kernel_len" "$kernel_image" || exit 1

	echo "wave7-upgrade: kernel and rootfs committed" > /dev/kmsg
	sync
	return 0
}
