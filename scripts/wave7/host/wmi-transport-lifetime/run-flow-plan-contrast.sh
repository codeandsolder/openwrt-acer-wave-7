#!/usr/bin/env bash
# Same-boot diagnostic: change registered tuple/stream plans, not firmware.
set -Eeuo pipefail
umask 077
fail(){ echo "FLOW_PLAN_CONTRAST_FAIL $*" >&2; exit 1; }
[[ $# == 4 ]] || fail 'usage: RUN OUTPUT CONTROL_FLOW TREATMENT_FLOW'
run=$(realpath -e "$1")
base=$(dirname "$(dirname "$run")")
out=$(realpath -m "$2")
control=$3
treatment=$4
h=$(dirname "$(realpath "$0")")
source "$h/flow-plan-options.sh"
resolve_flow_plan "$control" >/dev/null || fail 'control flow plan'
resolve_flow_plan "$treatment" >/dev/null || fail 'treatment flow plan'
[[ $control != "$treatment" ]] || fail 'distinct flow plans required'
lab=/home/jan/firmware/wave7/trials
[[ "$run" == "$lab"/*/runs/native-* && "$out" == "$base"/harness-verification/* ]] || fail 'trial directory'
[[ $(cat "$run/status") == SOAK_PASS && $(jq -er .band_profile "$base/native-manifest.json") == 6g160 ]] || fail 'AP soak/profile'
lock="$lab/20261120-secondary-ap-guard8/.lab-control.lock"
[[ -f $lock && ! -L $lock && -O $lock ]] || fail 'lab lock'
if [[ ! /proc/self/fd/8 -ef "$lock" ]]; then exec 8<>"$lock"; fi
flock -n 8 || fail 'lab busy'
source "$h/trial-output.sh"
create_trial_output "$base" "$out"
exec > >(tee "$out/wrapper.log") 2>&1
jq -cn --arg control "$control" --arg treatment "$treatment" '{control:$control,treatment:$treatment,irq_plan:"reo-all"}' > "$out/contrast-plan.json"
run_load(){
    local tag=$1 flow=$2 dir="$base/harness-verification/${out##*/}-$1" case_path
    bash "$h/run-band-load.sh" "$run" "$dir" --irq-diagnostic=reo-all "--flow-plan=$flow"
    rg -q '^BAND_LOAD_COMPLETE ' "$dir/wrapper.log" || fail 'unqualified load'
    case_path=$(realpath -e "$(cat "$dir/single-6-dir.txt")")
    [[ "$case_path" == "$run"/client-ab-* && $(cat "$case_path/status") == exit=0 ]] || fail 'load identity'
    printf '%s\n' "$case_path" > "$out/$tag-dir.txt"
}
contrast(){
    local a=$1 b=$2 name=$3
    shift 3
    uv run --offline --no-project python -B "$h/compare-load.py" --band 6 "$@" \
        "$(cat "$out/$a-dir.txt")" "$(cat "$out/$b-dir.txt")" > "$out/$name.json"
    if (( $# )); then jq -e --arg c "$control" --arg t "$treatment" '.matched_except_flow == true and .baseline.identity.flow_plan == $c and .candidate.identity.flow_plan == $t' "$out/$name.json" >/dev/null
    else jq -e '.matched == true' "$out/$name.json" >/dev/null; fi
}
run_load a "$control"
run_load b "$treatment"
run_load a2 "$control"
contrast a b ab --compare-flow
contrast a2 b a2b --compare-flow
contrast a a2 drift
uv run --offline --no-project python -B "$h/module-ab-summary.py" "$out" flow > "$out/summary.json"
echo "FLOW_PLAN_CONTRAST_COMPLETE $(date -Is)"
