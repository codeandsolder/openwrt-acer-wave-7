#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Validate the actual image root before generating either Wave7 FIT.
set -eu

[ "$#" -eq 1 ] || { echo "usage: $0 IMAGE_ROOT" >&2; exit 2; }
root=$1
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$here/../../target/linux/qualcommbe/ipq53xx/base-files/lib/functions/wave7-native-radio.sh"

fail() { echo "Wave7 native image: $*" >&2; exit 1; }

policy=$(wave7_native_radio_policy "$root/etc/wave7/native-radio-policy") ||
	fail "missing or invalid immutable radio policy"
[ "$policy" = "wireless_ath12k_native separate" ] || fail "unexpected radio policy: $policy"
wave7_native_radio_no_autoload "$root/etc" wireless_ath12k_native ||
	fail "conflicting wireless autoload"

count=0
for moddir in "$root/lib/modules/"*; do
	[ -d "$moddir" ] || continue
	for module in "$moddir/"*.ko "$moddir/"*.ko.*; do
		[ -e "$module" ] || [ -L "$module" ] || continue
		name=${module##*/}
		name=${name%%.ko*}
		case "$name" in
			wireless_ath12k_native)
				[ -f "$module" ] && [ ! -L "$module" ] && [ -s "$module" ] ||
					fail "invalid native module"
				count=$((count + 1))
				;;
			ath|ath12k|ath12k_wifi7|cfg80211|mac80211|wireless_production_test|wireless_native_netdev_test|wireless_genl_probe|wireless_redox_probe|wireless_mt7925_probe)
				fail "competing module $module"
				;;
		esac
	done
done
[ "$count" -eq 1 ] || fail "expected exactly one physical native module, found $count"
printf '%s\n' "Wave7 native radio image policy verified"
