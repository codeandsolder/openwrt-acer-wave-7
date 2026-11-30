#!/usr/bin/env bash
# Same-boot single or combined IRQ contrasts with pinned TCP tuples.
set -Eeuo pipefail
umask 077
fail(){ echo "IRQ_REFINEMENT_FAIL $*" >&2; exit 1; }
[[ $# -ge 2 && $# -le 4 ]] || fail 'usage: RUN OUTPUT [FLOW] [reo-all|tx0|both]'
flow_plan=${3:-a}
source "$(dirname "$(realpath "$0")")/flow-plan-options.sh"
resolve_flow_plan "$flow_plan" >/dev/null || fail 'flow plan'
refinement=${4:-both}
case "$refinement" in reo-all|tx0|both) ;; *) fail 'IRQ contrast';; esac
lab=/home/jan/firmware/wave7/trials
run=$(realpath -e "$1")
base=$(dirname "$(dirname "$run")")
out=$(realpath -m "$2")
[[ "$run" == "$lab"/*/runs/native-* && "$out" == "$base"/harness-verification/* ]] || fail 'trial directory'
[[ $(cat "$run/status") == SOAK_PASS ]] || fail 'AP soak incomplete'
profile=$(jq -er .band_profile "$base/native-manifest.json")
[[ $profile == 6g160 ]] || fail 'requires current QCN6432 6g160 control'
lock="$lab/20261120-secondary-ap-guard8/.lab-control.lock"
[[ -f $lock && ! -L $lock && -O $lock ]] || fail 'lab lock'
if [[ ! /proc/self/fd/8 -ef "$lock" ]]; then exec 8<>"$lock"; fi
flock -n 8 || fail 'lab busy'
h=$(dirname "$(realpath "$0")")
source "$(dirname "$(realpath "$0")")/trial-output.sh"
create_trial_output "$base" "$out"
exec > >(tee "$out/wrapper.log") 2>&1
run_load(){
    local tag=$1 option=$2 dir="$base/harness-verification/${out##*/}-$1" case_path
    bash "$h/run-band-load.sh" "$run" "$dir" "$option" "--flow-plan=$flow_plan"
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
    if (( $# )); then jq -e '.matched_except_irq == true' "$out/$name.json" >/dev/null
    else jq -e '.matched == true' "$out/$name.json" >/dev/null; fi
}
printf '%s\n' "$flow_plan $refinement" > "$out/contrast-plan.txt"
run_load a --irq-diagnostic
if [[ $refinement != tx0 ]]; then
    run_load b --irq-diagnostic=reo-all
    run_load a2 --irq-diagnostic
    contrast a b reo-all --compare-irq
    contrast a2 b reo-all-a2 --compare-irq
    contrast a a2 drift-reo-all
fi
if [[ $refinement != reo-all ]]; then
    before=a
    [[ $refinement != both ]] || before=a2
    run_load c --irq-diagnostic=tx0
    run_load a3 --irq-diagnostic
    contrast "$before" c tx0 --compare-irq
    contrast a3 c tx0-a3 --compare-irq
    contrast "$before" a3 drift-tx0
fi
echo "IRQ_REFINEMENT_COMPLETE $(date -Is)"
