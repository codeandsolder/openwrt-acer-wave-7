#!/usr/bin/env bash
# Same-boot spread/REO-all/spread/TX0/spread contrast, with pinned TCP tuples.
set -Eeuo pipefail
umask 077
fail(){ echo "IRQ_REFINEMENT_FAIL $*" >&2; exit 1; }
[[ $# == 2 || $# == 3 ]] || fail 'usage: RUN OUTPUT [a|b]'
flow_plan=${3:-a}
[[ $flow_plan == a || $flow_plan == b ]] || fail 'flow plan'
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
exec 8<>"$lock"
flock -n 8 || fail 'lab busy'
h=$(dirname "$(realpath "$0")")
mkdir -m 700 "$out"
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
run_load a --irq-diagnostic
run_load b --irq-diagnostic=reo-all
run_load a2 --irq-diagnostic
contrast a b reo-all --compare-irq
contrast a2 b reo-all-a2 --compare-irq
contrast a a2 drift-reo-all
run_load c --irq-diagnostic=tx0
run_load a3 --irq-diagnostic
contrast a2 c tx0 --compare-irq
contrast a3 c tx0-a3 --compare-irq
contrast a2 a3 drift-tx0
echo "IRQ_REFINEMENT_COMPLETE $(date -Is)"
