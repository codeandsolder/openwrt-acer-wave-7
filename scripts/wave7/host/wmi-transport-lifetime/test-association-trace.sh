#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$(realpath "$0")")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
root="$tmp"
selection(){
    source <(sed -n '/^events=/,/^if \[ "\$4" = full \]; then/{ /^if \[ "\$4" = full \]; then/d; p; }' ap-control-trace.sh)
    printf 'MGMT=%s\nPEER_WMI=%s\n%s\n' "$mgmt_trace" "$peer_wmi_trace" "$events"
}
for e in ath12k_mgmt/ath12k_mgmt_lifetime mac80211/ack_status_lifetime; do
    mkdir -p "$root/events/$e"
    touch "$root/events/$e/format"
done
v=$(selection x x 150 association)
rg -qx 'MGMT=1' <<< "$v"
rg -qx 'PEER_WMI=0' <<< "$v"
rg -qx 'ath12k_mgmt/ath12k_mgmt_lifetime' <<< "$v"
rg -qx 'cfg80211/rdev_mgmt_tx' <<< "$v"
! rg -q '^net/' <<< "$v"
v=$(selection x x 150 reconnect)
rg -qx 'MGMT=1' <<< "$v"
rg -qx 'net/net_dev_start_xmit' <<< "$v"
v=$(selection x x 150 control)
rg -qx 'MGMT=0' <<< "$v"
! rg -q '^ath12k_mgmt/' <<< "$v"
for ev in peer_assoc peer_assoc_confirm vdev_channel mgmt_completion; do
    mkdir -p "$root/events/ath12k_mgmt/ath12k_wmi_$ev"
    touch "$root/events/ath12k_mgmt/ath12k_wmi_$ev/format"
done
v=$(selection x x 150 association)
rg -qx 'PEER_WMI=1' <<< "$v"
rg -qx 'ath12k_mgmt/ath12k_wmi_peer_assoc_confirm' <<< "$v"
rm "$root/events/ath12k_mgmt/ath12k_wmi_peer_assoc_confirm/format"
if (selection x x 150 association); then exit 1; fi
for ev in peer_assoc vdev_channel mgmt_completion; do
    rm "$root/events/ath12k_mgmt/ath12k_wmi_$ev/format"
done
rm "$root/events/mac80211/ack_status_lifetime/format"
if (selection x x 150 association); then exit 1; fi
rm "$root/events/ath12k_mgmt/ath12k_mgmt_lifetime/format"
if (selection x x 150 association); then exit 1; fi
v=$(selection x x 150 reconnect)
rg -qx 'MGMT=0' <<< "$v"
echo ASSOCIATION_TRACE_PROFILE_PASS
