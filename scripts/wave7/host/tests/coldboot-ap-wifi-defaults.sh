#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail
# shellcheck source=scripts/wave7/host/tests/coldboot-ap-fixture.sh
source "$(dirname -- "$0")/coldboot-ap-fixture.sh"
candidate="$repo/package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
packaged="$root/lib/wifi/mac80211.uc"
sha256sum "$here/coldboot-ap-fixture.sh" "$here/coldboot-ap-wifi-defaults.sh" \
    "$candidate" "$packaged" "$root/usr/bin/ucode" "$root/sbin/uci" \
    "$root/lib/ld-musl-aarch64.so.1" "$root/usr/lib/ucode"/*.so \
    "$root/usr/share/ucode/wifi/utils.uc" >"$out/inputs.sha256"
cat >"$tmp/board.json" <<'BOARD'
{
    "wlan": {
        "defaults": {
            "country": "PL",
            "ssids": {
                "all": {
                    "ssid": "fixture-provisioned", "encryption": "sae-mixed",
                    "key": "fixture-only-passphrase"
                }
            }
        },
        "phy0": {
            "path": "platform/soc@0/c000000.wifi",
            "info": {
                "bands": { "2G": { "ht": true, "max_width": 20, "default_channel": 1 } },
                "radios": []
            }
        }
    }
}
BOARD
jq 'del(.wlan.defaults)' "$tmp/board.json" >"$tmp/unprovisioned.json"
# Synthetic discovery of both original platform owners with one narrow 5 GHz AP.
jq '.wlan.phy1 = {path:"platform/wifi", info:{bands:{"5G":{he:true,
    max_width:20, default_channel:36}},radios:[]}}' "$tmp/board.json" >"$tmp/companion.json"
printf '02:00:00:00:00:01\n' >"$tmp/macaddress"
printf '02:00:00:00:00:02\n' >"$tmp/companion-macaddress"
touch "$tmp/marker"
cat >"$tmp/run" <<'RUN'
#!/usr/bin/env bash
set -euo pipefail
root=$1
generator=$2
state=$3
run() {
    qemu-aarch64 "$root/lib/ld-musl-aarch64.so.1" --library-path "$root/lib:$root/usr/lib" "$@"
}
uci() {
    run "$root/sbin/uci" -q "$@"
}
generate() {
    run "$root/usr/bin/ucode" -L "$root/usr/lib/ucode" -L "$root/usr/share/ucode" "$generator"
}
touch /etc/config/wireless
generate >/tmp/wifi.batch
uci batch </tmp/wifi.batch
[[ $(uci get wireless.radio0.path) == platform/soc@0/c000000.wifi ]]
[[ $(uci get wireless.default_radio0.network) == lan ]]
[[ $(uci get wireless.default_radio0.mode) == ap ]]
case "$state" in
    provisioned)
        [[ $(uci get wireless.radio0.country) == PL ]]
        [[ $(uci get wireless.default_radio0.disabled) == 0 ]]
        [[ $(uci get wireless.default_radio0.ssid) == fixture-provisioned ]]
        [[ $(uci get wireless.default_radio0.key) == fixture-only-passphrase ]]
        [[ $(uci get wireless.default_radio0.encryption) == sae-mixed ]]
        ;;
    held|unprovisioned|companion)
        [[ $(uci get wireless.default_radio0.disabled) == 1 ]]
        [[ $(uci get wireless.default_radio0.ssid) == OpenWrt ]]
        [[ -z $(uci get wireless.default_radio0.key) ]]
        [[ $(uci get wireless.default_radio0.encryption) == none ]]
        [[ ! -e /tmp/wave7-coldboot-ap-attempt ]]
        ;;
esac
if [[ $state == held ]]; then
    [[ $(uci get wireless.radio0.country) == PL ]]
    uci set wireless.default_radio0.disabled=0
    uci set wireless.default_radio0.ssid=fixture-explicit-operator
    uci set wireless.default_radio0.encryption=sae
    uci set wireless.default_radio0.key=fixture-only-operator-key
    uci commit wireless
    cp /etc/config/wireless /tmp/explicit
    generate >/tmp/wifi.batch
    [[ ! -s /tmp/wifi.batch ]]
    uci batch </tmp/wifi.batch
    cmp /tmp/explicit /etc/config/wireless
fi
if [[ $state == companion ]]; then
    [[ $(uci get wireless.radio1.path) == platform/wifi ]]
    [[ $(uci get wireless.radio1.band) == 5g ]]
    [[ $(uci get wireless.radio1.channel) == 36 ]]
    [[ $(uci get wireless.radio1.htmode) == HE20 ]]
    [[ $(uci get wireless.radio1.country) == PL ]]
    [[ $(uci get wireless.default_radio1.network) == lan ]]
    [[ $(uci get wireless.default_radio1.mode) == ap ]]
    [[ $(uci get wireless.default_radio1.disabled) == 1 ]]
    [[ -z $(uci get wireless.default_radio1.key) ]]
    uci set wireless.default_radio1.disabled=0
    uci set wireless.default_radio1.encryption=sae
    uci set wireless.default_radio1.key=fixture-only-companion-key
    uci commit wireless
    cp /etc/config/wireless /tmp/explicit-companion
    generate >/tmp/wifi.batch
    [[ ! -s /tmp/wifi.batch ]]
    cmp /tmp/explicit-companion /etc/config/wireless
    [[ $(uci get wireless.default_radio0.disabled) == 1 ]]
fi
printf 'PASS %s\n' "$state"
RUN

chosen=/sys/firmware/devicetree/base/chosen
sandbox=(bwrap --unshare-all --uid 0 --gid 0 --die-with-parent --new-session
    --ro-bind / / --tmpfs /tmp --tmpfs /run --tmpfs /etc --tmpfs /sys
    --dir /etc/config --dir /etc/wave7
    --dir "$chosen" --dir /sys/class/ieee80211/phy0
    --ro-bind "$tmp/macaddress" /sys/class/ieee80211/phy0/macaddress
    --proc /proc --dev /dev)
dt=(--ro-bind "$tmp/marker" "$chosen/wireless-redox,coldboot-diagnostic")
ap=(--ro-bind "$tmp/marker" /etc/wave7/native-radio-firmware-ap.sha256)
replay() {
    local name=$1 generator=$2 state=$3 board=$4
    shift 4
    timeout --kill-after=3s 30s "${sandbox[@]}" "$@" \
        --ro-bind "$tmp/$board.json" /etc/board.json -- \
        /bin/bash "$tmp/run" "$root" "$generator" "$state" >"$out/$name.log" 2>&1
    printf 'PASS %s\n' "$name"
}
replay ordinary "$candidate" provisioned board
replay ordinary-coldboot "$candidate" provisioned board "${dt[@]}"
replay marker-without-coldboot "$candidate" provisioned board "${ap[@]}"
# The signed pre-guard generator provides the regression witness when available.
pre_guard=17143a060e91dd83476e864b484c402a8c88bf70b15b8af59a87d6d72a3d3bb8
if printf '%s  %s\n' "$pre_guard" "$packaged" | sha256sum --status -c; then
    replay original-provisioned-ap "$packaged" provisioned board "${dt[@]}" "${ap[@]}"
fi
replay ap-without-provisioning "$candidate" unprovisioned unprovisioned "${dt[@]}" "${ap[@]}"
replay ap-with-provisioning-and-explicit-uci "$candidate" held board "${dt[@]}" "${ap[@]}"
replay companion-defaults-and-explicit-uci "$candidate" companion companion "${dt[@]}" "${ap[@]}" \
    --ro-bind "$tmp/companion-macaddress" /sys/class/ieee80211/phy1/macaddress
sha256sum -c --status "$out/inputs.sha256"
(cd "$out"; sha256sum inputs.sha256 ./*.log) >"$out/evidence.sha256"
printf 'coldboot-ap-defaults-verified\n' >"$out/status"
