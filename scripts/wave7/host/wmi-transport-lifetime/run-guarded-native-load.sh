#!/usr/bin/env bash
# Qualify a new control or profiling image with an exact rollback parent.
# Unlike A/B/A, this does not assert that diagnostic and normal kernels
# are comparable. A failed candidate load always requests restoration.
set -Eeuo pipefail
umask 077
fail(){ echo "GUARDED_NATIVE_LOAD_FAIL $*" >&2; exit 1; }
[[ $# -ge 5 ]] || fail 'usage: CANDIDATE PARENT PREDECESSOR_RUN OUTPUT --keep-qualified|--restore LOAD_OPTIONS...|--association-diagnostic'
candidate=$(realpath -e "$1")
parent=$(realpath -e "$2")
prev=$(realpath -e "$3")
out=$(realpath -m "$4")
disposition=$5
shift 5
[[ $disposition == --keep-qualified || $disposition == --restore ]] || fail 'disposition'
if [[ ${1:-} == --association-diagnostic ]]; then
    [[ $# == 1 && $disposition == --restore ]] || fail 'association diagnostic requires restoration and no load options'
fi
lab=/home/jan/firmware/wave7/trials
[[ "$candidate" == "$lab"/* && "$parent" == "$lab"/* && "$candidate" != "$parent" &&
   "$prev" == "$parent"/runs/native-* && "$out" == "$candidate"/harness-verification/* ]] || fail 'trial directory'
h=$(dirname "$(realpath "$0")")
t="$h/../secondary-ap/trial-native-image.sh"
lock="$lab/20261120-secondary-ap-guard8/.lab-control.lock"
[[ -f $lock && ! -L $lock && -O $lock ]] || fail 'lab lock'
if [[ ! /proc/self/fd/8 -ef "$lock" ]]; then exec 8<>"$lock"; fi
flock -n 8 || fail 'lab busy'
[[ $(cat "$prev/status") == SOAK_PASS ]] || fail 'predecessor soak'
bash "$t" --verify-artifacts "$candidate" "$parent"
bash "$t" --verify-artifacts "$parent" "$candidate"
source "$(dirname "$(realpath "$0")")/trial-output.sh"
create_trial_output "$candidate" "$out"
exec > >(tee "$out/wrapper.log") 2>&1
printf '%s\n' "$disposition" "$@" > "$out/plan.txt"
bash "$t" --run-native "$candidate" "$parent" "$prev" | tee "$out/candidate-native.log"
run=$(sed -n 's/^RUN_DIR=//p' "$out/candidate-native.log" | tail -1)
[[ "$run" == "$candidate"/runs/native-* ]] || fail 'candidate run identity'
[[ $(cat "$run/status") == SOAK_PASS ]] || fail 'candidate did not qualify; inspect supervisor result'
printf '%s\n' "$run" > "$out/candidate-run.txt"
load_rc=0
load_dir="$candidate/harness-verification/${out##*/}-load"
if [[ ${1:-} == --association-diagnostic ]]; then
    bash "$h/run-association-diagnostic.sh" "$run" "$load_dir" || load_rc=$?
    if (( ! load_rc )); then
        rg -q '^ASSOCIATION_DIAGNOSTIC_COMPLETE ' "$load_dir/wrapper.log" || load_rc=1
    fi
else
    bash "$h/run-band-load.sh" "$run" "$load_dir" "$@" || load_rc=$?
    if (( ! load_rc )); then
        rg -q '^BAND_LOAD_COMPLETE ' "$load_dir/wrapper.log" || load_rc=1
    fi
fi
printf '%s\n' "$load_dir" > "$out/load-dir.txt"
if (( load_rc )) || [[ $disposition == --restore ]]; then
    bash "$t" --run-native "$parent" "$candidate" "$run" | tee "$out/restore-native.log"
    restored=$(sed -n 's/^RUN_DIR=//p' "$out/restore-native.log" | tail -1)
    [[ "$restored" == "$parent"/runs/native-* && $(cat "$restored/status") == SOAK_PASS ]] || fail 'parent restoration'
    printf '%s\n' "$restored" > "$out/restored-run.txt"
fi
(( ! load_rc )) || fail "load failed rc=$load_rc; parent restored"
echo "GUARDED_NATIVE_LOAD_COMPLETE $(date -Is)"
