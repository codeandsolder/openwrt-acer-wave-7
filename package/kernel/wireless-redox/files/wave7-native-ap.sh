# shellcheck shell=sh
# SPDX-License-Identifier: GPL-2.0-only
# Called only by the supervised cold-boot module start, after native readiness.
wave7_native_ap_country() {
	local sys="$1" firmware="$2" manifest="$3" rf pin digest header country channel frequency
	local integrated phy name index candidate owner reg info remaining=12
	pin=$(wave7_native_radio_ap_firmware_manifest "$manifest") || return 1
	rf="$firmware/ath12k/${pin#*  }"
	[ -f "$rf" ] && [ ! -L "$rf" ] && [ "$(wc -c < "$rf")" -eq 76 ] || return 1
	digest=$(sha256sum "$rf") || return 1
	[ "${digest%% *}" = "${pin%% *}" ] || return 1
	header=$(hexdump -v -n 12 -e '1/1 "%02x"' "$rf") || return 1
	case "$header" in
		5737524601*)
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

	# The global request reaches the native control family. Await the
	# independently acknowledged country on the integrated self-managed phy.
	timeout 3 iw reg set "$country" || return 1
	while [ "$remaining" -gt 0 ]; do
		reg=$(timeout 3 iw reg get) || return 1
		info=$(timeout 3 iw phy "$name" info) || return 1
		if printf '%s\n' "$reg" | wave7_native_ap_country_report "$index" "$country" &&
			printf '%s\n' "$info" | wave7_native_ap_channel_report "$name" "$index" "$channel" "$frequency"; then
			[ "$(readlink -f "$phy/device")" = "$integrated" ] &&
				[ "$(cat "$phy/index")" = "$index" ] && [ "$(cat "$phy/name")" = "$name" ] || return 1
			printf 'Wave7 integrated AP regulatory selection ready: %s %s MHz (20 MHz)\n' "$country" "$frequency"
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
		$1=="*" && $2 ~ /^[0-9]+([.]0+)?$/ && $3=="MHz" && $2>=2412 && $2<=2484 {
			if ($2+0==freq+0) match_count++
			if (tolower($0) ~ /disabled|no ir|passive scan|radar detection|no 20[[:space:]]*mhz/) next
			if ($2+0!=freq+0 || $4!=channel || $0 !~ /\(-?[0-9]+([.][0-9]+)? dBm\)/) bad=1
			eligible++
		}
		END { exit (bad || phy!=1 || index_count!=1 || modes_count!=1 || ap!=1 || match_count!=1 || eligible!=1) }'
}
