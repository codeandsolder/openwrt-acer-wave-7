# shellcheck shell=dash
# SPDX-License-Identifier: GPL-2.0-only

# Read the exact integrated RF record selected by the AP package. This is
# configuration input for userspace. The module verifies its own RF grant.
wave7_native_ap_rf_selection() {
	local firmware="$1" manifest="$2" rf pin digest header country channel mode expected
	pin=$(wave7_native_radio_ap_firmware_manifest "$manifest") || return 1
	rf="$firmware/ath12k/${pin#*  }"
	[ -f "$rf" ] && [ ! -L "$rf" ] && [ "$(wc -c < "$rf")" -eq 76 ] || return 1
	digest=$(sha256sum "$rf") || return 1
	[ "${digest%% *}" = "${pin%% *}" ] || return 1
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
			# Stock-comparison record: HT20 or HE20, channel 1, PL.
			country=PL
			channel=1
			;;
		*) return 1 ;;
	esac
	printf '%s %s %s %s\n' "$country" "$channel" "$((2407 + 5 * channel))" "$mode"
}

wave7_native_ap_phy() {
	local sys="$1" integrated phy name index candidate owner
	integrated=$(wave7_native_radio_platform "$sys" qcom,ipq5332-wifi) || return 1
	phy=
	for candidate in "$sys/class/ieee80211/"*; do
		[ -L "$candidate/device" ] || continue
		owner=$(readlink -f "$candidate/device") || return 1
		[ "$owner" = "$integrated" ] || continue
		[ -z "$phy" ] || return 1
		phy=$candidate
	done
	[ -n "$phy" ] || return 1
	name=$(cat "$phy/name") || return 1
	[ "$name" = "${phy##*/}" ] || return 1
	case "$name" in ''|*[!a-zA-Z0-9_.-]*|[!a-zA-Z0-9]*) return 1 ;; esac
	index=$(cat "$phy/index") || return 1
	case "$index" in ''|*[!0-9]*) return 1 ;; esac
	printf '%s %s\n' "$name" "$index"
}

# Query the real self-managed domain and channel without requesting a change.
wave7_native_ap_observe() {
	local sys="$1" country="$2" channel="$3" frequency="$4" phy name index reg info
	phy=$(wave7_native_ap_phy "$sys") || return 2
	name=${phy% *}
	index=${phy##* }
	reg=$(timeout 3 iw reg get) || return 2
	info=$(timeout 3 iw phy "$name" info) || return 2
	printf '%s\n' "$reg" | wave7_native_ap_country_report "$index" "$country" &&
		printf '%s\n' "$info" | wave7_native_ap_channel_report "$name" "$index" "$channel" "$frequency" || return 1
	[ "$(wave7_native_ap_phy "$sys")" = "$phy" ] || return 2
	printf '%s\n' "$phy"
}

# Called only by the supervised cold-boot module start, after native readiness.
wave7_native_ap_country() {
	local sys="$1" firmware="$2" manifest="$3" rf country channel frequency _rf_mode phy observed remaining=12
	rf=$(wave7_native_ap_rf_selection "$firmware" "$manifest") || return 1
	read -r country channel frequency _rf_mode <<EOF
$rf
EOF
	phy=$(wave7_native_ap_phy "$sys") || return 1
	# The global request reaches the native control family. Await the
	# independently acknowledged country on the integrated self-managed phy.
	timeout 3 iw reg set "$country" || return 1
	while [ "$remaining" -gt 0 ]; do
		if observed=$(wave7_native_ap_observe "$sys" "$country" "$channel" "$frequency"); then
			[ "$observed" = "$phy" ] || return 1
			printf 'Wave7 integrated AP regulatory selection ready: %s %s MHz (20 MHz)\n' "$country" "$frequency"
			wave7_native_ap_dp_affinity "$sys" /proc "${manifest%/*}/native-ap-dp-affinity" || :
			return 0
		elif [ "$?" -ne 1 ]; then
			return 1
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
		$1=="*" && $2 ~ /^[0-9]+([.]0+)?$/ && $3=="MHz" && $2>=2412 && $2<=2484 {
			if ($2+0==freq+0) match_count++
			if (tolower($0) ~ /disabled|no ir|passive scan|radar detection|no 20[[:space:]]*mhz/) next
			if ($2+0!=freq+0 || $4!=channel || $0 !~ /\(-?[0-9]+([.][0-9]+)? dBm\)/) bad=1
			eligible++
		}
		END { exit (bad || phy!=1 || index_count!=1 || modes_count!=1 || ap!=1 || match_count!=1 || eligible!=1) }'
}

# The target uses GICv2 direct edge SPIs. Its smp_affinity_list is writable
# through procfs even after the existing coldboot sysfs seal.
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
