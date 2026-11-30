#!/usr/bin/env bash
# Isolate Wi-Fi or Ethernet completion placement on one exact AP boot.
set -Eeuo pipefail
umask 077
fail(){ echo "COMPLETION_AFFINITY_FAIL $*" >&2; exit 1; }
[[ $# == 3 || $# == 4 ]] || fail 'usage: RUN OUTPUT wifi|edma|factorial [FLOW]'
run=$(realpath -e "$1")
base=$(dirname "$(dirname "$run")")
out=$(realpath -m "$2")
flow=${4:-a}
source "$(dirname "$(realpath "$0")")/flow-plan-options.sh"
resolve_flow_plan "$flow" >/dev/null || fail 'flow plan'
case "$3" in
    wifi) candidate=--irq-diagnostic=reo-tx; contrast=--compare-irq; flag=matched_except_irq ;;
    edma) candidate=--edma-tx-diagnostic; contrast=--compare-edma-tx; flag=matched_except_edma_tx ;;
    factorial) ;;
    *) fail 'completion domain' ;;
esac
lab=/home/jan/firmware/wave7/trials
[[ "$run" == "$lab"/*/runs/native-* && "$out" == "$base"/harness-verification/* ]] || fail 'trial directory'
[[ $(cat "$run/status") == SOAK_PASS && $(jq -er .band_profile "$base/native-manifest.json") == 6g160 ]] || fail 'AP soak/profile'
lock="$lab/20261120-secondary-ap-guard8/.lab-control.lock"
[[ -f $lock && ! -L $lock && -O $lock ]] || fail 'lab lock'
if [[ ! /proc/self/fd/8 -ef "$lock" ]]; then exec 8<>"$lock"; fi
flock -n 8 || fail 'lab busy'
h=$(dirname "$(realpath "$0")")
source "$(dirname "$(realpath "$0")")/trial-output.sh"
create_trial_output "$base" "$out"
exec > >(tee "$out/wrapper.log") 2>&1
printf '%s\n' "$3 $flow" > "$out/contrast-plan.txt"
run_load(){
    local tag=$1 option=$2 dir="$base/harness-verification/${out##*/}-$1" case_path
    bash "$h/run-band-load.sh" "$run" "$dir" "$option" "--flow-plan=$flow"
    rg -q '^BAND_LOAD_COMPLETE ' "$dir/wrapper.log" || fail 'unqualified load'
    case_path=$(realpath -e "$(cat "$dir/single-6-dir.txt")")
    [[ "$case_path" == "$run"/client-ab-* && $(cat "$case_path/status") == exit=0 ]] || fail 'load identity'
    # This trial is meaningful only on the corrected hardware-RSS policy.
    jq -e '[.identity.rps_uplink,.identity.rps_downlink,.identity.rps_bidirectional] |
      all(.[]; .sock_flow_entries==0 and
        (.devices.lan|length==4 and all(.[];.mask==0 and .flows==0)) and
        (.devices.switch|length==4 and all(.[];.mask==0 and .flows==0)))' \
      "$dir/single-6-qualified.json" >/dev/null || fail 'Ethernet RPS enabled'
    printf '%s\n' "$case_path" > "$out/$tag-dir.txt"
}
compare(){
    local a=$1 b=$2 name=$3 predicate=$4
    shift 4
    uv run --offline --no-project python -B "$h/compare-load.py" --band 6 "$@" \
        "$(cat "$out/$a-dir.txt")" "$(cat "$out/$b-dir.txt")" > "$out/$name.json"
    jq -e --arg key "$predicate" '.[$key] == true' "$out/$name.json" >/dev/null
}
run_load a --irq-diagnostic=reo-all
if [[ $3 == factorial ]]; then
    # Change one domain per edge; both paths back to the control must
    # qualify independently. A second unmodified control measures drift.
    run_load wifi --irq-diagnostic=reo-tx
    run_load both --completion-affinity-both
    run_load edma --edma-tx-diagnostic
    run_load a2 --irq-diagnostic=reo-all
    compare a wifi a-wifi matched_except_irq --compare-irq
    compare a edma a-edma matched_except_edma_tx --compare-edma-tx
    compare wifi both wifi-both matched_except_edma_tx --compare-edma-tx
    compare edma both edma-both matched_except_irq --compare-irq
    compare a2 wifi a2-wifi matched_except_irq --compare-irq
    compare a2 edma a2-edma matched_except_edma_tx --compare-edma-tx
    compare a a2 drift matched
    uv run --offline --no-project python -B "$h/completion-factorial.py" "$out" > "$out/factorial.json"
else
    run_load b "$candidate"
    run_load a2 --irq-diagnostic=reo-all
    compare a b ab "$flag" "$contrast"
    compare a2 b a2b "$flag" "$contrast"
    compare a a2 drift matched
fi
echo "COMPLETION_AFFINITY_COMPLETE $(date -Is)"
