#!/usr/bin/env bash
# A/B/A module-only contrast on one immutable RF profile. Always restore the
# approved parent after a candidate with a successful native soak.
set -Eeuo pipefail
umask 077
fail(){ echo "PROFILED_MODULE_AB_FAIL $*" >&2; exit 1; }
[[ $# -ge 4 ]] || fail 'usage: CANDIDATE_DIR PARENT_DIR PREDECESSOR_RUN OUTPUT [--tso] [--irq-plan=spread|reo-all|reo2|tx0|reo-tx] [--flow-plan=a|b] [--require-reo-seed=SHA256] [--require-ppe-seed=HEX32] [--resume-restore PRIOR_OUTPUT]'
candidate=$(realpath -e "$1")
parent=$(realpath -e "$2")
prev=$(realpath -e "$3")
out=$(realpath -m "$4")
shift 4
a_mode=--single-link
b_mode=--single-link
irq_plan=spread
flow_plan=a
reo_seed=''
ppe_seed=''
resume=''
while (( $# )); do
    case "$1" in
        --tso) a_mode=--tso-payload=off; b_mode=--tso-payload=on ;;
        --irq-plan=spread|--irq-plan=reo-all|--irq-plan=reo2|--irq-plan=tx0|--irq-plan=reo-tx) irq_plan=${1#*=} ;;
        --flow-plan=a|--flow-plan=b) flow_plan=${1#*=} ;;
        --require-reo-seed=*) reo_seed=${1#*=}; [[ $reo_seed =~ ^[0-9a-f]{64}$ ]] || fail 'REO seed pin' ;;
        --require-ppe-seed=*) ppe_seed=${1#*=}; [[ $ppe_seed =~ ^[0-9a-f]{8}$ ]] || fail 'PPE seed pin' ;;
        --resume-restore) (( $# >= 2 )) || fail 'missing resume output'; resume=$(realpath -e "$2"); shift ;;
        *) fail "unknown option $1" ;;
    esac
    shift
done
irq_mode=--irq-diagnostic
[[ $irq_plan == spread ]] || irq_mode="--irq-diagnostic=$irq_plan"
seed_args=()
load_seed_args=()
[[ -z $reo_seed ]] || { seed_args+=(--require-reo-seed "$reo_seed"); load_seed_args+=("--require-reo-seed=$reo_seed"); }
[[ -z $ppe_seed ]] || { seed_args+=(--require-ppe-seed "$ppe_seed"); load_seed_args+=("--require-ppe-seed=$ppe_seed"); }
plan=$(jq -cn --arg ppe "$ppe_seed" --arg seed "$reo_seed" --arg a "$a_mode" --arg b "$b_mode" --arg irq "$irq_plan" --arg flow "$flow_plan" '{a_mode:$a,b_mode:$b,irq_plan:$irq,flow_plan:$flow,reo_seed:$seed,ppe_seed:$ppe}')
lab=/home/jan/firmware/wave7/trials
[[ "$candidate" == "$lab"/* && "$parent" == "$lab"/* && "$candidate" != "$parent" &&
   "$prev" == "$parent"/runs/native-* && "$out" == "$candidate"/harness-verification/* ]] || fail 'trial directory'
if [[ -n $resume ]]; then
    [[ $(cat "$resume/contrast-plan.json") == "$plan" ]] || fail 'resume contrast plan differs'
    [[ "$resume" == "$candidate"/harness-verification/* && "$resume" != "$out" &&
       $(cat "$prev/status") == ROLLED_BACK ]] || fail 'restore resume provenance'
    [[ $(sed -n 's/^RUN_DIR=//p' "$resume/restore-native.log" | tail -1) == "$prev" ]] ||
        fail 'restore record differs from prior trial'
else
    [[ $(cat "$prev/status") == SOAK_PASS ]] || fail 'predecessor soak'
fi
h=$(dirname "$(realpath "$0")")
t="$h/../secondary-ap/trial-native-image.sh"
lock="$lab/20261120-secondary-ap-guard8/.lab-control.lock"
[[ -f $lock && ! -L $lock && -O $lock ]] || fail 'lab lock'
if [[ ! /proc/self/fd/8 -ef "$lock" ]]; then exec 8<>"$lock"; fi
flock -n 8 || fail 'lab busy'
profile=$(jq -er .band_profile "$parent/native-manifest.json")
[[ "$profile" == "$(jq -er .band_profile "$candidate/native-manifest.json")" ]] || fail 'RF mismatch'
case "$profile" in 5g80|5g160) band=5 ;; 6g80|6g160) band=6 ;; *) fail 'RF profile' ;; esac
jq -en --slurpfile p "$parent/native-manifest.json" --slurpfile c "$candidate/native-manifest.json" --slurpfile r "$candidate/report.json" '
    $p[0] as $p | $c[0] as $c | $r[0] as $r |
    ($p.module_sha256 | keys) == ($c.module_sha256 | keys) and
    $r.status == "OFFLINE_VERIFIED" and $r.roundtrip_identical == true and
    $r.parent_sha256 == $p.image_sha256 and $r.image_sha256 == $c.image_sha256 and
    $r.fit_sha256 == $c.fit_sha256 and $r.revision == $c.revision and
    $r.builder_commit == $c.builder_commit and
    ($r.module_sha256 | length > 0) and
    ($c.module_sha256 | with_entries(select(.value != $p.module_sha256[.key]))) == $r.module_sha256
' >/dev/null || fail 'unattested module contrast'
bash "$t" --verify-artifacts "$candidate" "$parent"
source "$(dirname "$(realpath "$0")")/trial-output.sh"
create_trial_output "$candidate" "$out"
exec > >(tee "$out/wrapper.log") 2>&1
printf '%s\n' "$plan" > "$out/contrast-plan.json"
run_load(){
    local run=$1 tag=$2 mode=$3 base directory case_path
    base=$(dirname "$(dirname "$run")")
    directory="$base/harness-verification/${out##*/}-$tag"
    bash "$h/run-band-load.sh" "$run" "$directory" "$mode" "--flow-plan=$flow_plan" "${load_seed_args[@]}" || return 1
    rg -q '^BAND_LOAD_COMPLETE ' "$directory/wrapper.log" || return 1
    case_path=$(realpath -e "$(cat "$directory/single-$band-dir.txt")") || return 1
    [[ "$case_path" == "$run"/client-ab-* && $(cat "$case_path/status") == exit=0 ]] || return 1
    if [[ -n $reo_seed ]]; then
        jq -e --arg seed "$reo_seed" '.identity.reo_seed_witness | type == "object" and length == 2 and all(.[]; .seed == $seed)' "$directory/single-$band-qualified.json" >/dev/null || return 1
    fi
    if [[ -n $ppe_seed ]]; then
        jq -e --arg seed "$ppe_seed" '.identity.ppe_rss_witness.seed == $seed' "$directory/single-$band-qualified.json" >/dev/null || return 1
    fi
    printf '%s\n' "$case_path" > "$out/$tag-dir.txt"
}
contrast(){
    local a=$1 b=$2 mode=$3
    uv run --offline --no-project python -B "$h/compare-load.py" --band "$band" "${seed_args[@]}" "$(cat "$out/$a-dir.txt")" "$(cat "$out/$b-dir.txt")" > "$out/$mode.json" || return 1
    jq -e '.matched == true' "$out/$mode.json" >/dev/null
}
if [[ -n "$resume" ]]; then
    # Keep the original A/B run immutable. Revalidate every load and
    # comparison before using it as evidence for the resumed A2 phase.
    for tag in a-default a-spread b-default b-spread; do
        case_path=$(realpath -e "$(cat "$resume/$tag-dir.txt")")
        case "$tag" in a-*) source_dir=$parent ;; b-*) source_dir=$candidate ;; esac
        [[ "$case_path" == "$source_dir"/runs/native-*/client-ab-* &&
           $(cat "$case_path/status") == exit=0 ]] || fail 'resume load provenance'
        printf '%s\n' "$case_path" > "$out/$tag-dir.txt"
    done
    printf '%s\n' "$resume" > "$out/resumed-from.txt"
    contrast a-default b-default ab-default
    contrast a-spread b-spread ab-spread
    for mode in ab-default ab-spread; do
        cmp "$out/$mode.json" "$resume/$mode.json" || fail 'resume contrast differs'
    done
    run=$prev
    rc=0
else
    run_load "$prev" a-default "$a_mode"
    run_load "$prev" a-spread "$irq_mode"
    bash "$t" --run-native "$candidate" "$parent" "$prev" | tee "$out/candidate-native.log"
    run=$(sed -n 's/^RUN_DIR=//p' "$out/candidate-native.log" | tail -1)
    [[ "$run" == "$candidate"/runs/native-* && $(cat "$run/status") == SOAK_PASS ]] || fail 'candidate soak'
    printf '%s\n' "$run" > "$out/candidate-run.txt"
    rc=0
    run_load "$run" b-default "$b_mode" || rc=1
    if (( ! rc )); then run_load "$run" b-spread "$irq_mode" || rc=1; fi
    if (( ! rc )); then
        contrast a-default b-default ab-default || rc=1
        contrast a-spread b-spread ab-spread || rc=1
    fi
fi
# Restore through the same independent guarded supervisor, not an ad-hoc flash.
bash "$t" --run-native "$parent" "$candidate" "$run" | tee "$out/restore-native.log"
restored=$(sed -n 's/^RUN_DIR=//p' "$out/restore-native.log" | tail -1)
[[ "$restored" == "$parent"/runs/native-* && $(cat "$restored/status") == SOAK_PASS ]] || fail 'parent restoration'
printf '%s\n' "$restored" > "$out/restored-run.txt"
(( ! rc )) || fail 'candidate load/contrast failed; parent restored'
run_load "$restored" a2-default "$a_mode"
run_load "$restored" a2-spread "$irq_mode"
contrast a-default a2-default drift-default
contrast a-spread a2-spread drift-spread
contrast a2-default b-default a2b-default
contrast a2-spread b-spread a2b-spread
echo "PROFILED_MODULE_AB_COMPLETE $(date -Is)"
