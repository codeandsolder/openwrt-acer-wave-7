# shellcheck shell=dash
# SPDX-License-Identifier: GPL-2.0-only
# Versions 1 and 2 use the integrated radio. The host can verify a
# deliberately invalid 76-byte fixture structurally, before runtime parses it.
# Version 3 is exclusively an indoor QCN6432 record on the 0x53 RF path.
# The linked driver checks the live factory key, antenna masks and RF evidence.
wave7_native_ap_record_layout() {
	local rf="$1" band="$2" bytes header
	[ -f "$rf" ] && [ ! -L "$rf" ] || return 1
	bytes=$(wc -c < "$rf") || return 1
	header=$(hexdump -v -n 16 -e '1/1 "%02x"' "$rf") || return 1
	case "$bytes:$header" in
		76:5737524603*) return 1 ;;
		76:*) printf '%s\n' integrated ;;
		84:5737524603022401504c530057370101)
			[ "$band" = 5g ] || return 1
			printf '%s\n' companion
			;;
		*) return 1 ;;
	esac
}

wave7_native_ap_find_phy() {
	local sys="$1" owner="$2" candidate phy='' device
	for candidate in "$sys/class/ieee80211/"*; do
		[ -L "$candidate/device" ] || continue
		device=$(readlink -f "$candidate/device") || return 1
		[ "$device" = "$owner" ] || continue
		[ -z "$phy" ] || return 1
		phy=$candidate
	done
	[ -n "$phy" ] || return 1
	printf '%s\n' "$phy"
}

# Keep the operator interface used by wave7-native-ap: the selection includes
# its owning radio so AP setup can remain pinned to the same RF record.
wave7_native_ap_rf_selection() {
	local firmware="$1" manifest="$2" rf pin digest layout header country channel mode expected band frequency
	pin=$(wave7_native_radio_ap_firmware_manifest "$manifest") || return 1
	rf="$firmware/ath12k/${pin#*  }"
	digest=$(sha256sum "$rf") || return 1
	[ "${digest%% *}" = "${pin%% *}" ] || return 1
	band=$(wave7_native_radio_rf_band /sys) || return 1
	layout=$(wave7_native_ap_record_layout "$rf" "$band") || return 1
	case "$layout" in
		integrated)
		header=$(hexdump -v -n 12 -e '1/1 "%02x"' "$rf") || return 1
		mode=$(hexdump -s 5 -n 1 -e '1/1 "%u"' "$rf") || return 1
		case "$mode" in 1) mode=HT20 ;; 2) mode=HE20 ;; *) return 1 ;; esac
		case "$header" in
			573752460101*|573752460102*)
				country=$(dd if="$rf" bs=1 skip=8 count=2 2>/dev/null) || return 1
				case "$country" in [A-Z][A-Z]) ;; *) return 1 ;; esac
				channel=$(hexdump -s 6 -n 1 -e '1/1 "%u"' "$rf") || return 1
				case "$channel" in [1-9]|1[0-3]) ;; *) return 1 ;; esac
				expected=$(printf '%s' "$country" | hexdump -v -e '1/1 "%02x"') || return 1
				case "$header" in 57375246010[12]??00"${expected}"0000) ;; *) return 1 ;; esac
				;;
			5737524602010100504c0000|5737524602020100504c0000)
				country=PL channel=1
				mode=$(hexdump -s 5 -n 1 -e '1/1 "%u"' "$rf") || return 1
				[ "$mode" = 1 ] && mode=HT20 || mode=HE20
				;;
			*) return 1 ;;
		esac
		frequency=$((2407 + 5 * channel))
		;;
		companion) country=PL channel=36 frequency=5180 mode=HE20 ;;
		*) return 1 ;;
	esac
	printf '%s %s %s %s %s\n' "$country" "$channel" "$frequency" "$mode" "$layout"
}

wave7_native_ap_phy() {
	local sys="$1" layout=${2:-integrated} owner phy name index peer_platform peer_phy peer_name peer_index
	case "$layout" in
		integrated) owner=$(wave7_native_radio_platform "$sys" qcom,ipq5332-wifi) || return 1 ;;
		companion)
			owner=$(wave7_native_radio_platform "$sys" qcom,qcn6432-wifi) || return 1
			peer_platform=$(wave7_native_radio_platform "$sys" qcom,ipq5332-wifi) || return 1
			peer_phy=$(wave7_native_ap_find_phy "$sys" "$peer_platform") || return 1
			peer_name=${peer_phy##*/}
			peer_index=$(cat "$peer_phy/index") || return 1
			[ "$(cat "$peer_phy/name")" = "$peer_name" ] || return 1
			case "$peer_name" in ''|*[!a-zA-Z0-9_.-]*|[!a-zA-Z0-9]*) return 1 ;; esac
			case "$peer_index" in ''|*[!0-9]*) return 1 ;; esac
			;;
		*) return 1 ;;
	esac
	phy=$(wave7_native_ap_find_phy "$sys" "$owner") || return 1
	name=$(cat "$phy/name") || return 1
	[ "$name" = "${phy##*/}" ] || return 1
	case "$name" in ''|*[!a-zA-Z0-9_.-]*|[!a-zA-Z0-9]*) return 1 ;; esac
	index=$(cat "$phy/index") || return 1
	case "$index" in ''|*[!0-9]*) return 1 ;; esac
	[ "$layout" != companion ] || [ "$index" != "$peer_index" ] || return 1
	printf '%s %s\n' "$name" "$index"
}

wave7_native_ap_observe() {
	local sys="$1" country="$2" channel="$3" frequency="$4" layout=${5:-integrated}
	local selected name index reg info peer_platform peer_phy peer_name peer_index peer_info owner
	selected=$(wave7_native_ap_phy "$sys" "$layout") || return 2
	name=${selected% *} index=${selected##* }
	reg=$(timeout 3 iw reg get) || return 2
	info=$(timeout 3 iw phy "$name" info) || return 2
	printf '%s\n' "$reg" | wave7_native_ap_country_report "$index" "$country" &&
		printf '%s\n' "$info" | wave7_native_ap_channel_report "$name" "$index" "$channel" "$frequency" || return 1
	if [ "$layout" = companion ]; then
		peer_platform=$(wave7_native_radio_platform "$sys" qcom,ipq5332-wifi) || return 2
		peer_phy=$(wave7_native_ap_find_phy "$sys" "$peer_platform") || return 2
		peer_name=${peer_phy##*/}
		peer_index=$(cat "$peer_phy/index") || return 2
		peer_info=$(timeout 3 iw phy "$peer_name" info) || return 2
		printf '%s\n' "$peer_info" | wave7_native_ap_discovery_report "$peer_name" "$peer_index" || return 1
		[ "$(readlink -f "$peer_phy/device")" = "$peer_platform" ] &&
			[ "$(cat "$peer_phy/index")" = "$peer_index" ] &&
			[ "$(cat "$peer_phy/name")" = "$peer_name" ] || return 2
	fi
	[ "$(wave7_native_ap_phy "$sys" "$layout")" = "$selected" ] || return 2
	printf '%s\n' "$selected"
}

# Called only by the supervised cold-boot module start, after native readiness.
wave7_native_ap_country() {
	local sys="$1" firmware="$2" manifest="$3" rf pin digest layout header country channel frequency band rf_mode
	local platform phy name index reg info remaining=12 peer_platform peer_phy peer_name peer_index peer_info
	pin=$(wave7_native_radio_ap_firmware_manifest "$manifest") || return 1
	rf="$firmware/ath12k/${pin#*  }"
	digest=$(sha256sum "$rf") || return 1
	[ "${digest%% *}" = "${pin%% *}" ] || return 1
	band=$(wave7_native_radio_rf_band "$sys") || return 1
	layout=$(wave7_native_ap_record_layout "$rf" "$band") || return 1
	case "$layout" in
		integrated)
			platform=$(wave7_native_radio_platform "$sys" qcom,ipq5332-wifi) || return 1
			header=$(hexdump -v -n 12 -e '1/1 "%02x"' "$rf") || return 1
			case "$header" in
				5737524601*)
					rf_mode=$(hexdump -s 5 -n 1 -e '1/1 "%u"' "$rf") || return 1
					case "$rf_mode" in 1|2) ;; *) return 1 ;; esac
					country=$(dd if="$rf" bs=1 skip=8 count=2 2>/dev/null) || return 1
					case "$country" in [A-Z][A-Z]) ;; *) return 1 ;; esac
					channel=$(hexdump -s 6 -n 1 -e '1/1 "%u"' "$rf") || return 1
					case "$channel" in [1-9]|1[0-3]) ;; *) return 1 ;; esac
					;;
				5737524602010100504c0000|5737524602020100504c0000)
					# Stock-comparison record: HT20 or HE20, channel 1, PL.
					country=PL
					channel=1
					;;
				*) return 1 ;;
			esac
			frequency=$((2407 + 5 * channel))
			;;
		companion)
			platform=$(wave7_native_radio_platform "$sys" qcom,qcn6432-wifi) || return 1
			peer_platform=$(wave7_native_radio_platform "$sys" qcom,ipq5332-wifi) || return 1
			peer_phy=$(wave7_native_ap_find_phy "$sys" "$peer_platform") || return 1
			peer_name=${peer_phy##*/}
			peer_index=$(cat "$peer_phy/index") || return 1
			[ "$(cat "$peer_phy/name")" = "$peer_name" ] || return 1
			case "$peer_name" in ''|*[!a-zA-Z0-9_.-]*|[!a-zA-Z0-9]*) return 1 ;; esac
			case "$peer_index" in ''|*[!0-9]*) return 1 ;; esac
			country=PL
			channel=36
			frequency=5180
			;;
		*) return 1 ;;
	esac
	phy=$(wave7_native_ap_find_phy "$sys" "$platform") || return 1
	name=$(cat "$phy/name") || return 1
	[ "$name" = "${phy##*/}" ] || return 1
	case "$name" in ''|*[!a-zA-Z0-9_.-]*|[!a-zA-Z0-9]*) return 1 ;; esac
	index=$(cat "$phy/index") || return 1
	case "$index" in ''|*[!0-9]*) return 1 ;; esac
	if [ "$layout" = companion ]; then
		[ "$index" != "$peer_index" ] || return 1
	fi

	# Await the independently acknowledged country on the selected self-managed phy.
	timeout 3 iw reg set "$country" || return 1
	while [ "$remaining" -gt 0 ]; do
		reg=$(timeout 3 iw reg get) || return 1
		info=$(timeout 3 iw phy "$name" info) || return 1
		if printf '%s\n' "$reg" | wave7_native_ap_country_report "$index" "$country" &&
			printf '%s\n' "$info" | wave7_native_ap_channel_report "$name" "$index" "$channel" "$frequency"; then
			[ "$(readlink -f "$phy/device")" = "$platform" ] &&
				[ "$(cat "$phy/index")" = "$index" ] && [ "$(cat "$phy/name")" = "$name" ] || return 1
			if [ "$layout" = companion ]; then
				peer_info=$(timeout 3 iw phy "$peer_name" info) || return 1
				printf '%s\n' "$peer_info" | wave7_native_ap_discovery_report "$peer_name" "$peer_index" || return 1
				[ "$(readlink -f "$peer_phy/device")" = "$peer_platform" ] &&
					[ "$(cat "$peer_phy/index")" = "$peer_index" ] &&
					[ "$(cat "$peer_phy/name")" = "$peer_name" ] || return 1
			fi
			printf 'Wave7 %s AP regulatory selection ready: %s %s MHz (20 MHz)\n' "$layout" "$country" "$frequency"
			if [ "$layout" = integrated ]; then
				wave7_native_ap_dp_affinity "$sys" /proc "${manifest%/*}/native-ap-dp-affinity" || :
			fi
			return 0
		fi
		remaining=$((remaining - 1))
		sleep 1
	done
	return 1
}

wave7_native_ap_country_report() {
	awk -v target="phy#$1" -v country="$2:" '
		/^global[[:space:]]*$/ { selected=0 }
		/^phy#/ {
			selected=($1==target)
			if (selected) { phy++; if (NF!=2 || $2!="(self-managed)") bad=1 }
		}
		selected && $1=="country" { matches++; if ($2!=country) bad=1 }
		END { exit (bad || phy!=1 || matches!=1) }'
}

wave7_native_ap_channel_report() {
	awk -v name="$1" -v idx="$2" -v channel="[$3]" -v freq="$4" '
		$1=="Wiphy" { phy++; if (NF!=2 || $2!=name) bad=1 }
		$1=="wiphy" && $2=="index:" { index_count++; if (NF!=3 || $3!=idx) bad=1 }
		/^[[:space:]]*Supported interface modes:[[:space:]]*$/ { modes=1; modes_count++; next }
		modes && $1=="*" { if (NF==2 && $2=="AP") ap++; next }
		{ modes=0 }
		$1=="*" && $2 ~ /^[0-9]+([.]0+)?$/ && $3=="MHz" {
			if ($2+0==freq+0) match_count++
			if (tolower($0) ~ /disabled|no[ -]ir|passive scan|radar|no 20[[:space:]]*mhz/) next
			if ($2+0!=freq+0 || $4!=channel || $0 !~ /\(-?[0-9]+([.][0-9]+)? dBm\)/) bad=1
			eligible++
		}
		END { exit (bad || phy!=1 || index_count!=1 || modes_count!=1 || ap!=1 || match_count!=1 || eligible!=1) }'
}

# A discovery-only native wiphy can omit the supported-mode section entirely.
wave7_native_ap_discovery_report() {
	awk -v name="$1" -v idx="$2" '
		$1=="Wiphy" { phy++; if (NF!=2 || $2!=name) bad=1 }
		$1=="wiphy" && $2=="index:" { index_count++; if (NF!=3 || $3!=idx) bad=1 }
		/^[[:space:]]*Supported interface modes:[[:space:]]*$/ { modes=1; next }
		modes && $1=="*" { if ($2=="AP") bad=1; next }
		{ modes=0 }
		END { exit (bad || phy!=1 || index_count!=1) }'
}
wave7_native_ap_dp_topology() {
	local sys="$1" proc="$2" etc="$3" cpus isolated cgroup
	cpus="$sys/devices/system/cpu"
	[ "$(cat "$cpus/possible")" = 0-3 ] && [ "$(cat "$cpus/present")" = 0-3 ] &&
		[ "$(cat "$cpus/online")" = 0-3 ] || return 1
	isolated=$(cat "$cpus/isolated") && [ -z "$isolated" ] || return 1
	if [ -e "$cpus/nohz_full" ]; then
		isolated=$(cat "$cpus/nohz_full") && [ -z "$isolated" ] || return 1
	fi
	awk '{
		for (i=1; i<=NF; i++)
			if ($i ~ /^(irqaffinity|noirqaffinity|isolcpus|nohz_full|rcu_nocbs)(=|$)/) bad=1
	} END {exit (NR!=1 || bad)}' "$proc/cmdline" || return 1
	# Check the root cgroup v2 isolation mask. Leave legacy or custom
	# cpuset mount layouts to the administrator.
	cgroup=$(awk '{
		for (i=7; i<=NF && $i!="-"; i++) {}
		if (i+3!=NF) bad=1
		if ($(i+1)=="cgroup2") {
			if ($4!="/" || $5!="/sys/fs/cgroup" || ++roots!=1) bad=1
		}
		if ($(i+1)=="cgroup" && ("," $(i+3) ",") ~ /,cpuset,/) bad=1
	} END {if (bad || !NR) exit 1; if (roots) print "v2"}' "$proc/self/mountinfo") || return 1
	if [ "$cgroup" = v2 ]; then
		isolated=$(cat "$sys/fs/cgroup/cpuset.cpus.isolated") && [ -z "$isolated" ] || return 1
	fi
	grep -Exq '0*[fF]' "$proc/irq/default_smp_affinity" || return 1
	[ ! -e "$etc/init.d/irqbalance" ] && [ ! -e "$etc/config/irqbalance" ] || return 1
	if pidof irqbalance >/dev/null 2>&1; then
		return 1
	else
		[ "$?" -eq 1 ]
	fi
}

wave7_native_ap_dp_irqs() {
	local sys="$1" tx_role="$2" rx_role="$3" path actions irq tx='' rx=''
	for path in "$sys/kernel/irq/"*; do
		[ -r "$path/actions" ] || continue
		IFS= read -r actions < "$path/actions" || continue
		irq=${path##*/}
		case "$irq" in ''|*[!0-9]*) continue ;; esac
		case ",$actions," in
			*",$tx_role,"*)
				[ -z "$tx" ] && [ "$actions" = "$tx_role" ] || return 1
				tx=$irq
				;;
			*",$rx_role,"*)
				[ -z "$rx" ] && [ "$actions" = "$rx_role" ] || return 1
				rx=$irq
				;;
		esac
	done
	[ -n "$tx" ] && [ -n "$rx" ] && [ "$tx" != "$rx" ] || return 1
	printf '%s %s\n' "$tx" "$rx"
}

wave7_native_ap_dp_role() {
	[ "$(cat "$1/kernel/irq/$2/actions")" = "$3" ] &&
		[ "$(cat "$1/kernel/irq/$2/type")" = edge ]
}

wave7_native_ap_dp_state() {
	local configured effective
	IFS= read -r configured < "$1/smp_affinity_list" &&
		IFS= read -r effective < "$1/effective_affinity_list" || return 1
	printf '%s:%s\n' "$configured" "$effective"
}

wave7_native_ap_dp_default() {
	wave7_native_ap_dp_role "$1" "$2" "$3" &&
		grep -Exq '0+' "$4/affinity_hint" &&
		[ "$(wave7_native_ap_dp_state "$4")" = 0-3:0 ] &&
		[ -w "$4/smp_affinity_list" ]
}

wave7_native_ap_dp_write() {
	# Keep the entire mask in a single procfs write. On the target, ash's
	# printf can report failure even after a one-digit mask took effect.
	case "$2" in 1|2|0-3) ;; *) return 1 ;; esac
	echo "$2" > "$1/smp_affinity_list"
}

wave7_native_ap_dp_restore() {
	local sys="$1" irq="$2" role="$3" path="$4" cpu="$5" state
	wave7_native_ap_dp_role "$sys" "$irq" "$role" || return 1
	state=$(wave7_native_ap_dp_state "$path") || return 1
	case "$state" in
		0-3:0) return 0 ;;
		"$cpu":*|0-3:"$cpu") ;; # A complete or partial write from this attempt.
		*) return 1 ;; # Another owner changed affinity; leave it alone.
	esac
	wave7_native_ap_dp_write "$path" 0-3 &&
		[ "$(wave7_native_ap_dp_state "$path")" = 0-3:0 ]
}

wave7_native_ap_dp_affinity() (
	local sys="$1" proc="$2" setting="$3" etc irqs tx rx tx_path rx_path
	local tx_role=wireless-redox-dp-ipq5332-tx0 rx_role=wireless-redox-dp-ipq5332-rx0
	local rx_attempted=0 rollback=ok
	[ -f "$setting" ] && [ ! -L "$setting" ] || return 0
	printf '1\n' | cmp -s - "$setting" || return 0
	etc=${setting%/wave7/native-ap-dp-affinity}
	if ! wave7_native_ap_dp_topology "$sys" "$proc" "$etc"; then
		echo 'Wave7 AP IRQ affinity skipped: CPU topology or global IRQ policy differs'
		return 0
	fi
	if ! irqs=$(wave7_native_ap_dp_irqs "$sys" "$tx_role" "$rx_role"); then
		echo 'Wave7 AP IRQ affinity skipped: dedicated TX/RX actions did not resolve uniquely'
		return 0
	fi
	tx=${irqs% *}
	rx=${irqs#* }
	tx_path="$proc/irq/$tx"
	rx_path="$proc/irq/$rx"
	if ! wave7_native_ap_dp_default "$sys" "$rx" "$rx_role" "$rx_path" ||
		! wave7_native_ap_dp_default "$sys" "$tx" "$tx_role" "$tx_path"; then
		echo 'Wave7 AP IRQ affinity skipped: IRQs lack writable, default affinity'
		return 0
	fi

	# Keep the caller's traps intact. Undo any attempted write on a
	# reported failure or an interrupt during this one-shot transaction.
	# BusyBox ash can restore the caller's redirection before the EXIT trap.
	exec 3>&1
	trap '
		trap "" HUP INT TERM
		if [ "$rx_attempted" = 1 ]; then
			wave7_native_ap_dp_restore "$sys" "$rx" "$rx_role" "$rx_path" 2 || rollback=unconfirmed
		fi
		wave7_native_ap_dp_restore "$sys" "$tx" "$tx_role" "$tx_path" 1 || rollback=unconfirmed
		printf "Wave7 AP IRQ affinity failed: rollback %s\n" "$rollback" >&3
	' EXIT
	trap 'exit 1' HUP INT TERM
	if wave7_native_ap_dp_write "$tx_path" 1 &&
		[ "$(wave7_native_ap_dp_state "$tx_path")" = 1:1 ] &&
		wave7_native_ap_dp_topology "$sys" "$proc" "$etc" &&
		wave7_native_ap_dp_default "$sys" "$rx" "$rx_role" "$rx_path"; then
		rx_attempted=1
		if wave7_native_ap_dp_write "$rx_path" 2 &&
			wave7_native_ap_dp_topology "$sys" "$proc" "$etc" &&
			wave7_native_ap_dp_role "$sys" "$rx" "$rx_role" &&
			wave7_native_ap_dp_role "$sys" "$tx" "$tx_role" &&
			[ "$(wave7_native_ap_dp_state "$rx_path")" = 2:2 ] &&
			[ "$(wave7_native_ap_dp_state "$tx_path")" = 1:1 ]; then
			trap - EXIT HUP INT TERM
			echo 'Wave7 AP IRQ affinity applied: tx0 CPU1, rx0 CPU2'
			return 0
		fi
	fi
	return 0
)
