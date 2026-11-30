#!/usr/bin/env bash
# A/B/A module-only contrast on one immutable RF profile. Always restore the
# approved parent after a candidate with a successful native soak.
set -Eeuo pipefail
umask 077
fail(){ echo "PROFILED_MODULE_AB_FAIL $*" >&2; exit 1; }
[[ $# -ge 4 ]] || fail 'usage: CANDIDATE_DIR PARENT_DIR PREDECESSOR_RUN OUTPUT [--tso] [--loads=default|irq|both] [--irq-plan=spread|reo-all|reo2|tx0|reo-tx] [--flow-plan=NAME] [--require-reo-seed=SHA256] [--require-ppe-seed=HEX32] [--resume-restore PRIOR_OUTPUT | --reuse-control PRIOR_OUTPUT]'
candidate=$(realpath -e "$1")
parent=$(realpath -e "$2")
prev=$(realpath -e "$3")
out=$(realpath -m "$4")
shift 4
a_mode=--single-link
b_mode=--single-link
irq_plan=spread
loads=both
flow_plan=a
reo_seed=''
ppe_seed=''
resume=''
reuse=''
while (( $# )); do
    case "$1" in
        --loads=default|--loads=irq|--loads=both) loads=${1#*=} ;;
        --tso) a_mode=--tso-payload=off; b_mode=--tso-payload=on ;;
        --irq-plan=spread|--irq-plan=reo-all|--irq-plan=reo2|--irq-plan=tx0|--irq-plan=reo-tx) irq_plan=${1#*=} ;;
        --flow-plan=*) flow_plan=${1#*=} ;;
        --require-reo-seed=*) reo_seed=${1#*=}; [[ $reo_seed =~ ^[0-9a-f]{64}$ ]] || fail 'REO seed pin' ;;
        --require-ppe-seed=*) ppe_seed=${1#*=}; [[ $ppe_seed =~ ^[0-9a-f]{8}$ ]] || fail 'PPE seed pin' ;;
        --resume-restore) (( $# >= 2 )) || fail 'missing resume output'; resume=$(realpath -e "$2"); shift ;;
        --reuse-control) (( $# >= 2 )) || fail 'missing prior output'; reuse=$(realpath -e "$2"); shift ;;
        *) fail "unknown option $1" ;;
    esac
    shift
done
source "$(dirname "$(realpath "$0")")/flow-plan-options.sh"
resolve_flow_plan "$flow_plan" >/dev/null || fail "invalid flow plan"
[[ -z $resume || -z $reuse ]] || fail 'restore resume and control reuse are exclusive'
[[ -z $reuse || ( -n $reo_seed && -n $ppe_seed && $a_mode == --single-link ) ]] ||
    fail 'control reuse requires both seed pins and non-TSO loads'
irq_mode=--irq-diagnostic
[[ $irq_plan == spread ]] || irq_mode="--irq-diagnostic=$irq_plan"
case "$loads" in
    default) profiles=(default) ;;
    irq) profiles=(spread) ;;
    both) profiles=(default spread) ;;
esac
[[ $a_mode != --tso-payload=off || $loads != irq ]] || fail 'TSO contrast requires default load'
seed_args=()
load_seed_args=()
[[ -z $reo_seed ]] || { seed_args+=(--require-reo-seed "$reo_seed"); load_seed_args+=("--require-reo-seed=$reo_seed"); }
[[ -z $ppe_seed ]] || { seed_args+=(--require-ppe-seed "$ppe_seed"); load_seed_args+=("--require-ppe-seed=$ppe_seed"); }
plan=$(jq -cn --arg loads "$loads" --arg ppe "$ppe_seed" --arg seed "$reo_seed" --arg a "$a_mode" --arg b "$b_mode" --arg irq "$irq_plan" --arg flow "$flow_plan" '{a_mode:$a,b_mode:$b,irq_plan:$irq,flow_plan:$flow,reo_seed:$seed,ppe_seed:$ppe,loads:$loads}')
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
    directory=$(contrast_load_output "$base" "$out" "$tag") || return 1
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
# All selected profiles use identical controls in every phase. The TSO
# default-load treatment is the sole deliberate within-profile difference.
load_selected(){
    local run=$1 tag=$2 profile mode
    for profile in "${profiles[@]}"; do
        case "$profile:$tag" in
            default:b) mode=$b_mode ;;
            default:*) mode=$a_mode ;;
            spread:*) mode=$irq_mode ;;
        esac
        run_load "$run" "$tag-$profile" "$mode" || return 1
    done
}
compare_selected(){
    local a=$1 b=$2 prefix=$3 profile
    for profile in "${profiles[@]}"; do
        contrast "$a-$profile" "$b-$profile" "$prefix-$profile" || return 1
    done
}
if [[ -n "$resume" ]]; then
    # Keep the original A/B run immutable. Revalidate every load and
    # comparison before using it as evidence for the resumed A2 phase.
    for phase in a b; do
        case "$phase" in a) source_dir=$parent ;; b) source_dir=$candidate ;; esac
        for profile in "${profiles[@]}"; do
            tag="$phase-$profile"
            case_path=$(realpath -e "$(cat "$resume/$tag-dir.txt")")
            [[ "$case_path" == "$source_dir"/runs/native-*/client-ab-* &&
               $(cat "$case_path/status") == exit=0 ]] || fail 'resume load provenance'
            printf '%s\n' "$case_path" > "$out/$tag-dir.txt"
        done
    done
    printf '%s\n' "$resume" > "$out/resumed-from.txt"
    compare_selected a b ab
    for profile in "${profiles[@]}"; do
        cmp "$out/ab-$profile.json" "$resume/ab-$profile.json" || fail 'resume contrast differs'
    done
    run=$prev
    rc=0
else
    if [[ -n $reuse ]]; then
        uv run --offline --no-project python -B "$h/reuse-module-control.py" "$reuse" "$prev" "$candidate" "$out/contrast-plan.json" "$band" > "$out/reused-control.json"
        for profile in "${profiles[@]}"; do
            case_path=$(jq -er --arg profile "$profile" '.controls[$profile]' "$out/reused-control.json")
            [[ "$case_path" == "$prev"/client-ab-* && $(cat "$case_path/status") == exit=0 ]] || fail 'reused control provenance'
            printf '%s\n' "$case_path" > "$out/a-$profile-dir.txt"
        done
    else
        load_selected "$prev" a
    fi
    # The independent supervisor still verifies the live predecessor boot,
    # image, health and runtime module closure before any candidate flash.
    bash "$t" --run-native "$candidate" "$parent" "$prev" | tee "$out/candidate-native.log"
    run=$(sed -n 's/^RUN_DIR=//p' "$out/candidate-native.log" | tail -1)
    [[ "$run" == "$candidate"/runs/native-* && $(cat "$run/status") == SOAK_PASS ]] || fail 'candidate soak'
    printf '%s\n' "$run" > "$out/candidate-run.txt"
    rc=0
    load_selected "$run" b || rc=1
    if (( ! rc )); then compare_selected a b ab || rc=1; fi
fi
# Restore through the same independent guarded supervisor, not an ad-hoc flash.
bash "$t" --run-native "$parent" "$candidate" "$run" | tee "$out/restore-native.log"
restored=$(sed -n 's/^RUN_DIR=//p' "$out/restore-native.log" | tail -1)
[[ "$restored" == "$parent"/runs/native-* && $(cat "$restored/status") == SOAK_PASS ]] || fail 'parent restoration'
printf '%s\n' "$restored" > "$out/restored-run.txt"
(( ! rc )) || fail 'candidate load/contrast failed; parent restored'
load_selected "$restored" a2
compare_selected a a2 drift
compare_selected a2 b a2b
for profile in "${profiles[@]}"; do
    uv run --offline --no-project python -B "$h/module-ab-summary.py" "$out" "$profile" > "$out/summary-$profile.json"
done
echo "PROFILED_MODULE_AB_COMPLETE $(date -Is)"
