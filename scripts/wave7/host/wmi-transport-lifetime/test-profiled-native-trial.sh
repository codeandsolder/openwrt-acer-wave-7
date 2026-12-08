#!/usr/bin/env bash
# Exercise the real supervisor's RF/driver contrast gate without a router.
set -Eeuo pipefail
cd "$(dirname "$(realpath "$0")")"
lab=$(mktemp -d)
trap 'rm -rf "$lab"' EXIT
candidate_manifest=$lab/candidate.json
manifest_tool=$(realpath ../../stage-firmware.sh)
rollback_manifest=$lab/parent.json
base=$lab
parent=$lab
fail(){ exit 17; }
# Artifact validation has its own full-image tests; isolate contrast semantics.
validate_manifest(){ :; }
# Real binary FIT transitions are exercised by test-band-profile.py.
verify_rf_fits(){ :; }
source <(sed -n '/^verify_artifacts(){/,/^}/p' ../secondary-ap/trial-native-image.sh)
board6=bdfdf48ff3c3859997dd4afceaa72c561d72926923138bdb20f142a28b78f811
cal6=5e2cc782f6f0cd002b5243d27f99f432de3c88d72b5baa5b0544033359df0e3b
board5=f63bb6540a01b18dd342493f7cac32573ceb5888b048a92da6600a21633f42f7
cal5=ee077ea46ebe8d9dae38af54bf4a03881742e2ac80a24a7e852f6398817e1aa5
jq -n --arg b "$board6" --arg c "$cal6" '{image_sha256:"a",fit_sha256:"fit",kernel:"6.18.64",radio_release:"release",band_profile:"6g160",radio_sha256:{"QCN6432/hw1.0/board.bin":$b,"QCN6432/hw1.0/caldata_1.bin":$c,"other":"same"},module_sha256:{"ath12k.ko":"old","ath12k_wifi7.ko":"old","qcom-ppe.ko":"old"},policy_sha256:{"etc/openwrt_version":"old","etc/wave7-role-profile":"old","etc/config/wireless":"same","etc/config/network":"same"}}' > "$rollback_manifest"
accept(){ jq "$@" "$rollback_manifest" > "$candidate_manifest"; (verify_artifacts); }
reject(){ jq "$@" "$rollback_manifest" > "$candidate_manifest"; if (verify_artifacts); then echo "unexpected acceptance: $*" >&2; exit 1; else [[ $? == 17 ]]; fi; }
accept '.image_sha256="b" | .module_sha256["ath12k.ko"]="new" | .policy_sha256["etc/openwrt_version"]="new" | .policy_sha256["etc/wave7-role-profile"]="new"'
accept '.image_sha256="b" | .module_sha256["qcom-ppe.ko"]="new"'
reject '.image_sha256="b" | .module_sha256["extra.ko"]="new"'
reject '.image_sha256="b" | del(.module_sha256["qcom-ppe.ko"])'
for key in fit_sha256 kernel radio_release; do reject --arg key "$key" '.image_sha256="b" | .module_sha256["ath12k.ko"]="new" | .[$key]="changed"'; done
for key in 'etc/config/wireless' 'etc/config/network'; do reject --arg key "$key" '.image_sha256="b" | .module_sha256["ath12k.ko"]="new" | .policy_sha256[$key]="changed"'; done
reject '.image_sha256="b" | .radio_sha256.other="changed"'
reject '.image_sha256="b" | .kernel_notes_sha256="changed"'
reject '.image_sha256="b" | .band_profile="6g80" | .module_sha256["ath12k.ko"]="new"'
accept '.image_sha256="b" | .band_profile="6g80" | .fit_sha256="changed"'
accept --arg b "$board5" --arg c "$cal5" '.image_sha256="b" | .band_profile="5g80" | .radio_sha256["QCN6432/hw1.0/board.bin"]=$b | .radio_sha256["QCN6432/hw1.0/caldata_1.bin"]=$c'
reject --arg b "$board5" --arg c "$cal5" '.image_sha256="b" | .band_profile="5g80" | .radio_sha256["QCN6432/hw1.0/board.bin"]=$b | .radio_sha256["QCN6432/hw1.0/caldata_1.bin"]=$c | .module_sha256["ath12k.ko"]="new"'
for key in 'etc/config/network' 'lib/wave7/role-firstboot.sh'; do
    reject --arg key "$key" '.image_sha256="b" | .band_profile="6g80" | .policy_sha256[$key]="changed"'
done
for key in full_module_sha256 kernel_notes_sha256 netifd_script_sha256; do
    reject --arg key "$key" '.image_sha256="b" | .band_profile="6g80" | .[$key]="changed"'
done
reject '.image_sha256="b" | .band_profile="invalid"'
echo PROFILED_NATIVE_CONTRAST_PASS
