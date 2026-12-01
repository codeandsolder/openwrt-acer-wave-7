#!/bin/sh
# Read-only AP witness, with boot identity bracketing the entire capture.
set -eu
set -o pipefail
[ "$#" -eq 2 ]
boot=$1
iw=$2
[ -x "$iw" ]
[ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ]
printf 'RF_STATE_BEGIN %s\n' "$boot"
printf '=== IW_TOOL\n'
sha256sum "$iw" | cut -d' ' -f1
printf '=== UPTIME\n'
cat /proc/uptime
printf '=== LINK\n'
"$iw" dev ap-mld0 info
# The info printer omits DFS state even with a full iw. The channels
# command explicitly requests split wiphy dumps and prints DFS attributes.
printf '=== CHANNELS\n'
"$iw" phy phy0 channels
printf '=== REG\n'
"$iw" reg get
printf '=== HOSTAPD\n'
ubus call hostapd.ap-mld0 get_status
printf '=== CONFIG\n'
# Never collect the entire hostapd file (which includes key material).
for f in /var/run/hostapd-phy0.0.conf /var/run/hostapd-phy0.1.conf; do
    [ -r "$f" ]
    printf 'CONFIG_FILE %s\n' "$f"
    awk '/^(country_code|ieee80211d|ieee80211h|channel|op_class|secondary_channel|vht_oper_chwidth|vht_oper_centr_freq_seg[01]_idx|he_oper_chwidth|he_oper_centr_freq_seg[01]_idx|eht_oper_chwidth|eht_oper_centr_freq_seg[01]_idx|punct_bitmap|he_6ghz_reg_pwr_type)=/{print}' "$f"
done
printf '=== DFS_LOG\n'
# An empty log means no retained matching records, not that CAC never ran.
logread | awk 'tolower($0) ~ /dfs[-_ ]|cac[-_ ]|radar detected|ap-enabled|ap-disabled|channel.switch/ {print}'
printf '=== END\n'
[ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ]
printf 'RF_STATE_END %s\n' "$boot"
