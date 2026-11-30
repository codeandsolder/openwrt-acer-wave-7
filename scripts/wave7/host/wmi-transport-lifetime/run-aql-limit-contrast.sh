#!/usr/bin/env bash
# Same image, same boot, same affinity, same TCP flow plan; only BE high changes.
set -Eeuo pipefail
umask 077
fail(){ echo "AQL_LIMIT_CONTRAST_FAIL $*" >&2; exit 1; }
[[ $# == 4 ]] || fail 'usage: RUN OUTPUT HIGH_US FLOW'
run=$(realpath -e "$1")
base=$(dirname "$(dirname "$run")")
out=$(realpath -m "$2")
high=$3
flow=$4
[[ $high =~ ^[1-9][0-9]{0,8}$ ]] || fail 'AQL limit'
source "$(dirname "$(realpath "$0")")/flow-plan-options.sh"
resolve_flow_plan "$flow" >/dev/null || fail 'flow plan'
lab=/home/jan/firmware/wave7/trials
[[ "$run" == "$lab"/*/runs/native-* && "$out" == "$base"/harness-verification/* ]] || fail 'trial directory'
[[ $(cat "$run/status") == SOAK_PASS && $(jq -er .band_profile "$base/native-manifest.json") == 6g160 ]] || fail 'AP soak/profile'
lock="$lab/20261120-secondary-ap-guard8/.lab-control.lock"
[[ -f $lock && ! -L $lock && -O $lock ]] || fail 'lab lock'
if [[ ! /proc/self/fd/8 -ef "$lock" ]]; then exec 8<>"$lock"; fi
flock -n 8 || fail 'lab busy'
h=$(dirname "$(realpath "$0")")
source "$h/trial-output.sh"
create_trial_output "$base" "$out"
exec > >(tee "$out/wrapper.log") 2>&1
jq -cn --argjson high "$high" --arg flow "$flow" '{high_us:$high,flow_plan:$flow,irq_plan:"reo-all"}' > "$out/contrast-plan.json"
run_load(){
    local tag=$1 dir="$base/harness-verification/${out##*/}-$1" case_path
    shift
    bash "$h/run-band-load.sh" "$run" "$dir" --irq-diagnostic=reo-all "--flow-plan=$flow" "$@"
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
    if (( $# )); then jq -e --argjson high "$high" '.matched_except_aql_limit == true and .candidate.identity.aql_limit_profile.requested_high_us == $high' "$out/$name.json" >/dev/null
    else jq -e '.matched == true' "$out/$name.json" >/dev/null; fi
}
run_load a
run_load b "--aql-be-high=$high"
run_load a2
contrast a b ab --compare-aql-limit
contrast a2 b a2b --compare-aql-limit
contrast a a2 drift
uv run --offline --no-project python -B "$h/module-ab-summary.py" "$out" aql > "$out/summary.json"
echo "AQL_LIMIT_CONTRAST_COMPLETE $(date -Is)"
