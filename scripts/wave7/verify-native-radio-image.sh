#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Validate the actual image root before generating either Wave7 FIT.
set -eu

[ "$#" -ge 1 ] && [ "$#" -le 2 ] || { echo "usage: $0 IMAGE_ROOT [coldboot]" >&2; exit 2; }
root=$1
case "${2:-production}" in
	production) expected=wireless_ath12k_native ;;
	coldboot) expected=wireless_ath12k_coldboot_native ;;
	*) exit 2 ;;
esac
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
base="$here/../../target/linux/qualcommbe/ipq53xx/base-files"
# shellcheck source=/dev/null
. "$base/lib/functions/wave7-native-radio.sh"

fail() { echo "Wave7 native image: $*" >&2; exit 1; }

# The early preflight and independent watchdog must be the exact
# implementation shipped by the selected target, not a stale overlay
# or an older role's patched script.
for path in lib/functions/wave7-native-radio.sh \
	lib/preinit/05_wave7_firstboot_watchdog \
	lib/preinit/81_wave7_native_payload etc/init.d/wave7-firstboot-failsafe; do
	if ! { [ -f "$root/$path" ] && [ ! -L "$root/$path" ] &&
		cmp -s "$base/$path" "$root/$path"; }; then
		fail "image boot owner differs from source: $path"
	fi
done

policy=$(wave7_native_radio_policy "$root/etc/wave7/native-radio-policy") ||
	fail "missing or invalid immutable radio policy"
[ "$policy" = "$expected separate" ] || fail "unexpected radio policy: $policy"
wave7_native_radio_no_autoload "$root/etc" ||
	fail "conflicting wireless autoload"
# Both manifests are package content, independent of the selected RF path.
for band in 5g 6g; do
	manifest="$root/etc/wave7/native-radio-firmware-$band.sha256"
	[ -f "$manifest" ] && [ ! -L "$manifest" ] || fail "missing immutable $band firmware pins"
	"$here/stage-firmware.sh" manifest "$band" | cmp -s - "$manifest" ||
		fail "incorrect immutable $band firmware pins"
done

# OpenWrt installs the one uncompressed module into the release directory.
# Inspect the whole module tree, including nested or compressed competitors,
# and normalize the names the way kmodloader does.
set -- "$root/lib/modules/"*/"$expected.ko"
[ "$#" -eq 1 ] && [ -f "$1" ] && [ ! -L "$1" ] && [ -s "$1" ] ||
	fail "expected exactly one physical native module"
release_dir=${1%/*}
release=${release_dir##*/}
wave7_native_radio_payload_guard "$root/etc/wave7/native-radio-policy" "$root/etc" "$release" "$expected" ||
	fail "unusable native module closure or regulatory pair"
find "$root/lib/modules" -name '*.ko*' -exec sh -c '
	expected=$1
	shift
	for module do
		name=${module##*/}
		name=${name%%.ko*}
		name=$(printf "%s" "$name" | tr "-" "_")
		case "$name" in
			ath|ath12k|ath12k_wifi7|cfg80211|mac80211|wireless_*)
				[ "$module" = "$expected" ] || {
					echo "Wave7 native image: competing module $module" >&2
					exit 1
				}
				;;
		esac
	done
' sh "$1" {} + || fail "nonexclusive module inventory"
printf '%s\n' "Wave7 native radio image policy verified"
