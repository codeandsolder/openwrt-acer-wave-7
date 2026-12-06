#!/usr/bin/env bash
# Keep module and RF transitions separate. Each flash has its own supervisor.
set -Eeuo pipefail
umask 077
fail(){ echo "PEER_WMI_CONTRAST_FAIL $*" >&2; exit 1; }
[[ $# == 5 || ( $# == 6 && ( $6 == --boot-log || $6 == --client-width ) ) ]] || fail 'usage: CONTROL_6G WITNESS_6G WITNESS_5G PREDECESSOR_RUN OUTPUT [--boot-log|--client-width]'
boot_log=0 client_width=0
if [[ ${6:-} == --boot-log ]]; then boot_log=1; fi
if [[ ${6:-} == --client-width ]]; then client_width=1; fi
parent=$(realpath -e "$1"); six=$(realpath -e "$2"); five=$(realpath -e "$3")
prev=$(realpath -e "$4"); out=$(realpath -m "$5")
lab=/home/jan/firmware/wave7/trials
[[ "$parent" == "$lab"/* && "$six" == "$lab"/* && "$five" == "$lab"/* &&
   "$parent" != "$six" && "$six" != "$five" && "$parent" != "$five" &&
   "$prev" == "$parent"/runs/native-* && "$out" == "$six"/harness-verification/* ]] || fail 'trial directory'
h=$(dirname "$(realpath "$0")"); t="$h/../secondary-ap/trial-native-image.sh"
lock="$lab/20261120-secondary-ap-guard8/.lab-control.lock"
[[ -f $lock && ! -L $lock && -O $lock ]] || fail 'lab lock'
if [[ ! /proc/self/fd/8 -ef "$lock" ]]; then exec 8<>"$lock"; fi
flock -n 8 || fail 'lab busy'
[[ $(cat "$prev/status") == SOAK_PASS ]] || fail 'predecessor soak'
for pair in "$parent $six" "$six $five"; do
    read -r a b <<< "$pair"
    bash "$t" --verify-artifacts "$a" "$b"
    bash "$t" --verify-artifacts "$b" "$a"
    [[ $(jq -er .revision "$a/native-manifest.json") != "$(jq -er .revision "$b/native-manifest.json")" ]] || fail 'ambiguous revision'
done
jq -e --slurpfile p "$parent/native-manifest.json" --slurpfile f "$five/native-manifest.json" '
    .band_profile == "6g160" and $p[0].band_profile == "6g160" and $f[0].band_profile == "5g160" and
    .module_sha256 == $f[0].module_sha256 and
    (.module_sha256["ath12k.ko"] != $p[0].module_sha256["ath12k.ko"]) and
    (.module_sha256 | del(."ath12k.ko")) == ($p[0].module_sha256 | del(."ath12k.ko"))
' "$six/native-manifest.json" >/dev/null || fail 'module/RF closure'
source "$h/trial-output.sh"
create_trial_output "$six" "$out"
exec > >(tee "$out/wrapper.log") 2>&1
# The state is updated only after a separately attested soak. A transition
# failure without a verified rollback is never followed by another flash.
transition(){
    local dest=$1 from=$2 predecessor=$3 label=$4 rc=0
    local -a trace_option=()
    if [[ $dest != "$parent" ]] && (( ! boot_log && ! client_width )); then trace_option=(--boot-wmi-trace); fi
    bash "$t" --run-native "$dest" "$from" "$predecessor" "${trace_option[@]}" | tee "$out/$label.log" || rc=$?
    next=$(sed -n 's/^RUN_DIR=//p' "$out/$label.log" | tail -1)
    [[ "$next" == "$dest"/runs/native-* && -f $next/status ]] || fail "unknown $label state rc=$rc; inspect supervisor"
    local status
    status=$(cat "$next/status")
    if [[ $rc == 0 && $status == ROLLED_BACK ]] &&
        grep -Eq ' ROLLBACK_IDENTITY_VERIFIED$' "$next/observer.log" &&
        grep -Eq ' ROLLED_BACK$' "$next/observer.log"; then
        printf '%s\n' "$next" > "$out/$label-rollback-run.txt"
        return 2
    fi
    [[ $rc == 0 && $status == SOAK_PASS ]] || fail "$label not qualified: $status; inspect supervisor"
    printf '%s\n' "$next" > "$out/$label-run.txt"
}
capture(){
    local run=$1 base=$2 label=$3 result
    if (( boot_log )); then
        local seal="$out/$label-boot-log.sha256"
        sha256sum "$run/initial-radio.txt" "$run/soak-final.txt" "$run/last-state.txt" \
            "$run/observer.log" "$run/status" "$base/native-manifest.json" > "$seal" || return 1
        uv run --offline --no-project python -B "$h/summarize-vdev-boot-log.py" --run "$run" \
            --manifest "$base/native-manifest.json" > "$out/$label-boot-wmi.json" || return 1
        sha256sum --strict -c "$seal" || return 1
        echo "BOOT_WMI_LOG_WITNESS_PASS $label"
        return 0
    fi
    result=$(contrast_load_output "$base" "$out" "$label")
    if (( client_width )) && [[ $label == five ]]; then
        bash "$h/run-client-width-contrast.sh" "$run" "$result" || return 1
        rg -q '^CLIENT_WIDTH_CONTRAST_COMPLETE ' "$result/wrapper.log" || return 1
        sha256sum --strict -c "$result/contrast.sha256" || return 1
        printf '%s\n' "$result" > "$out/$label-evidence.txt"
        return 0
    fi
    bash "$h/run-association-diagnostic.sh" "$run" "$result" || return 1
    (cd "$result"; sha256sum --strict -c diagnostic.sha256) || return 1
    jq -e '.peer_wmi.available and (.peer_wmi.peer_commands | length > 0) and
        ([.attempts[] | select(.subtype == "assoc-response" and .terminal_phase == "complete")] |
            length > 0 and all(.[]; .firmware_completion != null))' "$result/management.json" >/dev/null || return 1
    jq -e '.tx_ready == true' "$result/rf-after.json" >/dev/null || return 1
    if [[ $label == six ]]; then
        [[ $(cat "$result/client-exit.txt") == 0 ]] || return 1
    fi
    local boot module
    boot=$(jq -er .boot "$result/management.json")
    module=$(jq -er '.module_sha256["ath12k.ko"]' "$base/native-manifest.json")
    if [[ -f $run/boot-wmi-$boot.sha256 ]] &&
       (cd "$run"; sha256sum --strict -c "boot-wmi-$boot.sha256") &&
       uv run --offline --no-project python -B "$h/summarize-boot-wmi.py" --boot "$boot" --module "$module" \
          --arm "$run/boot-wmi-$boot-arm.txt" --trace "$run/boot-wmi-$boot-trace.txt" > "$out/$label-boot-wmi.json"; then
        echo "BOOT_WMI_WITNESS_PASS $label"
    else
        echo "BOOT_WMI_WITNESS_UNAVAILABLE $label"
    fi
    printf '%s\n' "$result" > "$out/$label-evidence.txt"
}
transition "$six" "$parent" "$prev" witness-six
six_run=$next
rc=0
capture "$six_run" "$six" six || rc=$?
if (( ! rc )); then
    if transition "$five" "$six" "$six_run" witness-five; then
        five_run=$next
    else
        rollback_rc=$?
        [[ $rollback_rc == 2 ]] || fail '5 GHz transition unverified'
        # The supervisor proved the witness-six rollback. The next flash
        # revalidates the live boot and exact runtime against that record.
        transition "$parent" "$six" "$next" restore-parent
        fail '5 GHz transition rolled back; parent restored'
    fi
    capture "$five_run" "$five" five || rc=$?
    transition "$six" "$five" "$five_run" restore-six
    six_run=$next
fi
transition "$parent" "$six" "$six_run" restore-parent
(( ! rc )) || fail 'diagnostic evidence incomplete; parent restored'
echo "PEER_WMI_CONTRAST_COMPLETE $(date -Is)"
