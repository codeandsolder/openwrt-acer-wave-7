#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail
# shellcheck source=scripts/wave7/host/tests/coldboot-ap-fixture.sh
. "$(dirname "$0")/coldboot-ap-fixture.sh"

files=$repo/package/kernel/wireless-redox/files
cp "$repo/target/linux/qualcommbe/ipq53xx/base-files/lib/functions/wave7-native-radio.sh" "$tmp/radio.sh"
# Keep the real profile, credential and regulatory gates. Substitute only
# the hardware transition, so the fixture never inserts a module.
cat >>"$tmp/radio.sh" <<'STUB'
wave7_native_radio_check() {
	[ "$*" = '/sys wireless_ath12k_coldboot_native offline separate' ] &&
		[ ! -d /sys/class/ieee80211/phy3 ] && [ ! -d /sys/class/ieee80211/phy4 ]
}

wave7_native_radio_start() {
	wave7_native_coldboot_admit "$1" "$(cat /proc/cmdline)" "$2" /proc/sys/kernel/panic \
		/tmp/wave7-native-preflight-ready /tmp/wave7-firstboot-hard-panic.pid \
		/proc/self/mountinfo /tmp/wave7-coldboot-attempt || return 1
	echo module >> /tmp/operations
	[ ! -f /tmp/fail-module ] || return 1
	local phy=phy3 index=3 platform=ipq
	if [ "$LAYOUT" = companion ]; then phy=phy4 index=4 platform=qcn; fi
	mkdir -p "/sys/class/ieee80211/$phy"
	printf '%s\n' "$phy" > "/sys/class/ieee80211/$phy/name"
	printf '%s\n' "$index" > "/sys/class/ieee80211/$phy/index"
	ln -s "/sys/bus/platform/devices/$platform" "/sys/class/ieee80211/$phy/device"
	if [ "$LAYOUT" = companion ]; then
		mkdir -p /sys/class/ieee80211/phy3
		printf 'phy3\n' > /sys/class/ieee80211/phy3/name
		printf '3\n' > /sys/class/ieee80211/phy3/index
		ln -s /sys/bus/platform/devices/ipq /sys/class/ieee80211/phy3/device
	fi
	if [ "${MISSELECT:-0}" = 1 ]; then
		rm "/sys/class/ieee80211/$phy/device"
		ln -s /sys/bus/platform/devices/ipq "/sys/class/ieee80211/$phy/device"
	fi
}
STUB
cat >"$tmp/bin" <<'STUB'
#!/bin/sh
cmd=${0##*/}
LAYOUT=${LAYOUT:-integrated}
arm64() {
	qemu-aarch64 "$WAVE7_ROOT/lib/ld-musl-aarch64.so.1" \
		--library-path "$WAVE7_ROOT/lib:$WAVE7_ROOT/usr/lib" "$@"
}
case "${cmd[@]}" in
	ucode) arm64 "$WAVE7_ROOT/usr/bin/ucode" -L "$WAVE7_ROOT/usr/lib/ucode" "$@" ;;
	uci) arm64 "$WAVE7_ROOT/sbin/uci" "$@" ;;
	jsonfilter) arm64 "$WAVE7_ROOT/usr/bin/jsonfilter" "$@" ;;
	ip) printf '10: br-lan inet 192.0.2.1/24 scope global\n' ;;
	sleep) /usr/bin/true ;;
	ubus)
		case "$*" in
			'-t 2 list hostapd') printf 'hostapd\n' ;;
			'-t 2 call service get_data '*) printf '%s\n' "$(cat /tmp/service)" ;;
			'-t 2 call network.wireless status {}') printf '{}\n' ;;
			'-t 2 call network.wireless status {"device":"diag_radio"}')
				[ -d /tmp/wave7-coldboot-ap-attempt ] || exit 1
				printf '{"diag_radio":{"up":true,"coldboot_attempted":true}}\n'
				;;
			'-t 2 call hostapd.wave7-diag-ap0 get_status')
				[ -d /tmp/wave7-coldboot-ap-attempt ] || exit 1
				printf '{"status":"ENABLED","freq":%s}\n' "$([ "$LAYOUT" = companion ] && printf 5180 || printf 2412)"
				;;
			*) exit 1 ;;
		esac ;;
	iw)
		case "$*" in
			'dev') test -d /sys/class/ieee80211/phy3 ;;
			'reg get') printf 'global\ncountry 00: DFS-UNSET\nphy#%s (self-managed)\ncountry PL: DFS-ETSI\n' "$([ "$LAYOUT" = companion ] && printf 4 || printf 3)" ;;
			'phy phy3 info')
				if [ "$LAYOUT" = companion ]; then
					printf 'Wiphy phy3\n\twiphy index: 3\n\tSupported interface modes:\n\t\t * managed\n\n\t\t * 2412 MHz [1] (20.0 dBm)\n'
				else
				printf 'Wiphy phy3\n\twiphy index: 3\n\tSupported interface modes:\n\t\t * AP\n\n\t\t * 2412 MHz [1] (20.0 dBm)\n'
				fi
				;;
			'phy phy4 info') printf 'Wiphy phy4\n\twiphy index: 4\n\tSupported interface modes:\n\t\t * AP\n\n\t\t * 5180 MHz [36] (20.0 dBm)\n' ;;
			'dev wave7-diag-ap0 info') printf 'Interface wave7-diag-ap0\n\twiphy %s\n\ttype AP\n' "$([ "$LAYOUT" = companion ] && printf 4 || printf 3)" ;;
			*) exit 1 ;;
		esac ;;
	wifi)
		[ "$*" = reload ] || exit 1
		printf 'reload\n' >> /tmp/operations
		[ "$(uci get wireless.diag_radio.phy)" = "$([ "$LAYOUT" = companion ] && printf phy4 || printf phy3)" ] &&
			[ "$(uci get wireless.diag_radio.disabled)" = 0 ] &&
			test "$(stat -c %a /var/run/hostapd-wave7-diag-ap0.sae)" = 600 || exit 1
		mkdir /tmp/wave7-coldboot-ap-attempt
		mkdir -p /sys/class/net/br-lan/brif/wave7-diag-ap0 /sys/class/net/wave7-diag-ap0
		ln -s ../br-lan /sys/class/net/wave7-diag-ap0/master
		printf '3\n' > /sys/class/net/br-lan/brif/wave7-diag-ap0/state
		;;
	*) exit 1 ;;
esac
STUB
chmod +x "$tmp/bin"
cat >"$tmp/replay" <<'REPLAY'
set -euo pipefail
umask 077
LAYOUT=$1
if [ "$LAYOUT" = companion ]; then LAYOUT_PHY=phy4; else LAYOUT_PHY=phy3; fi
cmd=(qemu-aarch64 "$WAVE7_ROOT/lib/ld-musl-aarch64.so.1"
	--library-path "$WAVE7_ROOT/lib:$WAVE7_ROOT/usr/lib" "$WAVE7_ROOT/bin/busybox" ash /sbin/wave7-native-ap)
boot=12345678-9abc-4def-8123-456789abcdef
secret='fixture-passphrase'
good='{"ssid":"fixture AP","key":"fixture-passphrase"}'

reject() {
	local expected=$1
	shift
	if "$@" > /tmp/last 2>&1; then
		echo "unexpected success: $expected" >&2
		exit 1
	fi
	grep -Fq "$expected" /tmp/last
}

printf 'wireless_ath12k_coldboot_native separate\n' >/etc/wave7/native-radio-policy
printf 'root=/dev/ram0 rdinit=/init panic=0 wave7.coldboot=1 ubi.no_autoattach=1\n' >/proc/cmdline
printf '%s\n' "$boot" >/proc/sys/kernel/random/boot_id
printf '0\n' >/proc/sys/kernel/panic
mkdir -p /sys/bus/platform/devices/ipq/of_node /sys/bus/platform/devices/qcn/of_node
printf 'qcom,ipq5332-wifi\0' >/sys/bus/platform/devices/ipq/of_node/compatible
printf 'qcom,qcn6432-wifi\0' >/sys/bus/platform/devices/qcn/of_node/compatible
printf '\x00\x00\x00\x53' >/sys/bus/platform/devices/qcn/of_node/qcom,board_id
touch /sys/firmware/devicetree/base/chosen/wireless-redox,coldboot-diagnostic
touch /etc/config/wireless
printf "config interface lan\n\toption device br-lan\n" >/etc/config/network
if [ "$LAYOUT" = companion ]; then
	{
		printf 'W7RF\003\002\044\001PLS\000W7\001\001'
		dd if=/dev/zero bs=68 count=1 status=none
	} >/lib/firmware/ath12k/IPQ5332/hw1.0/wave7-rf-v1.bin
else
	{
		printf 'W7RF\002\002\001\000PL\000\000'
		dd if=/dev/zero bs=64 count=1 status=none
	} >/lib/firmware/ath12k/IPQ5332/hw1.0/wave7-rf-v1.bin
fi
(cd /lib/firmware/ath12k && sha256sum IPQ5332/hw1.0/wave7-rf-v1.bin) >/etc/wave7/native-radio-firmware-ap.sha256
printf '{}\n' >/tmp/service
cat >/proc/self/mountinfo <<'MOUNTS'
1 0 0:1 / / rw - rootfs rootfs rw
2 1 0:2 / /tmp rw - tmpfs tmpfs rw
3 1 0:3 / /sys ro - sysfs sysfs ro
MOUNTS

"${cmd[@]}" status | grep -Fxq 'state=waiting-for-sealed-coldboot'
touch /tmp/wave7-native-preflight-ready
"${cmd[@]}" status | grep -Fxq 'state=awaiting-operator-confirmed-cold-cycle'
[[ ! -e /tmp/operations && ! -e /tmp/wave7-native-ap-operator ]]
reject 'boot ID changed' "${cmd[@]}" start --cold-cycle-confirmed bad < /dev/null
test ! -e /tmp/wave7-coldboot-attempt

for input in 'invalid' '{"ssid":"fixture","key":"fixture|invalid"}' \
	'{"ssid":"line\nbreak","key":"fixture-passphrase"}' \
	'{"ssid":"fixture","key":"fixture-passphrase","country":"US"}' \
	'{"ssid":"fixture","key":"fixture-passphrase"}garbage'; do
	reject 'invalid private JSON' "${cmd[@]}" start --cold-cycle-confirmed "$boot" <<< "$input"
	[[ ! -e /tmp/wave7-coldboot-attempt && ! -e /tmp/wave7-native-ap-operator ]]
	! grep -Fq "$secret" /tmp/last
done
reject 'invalid private JSON' "${cmd[@]}" start --cold-cycle-confirmed "$boot" < <(head -c 1025 /dev/zero)
printf '4 1 0:4 / /etc/config rw - ubifs ubi0:data rw\n' >>/proc/self/mountinfo
reject 'retained RAM boot required' "${cmd[@]}" start --cold-cycle-confirmed "$boot" <<< "$good"
sed -i '$d' /proc/self/mountinfo
printf '{"third-party":{}}\n' >/tmp/service
reject 'configuration, override or attempt already exists' "${cmd[@]}" start --cold-cycle-confirmed "$boot" <<< "$good"
printf '{}\n' >/tmp/service
printf 'config wifi-device unwanted\n' >/etc/config/wireless
reject 'configuration, override or attempt already exists' "${cmd[@]}" start --cold-cycle-confirmed "$boot" <<< "$good"
: >/etc/config/wireless
[[ ! -e /tmp/operations && ! -e /var/run/hostapd-wave7-diag-ap0.sae ]]

if [ "$2" = failure ]; then
	touch /tmp/fail-module
	reject 'packaged radio admission failed or is retained' "${cmd[@]}" start --cold-cycle-confirmed "$boot" <<< "$good"
	test -d /tmp/wave7-coldboot-attempt
	[[ ! -e /tmp/wave7-coldboot-ap-attempt && ! -e /tmp/wave7-native-ap-operator/stage ]]
	[[ ! -e /var/run/hostapd-wave7-diag-ap0.sae && ! -s /etc/config/wireless ]]
	reject 'state=attempt-retained-radio-unconfirmed' "${cmd[@]}" status
elif [ "$2" = misselection ]; then
	reject 'selected radio is retained without confirmed country and channel' "${cmd[@]}" start --cold-cycle-confirmed "$boot" <<< "$good"
	test -d /tmp/wave7-coldboot-attempt
	[[ ! -e /tmp/wave7-coldboot-ap-attempt && ! -e /tmp/wave7-native-ap-operator/stage ]]
	[[ ! -e /var/run/hostapd-wave7-diag-ap0.sae && ! -s /etc/config/wireless ]]
	reject 'state=attempt-retained-radio-unconfirmed' "${cmd[@]}" status
else
	"${cmd[@]}" start --cold-cycle-confirmed "$boot" <<< "$good" >/tmp/last
	grep -Fxq "phy=$LAYOUT_PHY" /tmp/last
	if [ "$LAYOUT" = companion ]; then
		grep -Fxq 'live_frequency_mhz=5180' /tmp/last
		test "$(uci get wireless.diag_radio.band)" = 5g
		test "$(uci get wireless.diag_radio.channel)" = 36
		test "$(uci get wireless.diag_radio.htmode)" = HE20
		test "$(uci get wireless.diag_radio.country)" = PL
	else
		grep -Fxq 'live_frequency_mhz=2412' /tmp/last
		test "$(uci get wireless.diag_radio.band)" = 2g
		test "$(uci get wireless.diag_radio.channel)" = 1
		test "$(uci get wireless.diag_radio.htmode)" = HE20
		test "$(uci get wireless.diag_radio.country)" = PL
	fi
	grep -Fxq 'state=ap-enabled' /tmp/last
	grep -Fxq 'lan_bridge=forwarding' /tmp/last
	! grep -Fq "$secret" /tmp/last
	! grep -Fq "$secret" /etc/config/wireless
	test "$(stat -c %a /var/run/hostapd-wave7-diag-ap0.sae)" = 600
	test "$(cat /var/run/hostapd-wave7-diag-ap0.sae)" = "$secret"
	test "$(uci get wireless.diag_bss.encryption)" = sae+ccmp
	test "$(uci get wireless.diag_bss.ieee80211w)" = 2
	test ! -e /tmp/wave7-native-ap-operator/stage
	cmp /tmp/operations <(printf 'module\nreload\n')
fi
reject 'physical attempt is already retained' "${cmd[@]}" start --cold-cycle-confirmed "$boot" <<< "$good"
test "$(grep -c '^module$' /tmp/operations)" = 1
printf 'PASS %s %s\n' "$1" "$2"
REPLAY

sandbox=(bwrap --unshare-all --uid 0 --gid 0 --die-with-parent --new-session
	--ro-bind / / --tmpfs /tmp --tmpfs /etc --tmpfs /proc --tmpfs /sys --tmpfs /var
	--overlay-src /usr/lib --tmp-overlay /usr/lib --overlay-src /usr/bin --tmp-overlay /usr/bin
	--dir /usr/lib/functions --dir /usr/lib/wave7 --tmpfs /usr/lib/firmware --dir /usr/lib/firmware/ath12k/IPQ5332/hw1.0
	--dir /etc/config --dir /etc/wave7 --dir /tmp/run --symlink /tmp/run /var/run
	--proc /tmp/real-proc --dir /proc/sys/kernel/random --dir /proc/self --symlink /tmp/real-proc/self/fd /proc/self/fd
	--dir /sys/firmware/devicetree/base/chosen --dir /sys/class/net/br-lan --dir /sys/class/net/lan
	--dir /sys/bus/platform/devices/ipq/of_node --dir /sys/bus/platform/devices/qcn/of_node --dev /dev
	--ro-bind "$tmp/radio.sh" /usr/lib/functions/wave7-native-radio.sh
	--ro-bind "$files/wave7-native-ap.sh" /usr/lib/functions/wave7-native-ap.sh
	--ro-bind "$files/wave7-native-ap-config.uc" /usr/lib/wave7/wave7-native-ap-config.uc
	--ro-bind "$files/wave7-native-ap" /usr/bin/wave7-native-ap
	--setenv WAVE7_ROOT "$root")
for command in ip iw ubus uci ucode wifi jsonfilter sleep; do
	sandbox+=(--ro-bind "$tmp/bin" "/usr/bin/$command")
done
for layout in integrated companion; do
	for outcome in failure success; do
		timeout 50 "${sandbox[@]}" --setenv LAYOUT "$layout" -- /bin/bash "$tmp/replay" "$layout" "$outcome" >>"$out/replay.log" 2>&1
	done
done
timeout 50 "${sandbox[@]}" --setenv LAYOUT companion --setenv MISSELECT 1 -- /bin/bash "$tmp/replay" companion misselection >>"$out/replay.log" 2>&1
printf 'passed\n' >"$out/status"
