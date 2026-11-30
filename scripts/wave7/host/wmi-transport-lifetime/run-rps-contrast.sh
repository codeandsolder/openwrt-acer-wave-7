#!/usr/bin/env bash
# Exact same-boot Ethernet steering A/B/A, keeping the REO-all IRQ plan.
set -Eeuo pipefail
umask 077
fail(){ echo "RPS_CONTRAST_FAIL $*" >&2; exit 1; }
[[ $# == 3 ]] || fail 'usage: RUN OUTPUT MASK(0|f)'
run=$(realpath -e "$1")
base=$(dirname "$(dirname "$run")")
out=$(realpath -m "$2")
mask=$3
[[ $mask == 0 || $mask == f ]] || fail 'RPS mask'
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
run_load(){
    local tag=$1 option=$2 dir="$base/harness-verification/${out##*/}-$1" case_path
    bash "$h/run-band-load.sh" "$run" "$dir" "$option" --flow-plan=a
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
    if (( $# )); then jq -e '.matched_except_rps == true' "$out/$name.json" >/dev/null
    else jq -e '.matched == true' "$out/$name.json" >/dev/null; fi
}
run_load a --irq-diagnostic=reo-all
run_load b "--rps-diagnostic=$mask"
run_load a2 --irq-diagnostic=reo-all
contrast a b ab --compare-rps
contrast a2 b a2b --compare-rps
contrast a a2 drift
echo "RPS_CONTRAST_COMPLETE $(date -Is)"
