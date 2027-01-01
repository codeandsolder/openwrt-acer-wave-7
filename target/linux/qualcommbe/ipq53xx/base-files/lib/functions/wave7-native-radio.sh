# SPDX-License-Identifier: GPL-2.0-only
# Wave7 native radio boot qualification. Only the explicit production
# package may install the immutable image policy marker. Readiness is
# read-only; startup performs exactly one explicit module insertion.
wave7_native_radio_root_for_cmdline() {
	# Linux uses the last root= argument, including a board DT override
	# of an earlier bootloader value.
	printf '%s\n' "$1" | awk '{
		for (i = 1; i <= NF; i++)
			if ($i ~ /^root=/) root = substr($i, 6)
	} END { print root }'
}

wave7_native_radio_marker_for_cmdline() {
	local root
	root=$(wave7_native_radio_root_for_cmdline "$1") || return 1
	# The persistent overlay must not select a different module than the
	# immutable image. The initramfs has no separate /rom.
	case "$root" in
		/dev/ram0) printf '%s\n' /etc/wave7/native-radio-policy ;;
		*) printf '%s\n' /rom/etc/wave7/native-radio-policy ;;
	esac
}

wave7_native_radio_marker() {
	local cmdline
	cmdline=$(cat /proc/cmdline) || return 1
	wave7_native_radio_marker_for_cmdline "$cmdline"
}

wave7_native_radio_policy() {
	local marker="$1" module layout extra rest
	[ -f "$marker" ] && [ ! -L "$marker" ] || return 1
	[ "$(wc -l < "$marker")" -eq 1 ] || return 1
	{
		IFS=" " read -r module layout extra || return 1
		[ -z "$extra" ] || return 1
		# Reject a second line even if it is not newline-terminated.
		if IFS= read -r rest || [ -n "$rest" ]; then
			return 1
		fi
	} < "$marker"
	case "$module" in
		''|*[!a-zA-Z0-9_]*|ath|ath12k|ath12k_wifi7|cfg80211|mac80211|*_test|*_probe) return 1 ;;
		wireless_?*_native) ;;
		*) return 1 ;;
	esac
	case "$layout" in separate|group) ;; *) return 1 ;; esac
	printf '%s %s\n' "$module" "$layout"
}


# A diagnostic marker or any coldboot command-line argument expresses
# diagnostic intent. A mismatched pair must never become stock or
# ordinary autonomous startup. Validate the *effective* kernel args
# because the bootloader may prepend its own root= setting.
wave7_native_coldboot_intent() {
	local marker="$1" cmdline="$2" policy
	policy=$(wave7_native_radio_policy "$marker") || policy=''
	[ "${policy% *}" != wireless_ath12k_coldboot_native ] || return 0
	printf '%s\n' "$cmdline" | awk '{
		for (i=1; i<=NF; i++) if ($i ~ /^wave7\.coldboot(=|$)/) found=1
	} END {exit !found}'
}

wave7_native_coldboot_valid() {
	local marker="$1" cmdline="$2"
	[ "$(wave7_native_radio_policy "$marker")" = 'wireless_ath12k_coldboot_native separate' ] || return 1
	printf '%s\n' 'wireless_ath12k_coldboot_native separate' | cmp -s - "$marker" || return 1
	printf '%s\n' "$cmdline" | awk '{
		for (i=1; i<=NF; i++) {
			if ($i ~ /^root=/) root=$i
			if ($i ~ /^rdinit=/) init=$i
			if ($i ~ /^panic=/) panic=$i
			if ($i ~ /^ubi\.no_autoattach=/) ubi=$i
			if ($i ~ /^wave7\.coldboot(=|$)/) {cold=$i; count++}
			if ($i ~ /^(wave7\.autoprobe|wave7\.defer_wifi|reboot)(=|$)/) bad=1
		}
	} END {exit (bad || count != 1 || cold != "wave7.coldboot=1" ||
		root != "root=/dev/ram0" || init != "rdinit=/init" ||
		panic != "panic=0" || ubi != "ubi.no_autoattach=1")}'
}


# Reserve the only permitted startup attempt in this running RAM image.
# The caller has already checked the external physical reset witness.
# Kernel watchdog absence is necessary, not a physical disarm witness.
wave7_native_coldboot_sysfs_readonly() {
	# Check both mount and superblock access, all visible sysfs aliases,
	# and the actual /sys root. A read-only bind of a writable superblock
	# cannot protect the other platform/remoteproc control paths.
	awk '
		function readonly(options) {return ("," options ",") ~ /,ro,/}
		{
			for (i=7; i<=NF && $i!="-"; i++) {}
			if (i+3!=NF) {bad=1; next}
			type=$(i+1)
			if (type=="debugfs" || type=="tracefs") bad=1
			if (type=="sysfs") {
				if ($4=="/" && $5=="/sys") root++
				if (!readonly($6) || !readonly($(i+3))) bad=1
			} else if ($5=="/sys") bad=1
		}
		END {exit (bad || root!=1)}
	' "$1"
}

wave7_native_coldboot_unexposed() {
	local marker="$1" cmdline="$2" sys="$3" ready="$4" hard_pid="$5" attempt="$6" watchdog
	wave7_native_coldboot_valid "$marker" "$cmdline" || return 1
	[ -f "$ready" ] && [ ! -L "$ready" ] || return 1
	[ ! -e "$hard_pid" ] && [ ! -L "$hard_pid" ] || return 1
	[ ! -e "$attempt" ] && [ ! -L "$attempt" ] || return 1
	for watchdog in "$sys/class/watchdog/"watchdog*; do
		[ ! -e "$watchdog" ] && [ ! -L "$watchdog" ] || return 1
	done
}

# Network configuration runs asynchronously after the network init script.
# Require the actual wired devices and configured management address, not
# physical carrier (the image must also boot with the cable disconnected).
wave7_native_coldboot_wired_ready() {
	local sys="$1" addresses
	[ -d "$sys/class/net/lan" ] && [ -d "$sys/class/net/br-lan" ] || return 1
	addresses=$(ip -4 -o addr show dev br-lan scope global) || return 1
	[ -n "$addresses" ]
}

# Late boot policy: perform the one-way sysfs seal only after the wired
# providers are ready and before any possible diagnostic radio exposure.
# Keep the independent admission check read-only and do not reserve an
# attempt or load a module here.
wave7_native_coldboot_seal() {
	local marker="$1" cmdline="$2" sys="$3" panic_file="$4"
	local ready="$5" hard_pid="$6" mountinfo="$7" attempt="$8"
	wave7_native_coldboot_unexposed "$marker" "$cmdline" "$sys" "$ready" "$hard_pid" "$attempt" || return 1
	wave7_native_coldboot_wired_ready "$sys" || return 1
	wave7_native_radio_check "$sys" wireless_ath12k_coldboot_native offline separate || return 1
	printf '0\n' > "$panic_file" || return 1
	[ "$(cat "$panic_file")" = 0 ] || return 1
	if ! wave7_native_coldboot_sysfs_readonly "$mountinfo"; then
		mount -o remount,ro,nosuid,nodev,noexec "$sys" || return 1
	fi
	wave7_native_coldboot_sysfs_readonly "$mountinfo"
}

wave7_native_coldboot_admit() {
	local marker="$1" cmdline="$2" sys="$3" panic_file="$4"
	local ready="$5" hard_pid="$6" mountinfo="$7" attempt="$8"
	wave7_native_coldboot_unexposed "$marker" "$cmdline" "$sys" "$ready" "$hard_pid" "$attempt" || return 1
	[ "$(cat "$panic_file")" = 0 ] || return 1
	wave7_native_coldboot_sysfs_readonly "$mountinfo" || return 1
	mkdir "$attempt"
}

wave7_native_radio_no_autoload() {
	local etc="$1" dir file
	for dir in "$etc/modules.d" "$etc/modules-boot.d"; do
		for file in "$dir/"*; do
			[ -e "$file" ] || [ -L "$file" ] || continue
			[ -f "$file" ] && [ -r "$file" ] || return 1
			awk '
				{ name = $1; gsub(/-/, "_", name) }
				name ~ /^(ath|ath12k|ath12k_wifi7|cfg80211|mac80211)$/ || name ~ /^wireless_/ { bad = 1 }
				END { exit bad ? 1 : 0 }
			' "$file" || return 1
		done
	done
}

wave7_native_radio_compatible() {
	local node="$1" compatible="$2"
	[ -r "$node/compatible" ] || return 1
	tr '\000' '\n' < "$node/compatible" | grep -Fxq "$compatible"
}

wave7_native_radio_platform() {
	local sys="$1" compatible="$2" dev found=''
	for dev in "$sys/bus/platform/devices/"*; do
		[ -d "$dev" ] || continue
		wave7_native_radio_compatible "$dev/of_node" "$compatible" || continue
		[ -z "$found" ] || return 1
		found=$(readlink -f "$dev") || return 1
	done
	[ -n "$found" ] || return 1
	printf '%s\n' "$found"
}

wave7_native_radio_of_processor() {
	local sys="$1" node="$2" proc found='' actual
	for proc in "$sys/class/remoteproc/"*; do
		[ -d "$proc" ] || continue
		[ -L "$proc/device/of_node" ] || continue
		actual=$(readlink -f "$proc/device/of_node") || return 1
		[ "$actual" = "$node" ] || continue
		[ -z "$found" ] || return 1
		found=$proc
	done
	[ -n "$found" ] || return 1
	printf '%s\n' "$found"
}

wave7_native_coldboot_processor_sealed() {
	local proc="$1" attr read_only_attr
	[ ! -e "$proc/dev" ] && [ ! -L "$proc/dev" ] || return 1
	[ "$(cat "$proc/recovery")" = disabled ] || return 1
	for attr in recovery coredump firmware state; do
		read_only_attr=$(find "$proc/$attr" -type f -perm 0444 -print) || return 1
		[ "$read_only_attr" = "$proc/$attr" ] || return 1
	done
}

wave7_native_radio_child() {
	local sys="$1" dev="$2" compatible="$3" proc node found='' bytes
	# DT phandles are big-endian cells. Compare bytes, not host integers.
	bytes=$(wc -c < "$dev/of_node/qcom,rproc") || return 1
	[ "$bytes" -eq 4 ] || return 1
	for proc in "$sys/class/remoteproc/"*; do
		[ -d "$proc" ] || continue
		node="$proc/device/of_node"
		wave7_native_radio_compatible "$node" "$compatible" || continue
		[ -r "$node/phandle" ] || continue
		cmp -s "$dev/of_node/qcom,rproc" "$node/phandle" || continue
		[ -z "$found" ] || return 1
		found=$(readlink -f "$node") || return 1
	done
	[ -n "$found" ] || return 1
	printf '%s\n' "$found"
}

# The native module namespace is exclusive, including future diagnostic
# or physical modules. Do not maintain a list of today's probe names.
wave7_native_radio_exclusive() {
	local sys="$1" module="$2" name path
	for name in ath ath12k ath12k_wifi7 cfg80211 mac80211; do
		[ ! -e "$sys/module/$name" ] || return 1
	done
	for path in "$sys/module/"wireless_*; do
		[ -e "$path" ] || continue
		[ "${path##*/}" = "$module" ] || return 1
	done
}

# The group policy is selected only by a driver package qualified to
# publish one WIPHY_RADIOS entry per original physical radio. Inspect the
# actual iw 6.17 rendering, including every distinct index and range.
wave7_native_radio_group_report() {
	awk '
		/^Wiphy / { wiphys++; radio_section = 0; next }
		$0 == "\tSupported wiphy radios:" { radio_section = 1; have_index = 0; next }
		radio_section && /^\t\t\* Idx [0-9]+:$/ {
			index_text = $3
			sub(/:$/, "", index_text)
			index_number = index_text + 0
			if (index_number > 4294967295 || seen[index_number]++) bad = 1
			current = index_number
			have_index = 1
			next
		}
		radio_section && /^\t\t\tFrequency Range: / {
			if (!have_index || NF != 7 ||
			    $3 !~ /^[0-9]+$/ || $4 != "MHz" || $5 != "-" ||
			    $6 !~ /^[0-9]+$/ || $7 != "MHz" ||
			    $3 + 0 <= 0 || $6 + 0 < $3 + 0) bad = 1
			else ranges[current]++
			next
		}
		radio_section && /<failed to parse>/ { bad = 1 }
		radio_section && /^\t[^\t]/ { radio_section = 0; have_index = 0 }
		END {
			for (i in seen) {
				radios++
				if (!ranges[i]) bad = 1
			}
			exit (bad || wiphys != 1 || radios != 2)
		}
	'
}

# State is offline before the one-shot probe, running after. Derive
# UserPD identities from each original platform node, never remoteprocN.
# The separate policy requires a real wiphy under each physical chip.
# Group mode additionally requires exact two-member native radio reporting.
wave7_native_radio_check() {
	local sys="$1" module="$2" state="$3" layout="$4"
	local ipq qcn pd1 pd2 root proc phy parent owner name report provider
	local ipq_phy=0 qcn_phy=0 count=0
	case "$state" in offline|running) ;; *) return 1 ;; esac
	case "$layout" in separate|group) ;; *) return 1 ;; esac
	wave7_native_radio_exclusive "$sys" "$module" || { echo "competing wireless module loaded"; return 1; }
	ipq=$(wave7_native_radio_platform "$sys" qcom,ipq5332-wifi) || { echo "IPQ5332 platform identity not unique"; return 1; }
	qcn=$(wave7_native_radio_platform "$sys" qcom,qcn6432-wifi) || { echo "QCN6432 platform identity not unique"; return 1; }
	[ "$ipq" != "$qcn" ] || return 1
	pd1=$(wave7_native_radio_child "$sys" "$ipq" qcom,ipq5332-wcss-ahb-mpd) || { echo "IPQ5332 UserPD identity missing or ambiguous"; return 1; }
	pd2=$(wave7_native_radio_child "$sys" "$qcn" qcom,ipq5332-wcss-pcie-mpd) || { echo "QCN6432 UserPD identity missing or ambiguous"; return 1; }
	[ "$pd1" != "$pd2" ] || return 1
	root=${pd1%/*}
	[ "$root" = "${pd2%/*}" ] || { echo "UserPDs do not share the original root"; return 1; }
	wave7_native_radio_compatible "$root" qcom,ipq5332-q6-mpd || return 1
	if [ "$module" = wireless_ath12k_coldboot_native ]; then
		provider="$sys/bus/platform/drivers/qcom-q6-mpd"
		[ -d "$provider" ] &&
			[ ! -e "$provider/bind" ] && [ ! -L "$provider/bind" ] &&
			[ ! -e "$provider/unbind" ] && [ ! -L "$provider/unbind" ] ||
			{ echo "Q6 MPD platform provider permits manual binding or is missing"; return 1; }
	fi
	for name in "$root" "$pd1" "$pd2"; do
		proc=$(wave7_native_radio_of_processor "$sys" "$name") || { echo "remoteproc missing or ambiguous: $name"; return 1; }
		[ "$(cat "$proc/state")" = "$state" ] || { echo "$name is not $state"; return 1; }
		if [ "$module" = wireless_ath12k_coldboot_native ]; then
			wave7_native_coldboot_processor_sealed "$proc" ||
				{ echo "remoteproc control policy is unsealed: $name"; return 1; }
		fi
	done
	if [ "$state" = offline ]; then
		[ ! -e "$sys/module/$module" ] || { echo "native module already loaded"; return 1; }
		{ [ ! -L "$ipq/driver" ] && [ ! -L "$qcn/driver" ]; } || { echo "platform device already bound"; return 1; }
		# No pre-existing nl80211 class owner may be mistaken for ours.
		[ ! -e "$sys/class/ieee80211" ] || { echo "nl80211 class already exists"; return 1; }
		return 0
	fi
	[ -d "$sys/module/$module" ] || { echo "native module missing"; return 1; }
	for parent in "$ipq" "$qcn"; do
		owner=$(readlink -f "$parent/driver/module") || return 1
		[ "$owner" = "$(readlink -f "$sys/module/$module")" ] || { echo "wrong module owner: $parent"; return 1; }
	done
	report=$(iw phy) || { echo "nl80211 wiphy query failed"; return 1; }
	for phy in "$sys/class/ieee80211/"*; do
		[ -d "$phy" ] || continue
		parent=$(readlink -f "$phy/device") || return 1
		case "$parent" in
			"$ipq") ipq_phy=$((ipq_phy + 1)) ;;
			"$qcn") qcn_phy=$((qcn_phy + 1)) ;;
			*) return 1 ;;
		esac
		name=$(cat "$phy/name") || return 1
		[ "$name" = "${phy##*/}" ] || return 1
		printf '%s\n' "$report" | grep -Fxq "Wiphy $name" || return 1
		count=$((count + 1))
	done
	[ "$(printf '%s\n' "$report" | grep -c '^Wiphy ' || :)" -eq "$count" ] || return 1
	case "$layout" in
		separate)
			{ [ "$ipq_phy" -eq 1 ] && [ "$qcn_phy" -eq 1 ]; } ||
				{ echo "expected exactly one wiphy for each original physical radio"; return 1; } ;;
		group)
			if [ "$count" -ne 1 ] ||
			   ! printf '%s\n' "$report" | wave7_native_radio_group_report; then
				echo "missing qualified two-radio group report"
				return 1
			fi ;;
	esac
}

# Explicit marker presence selects this policy even when malformed. A bad
# native marker must never fall back to probing the legacy C driver.
wave7_native_radio_selected() {
	[ -e "$1" ] || [ -L "$1" ]
}

wave7_native_radio_guard() {
	local marker="$1" sys="$2" etc="$3" state="$4" policy module layout
	policy=$(wave7_native_radio_policy "$marker") || return 1
	module=${policy% *}
	layout=${policy##* }
	wave7_native_radio_no_autoload "$etc" || return 1
	wave7_native_radio_check "$sys" "$module" "$state" "$layout"
}

# The immutable package owns both RF manifests. The live DT determines
# which applies; never read the corresponding pins through UBIFS.
wave7_native_radio_rf_band() {
	local sys="$1" qcn id
	qcn=$(wave7_native_radio_platform "$sys" qcom,qcn6432-wifi) || return 1
	id=$(hexdump -v -e '1/1 "%02x"' "$qcn/of_node/qcom,board_id") || return 1
	case "$id" in
		00000053) printf '%s\n' 5g ;;
		00000091) printf '%s\n' 6g ;;
		*) return 1 ;;
	esac
}

# Check the actual firmware-loader search order, not just /rom. A stale
# overlay or higher-priority override must not change the qualified RF
# path or executable firmware while using a valid immutable marker.
wave7_native_radio_verify_firmware() (
	local sys="$1" firmware="$2" release="$3" pins="$4"
	local path custom expected actual nonregular
	[ -r "$sys/module/firmware_class/parameters/path" ] || return 1
	custom=$(cat "$sys/module/firmware_class/parameters/path") || return 1
	[ -z "$custom" ] || { echo "unexpected firmware_class.path"; return 1; }
	for path in "updates/$release" updates "$release"; do
		[ ! -e "$firmware/$path/ath12k" ] && [ ! -L "$firmware/$path/ath12k" ] ||
			{ echo "higher-priority firmware tree: $path"; return 1; }
	done
	[ -d "$firmware/ath12k" ] && [ ! -L "$firmware/ath12k" ] || return 1
	nonregular=$(find "$firmware/ath12k" ! -type d ! -type f -print) || return 1
	[ -z "$nonregular" ] || { echo "nonregular live firmware entry"; return 1; }
	expected=$(printf '%s\n' "$pins" | awk '{print $2}' | LC_ALL=C sort) || return 1
	cd "$firmware/ath12k" || return 1
	actual=$(find . -type f -print) || return 1
	actual=$(printf '%s\n' "$actual" | sed 's@^./@@' | LC_ALL=C sort) || return 1
	[ "$actual" = "$expected" ] || { echo "live firmware file set mismatch"; return 1; }
	printf '%s\n' "$pins" | sha256sum -c - >/dev/null ||
		{ echo "live firmware checksum mismatch"; return 1; }
)

wave7_native_radio_ap_firmware_manifest() {
	local manifest="$1" pin
	[ -f "$manifest" ] && [ ! -L "$manifest" ] || return 1
	pin=$(awk '
		NF==2 && length($1)==64 && $1 !~ /[^0-9a-f]/ && $2=="IPQ5332/hw1.0/wave7-rf-v1.bin" {
			printf "%s  %s\n", $1, $2; found++
		}
		END { if (NR!=1 || found!=1) exit 1 }' "$manifest") || return 1
	printf '%s\n' "$pin" | cmp -s - "$manifest" || return 1
	printf '%s\n' "$pin"
}

wave7_native_radio_firmware_guard() (
	local marker="$1" sys="$2" firmware="$3" release="$4" band manifest pins ap_manifest ap_pin='' ap_helper
	band=$(wave7_native_radio_rf_band "$sys") || { echo "unknown native RF path"; return 1; }
	manifest="${marker%/*}/native-radio-firmware-$band.sha256"
	[ -f "$manifest" ] && [ ! -L "$manifest" ] || { echo "missing immutable RF manifest"; return 1; }
	pins=$(cat "$manifest") || return 1
	ap_manifest="${marker%/*}/native-radio-firmware-ap.sha256"
	if [ -e "$ap_manifest" ] || [ -L "$ap_manifest" ]; then
		[ "$(wave7_native_radio_policy "$marker")" = 'wireless_ath12k_coldboot_native separate' ] || return 1
		ap_pin=$(wave7_native_radio_ap_firmware_manifest "$ap_manifest") || return 1
		pins="$pins
$ap_pin"
	fi
	wave7_native_radio_verify_firmware "$sys" "$firmware" "$release" "$pins" || return 1
	if [ -n "$ap_pin" ]; then
		ap_helper="${marker%/etc/wave7/native-radio-policy}/lib/functions/wave7-native-ap.sh"
		[ -f "$ap_helper" ] && [ ! -L "$ap_helper" ] || return 1
		# shellcheck source=/dev/null
		. "$ap_helper"
		wave7_native_ap_record_layout "$firmware/ath12k/${ap_pin#*  }" "$band" >/dev/null ||
			{ echo "invalid AP RF record for live $band path"; return 1; }
	fi
	printf 'Verified live %s firmware and calibration\n' "$band"
)

# The module loader resolves names in the live /lib/modules/<release>
# tree. Compare the whole current-release closure to the immutable NAND
# image: same release string alone does not establish ABI or file identity.
# Initramfs has no independent lower root; the emitted artifact was
# attested at build time and its local tree must still have valid shape.
wave7_native_radio_module_inventory() (
	local tree="$1" files
	[ -d "$tree" ] && [ ! -L "$tree" ] || return 1
	cd "$tree" || return 1
	files=$(find . ! -type d ! -type f -print) || return 1
	[ -z "$files" ] || return 1
	files=$(find . -type f -print) || return 1
	[ -n "$files" ] || return 1
	printf '%s\n' "$files" | LC_ALL=C sort
)

wave7_native_radio_modules_match() (
	local lower="$1" live="$2" expected actual path
	expected=$(wave7_native_radio_module_inventory "$lower") ||
		{ echo "invalid image kernel module tree"; return 1; }
	[ "$lower" != "$live" ] || return 0
	actual=$(wave7_native_radio_module_inventory "$live") ||
		{ echo "invalid live kernel module tree"; return 1; }
	[ "$actual" = "$expected" ] ||
		{ echo "live kernel module inventory differs"; return 1; }
	# Module paths cannot contain newlines in a real OpenWrt package.
	while IFS= read -r path; do
		if ! { [ -f "$live/$path" ] && [ ! -L "$live/$path" ] &&
			cmp -s "$lower/$path" "$live/$path"; }; then
			echo "live kernel module differs: $path"
			return 1
		fi
	done <<EOF
$expected
EOF
)

# A valid old signature is not the selected image's regulatory database.
# Reject raw higher-priority regulatory files as well as a mismatched
# pair. The native kernel independently authenticates the selected pair.
wave7_native_radio_regdb_match() (
	local lower="$1" live="$2" release="$3" name dir
	for name in regulatory.db regulatory.db.p7s; do
		for dir in "updates/$release" updates "$release"; do
			[ ! -e "$live/$dir/$name" ] && [ ! -L "$live/$dir/$name" ] ||
				{ echo "higher-priority regulatory file: $dir/$name"; return 1; }
		done
		if ! { [ -s "$lower/$name" ] && [ ! -L "$lower/$name" ] &&
			[ -s "$live/$name" ] && [ ! -L "$live/$name" ] &&
			cmp -s "$lower/$name" "$live/$name"; }; then
			echo "live regulatory file differs: $name"
			return 1
		fi
	done
)

wave7_native_radio_payload_guard() (
	local marker="$1" etc="$2" release="$3" module="$4" lower live dir
	lower=${marker%/etc/wave7/native-radio-policy}
	live=${etc%/etc}
	[ "$lower" != "$marker" ] && [ "$live" != "$etc" ] || return 1
	for dir in lib lib/modules lib/firmware; do
		[ -d "$lower/$dir" ] && [ ! -L "$lower/$dir" ] &&
			[ -d "$live/$dir" ] && [ ! -L "$live/$dir" ] || return 1
	done
	[ -s "$lower/lib/modules/$release/$module.ko" ] &&
		[ ! -L "$lower/lib/modules/$release/$module.ko" ] || return 1
	wave7_native_radio_modules_match "$lower/lib/modules/$release" "$live/lib/modules/$release" || return 1
	wave7_native_radio_regdb_match "$lower/lib/firmware" "$live/lib/firmware" "$release"
)

# Shared payload preflight: before procd sees merged autoload lists
# and again just before the only native module insertion. This early
# check must not require physical providers that initialize later.
wave7_native_radio_preflight_payload() {
	local marker="$1" etc="$2" release="$3" policy module
	policy=$(wave7_native_radio_policy "$marker") || { echo "invalid native module policy"; return 1; }
	module=${policy% *}
	wave7_native_radio_no_autoload "$etc" || { echo "unexpected wireless autoload"; return 1; }
	wave7_native_radio_payload_guard "$marker" "$etc" "$release" "$module"
}

wave7_native_radio_preflight() {
	local marker="$1" sys="$2" etc="$3" release="$4" policy module layout
	policy=$(wave7_native_radio_policy "$marker") || return 1
	module=${policy% *}
	layout=${policy##* }
	wave7_native_radio_preflight_payload "$marker" "$etc" "$release" || return 1
	wave7_native_radio_check "$sys" "$module" offline "$layout" ||
		{ echo "native offline policy failed"; return 1; }
	wave7_native_radio_firmware_guard "$marker" "$sys" "${etc%/etc}/lib/firmware" "$release"
}

# The hard watchdog is independent of this worker. No retry of a failed
# module insertion, no device unbind or remoteproc state writes.
wave7_native_radio_start() {
	local marker="$1" sys="$2" etc="$3" output="$4" receipt="$5" policy module layout attempt last
	policy=$(wave7_native_radio_policy "$marker") || { echo "invalid native module policy"; return 1; }
	module=${policy% *}
	layout=${policy##* }
	local release
	release=$(uname -r) || return 1
	wave7_native_radio_preflight "$marker" "$sys" "$etc" "$release" || return 1
	if [ "$module" = wireless_ath12k_coldboot_native ]; then
		# The external cold-reset witness and operator supervision are
		# prerequisites to invoking this explicitly. Do not retry an
		# exposed/uncertain attempt, even under a different log path.
		wave7_native_coldboot_admit "$marker" "$(cat /proc/cmdline)" "$sys" \
			/proc/sys/kernel/panic /tmp/wave7-native-preflight-ready \
			/tmp/wave7-firstboot-hard-panic.pid /proc/self/mountinfo /tmp/wave7-coldboot-attempt || return 1
	fi
	touch "$receipt" || return 1
	printf 'ABOUT_TO_MODPROBE %s\n' "$module"
	modprobe "$module" > "$output" 2>&1 || { echo "native modprobe failed"; return 1; }
	attempt=0
	while [ "$attempt" -lt 45 ]; do
		attempt=$((attempt + 1))
		if last=$(wave7_native_radio_check "$sys" "$module" running "$layout" 2>&1); then
			local ap_manifest="${marker%/*}/native-radio-firmware-ap.sha256" ap_helper
			if [ "$module" = wireless_ath12k_coldboot_native ] && { [ -e "$ap_manifest" ] || [ -L "$ap_manifest" ]; }; then
				ap_helper="${marker%/etc/wave7/native-radio-policy}/lib/functions/wave7-native-ap.sh"
				[ -f "$ap_helper" ] && [ ! -L "$ap_helper" ] || return 1
				# shellcheck source=/dev/null
				. "$ap_helper"
				wave7_native_ap_country "$sys" "${etc%/etc}/lib/firmware" "$ap_manifest" || {
					echo 'Wave7 AP regulatory selection failed'
					return 1
				}
			fi
			return 0
		fi
		sleep 1
	done
	printf 'native readiness timed out after %s checks: %s\n' "$attempt" "$last"
	return 1
}
