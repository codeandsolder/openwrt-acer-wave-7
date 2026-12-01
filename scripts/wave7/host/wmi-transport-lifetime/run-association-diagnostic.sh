#!/usr/bin/env bash
# Short association-only capture. A failed association is useful evidence,
# but a failed observer, incomplete trace or failed client restore is not.
set -Eeuo pipefail
umask 077
fail(){ echo "ASSOCIATION_DIAGNOSTIC_FAIL $*" >&2; exit 1; }
[[ $# == 2 ]] || fail 'usage: RUN OUTPUT'
run=$(realpath -e "$1")
base=$(dirname "$(dirname "$run")")
out=$(realpath -m "$2")
lab=/home/jan/firmware/wave7/trials
[[ "$run" == "$lab"/*/runs/native-* && "$out" == "$base"/harness-verification/* ]] || fail 'trial directory'
h=$(dirname "$(realpath "$0")")
lock="$lab/20261120-secondary-ap-guard8/.lab-control.lock"
[[ -f $lock && ! -L $lock && -O $lock ]] || fail 'lab lock'
if [[ ! /proc/self/fd/8 -ef "$lock" ]]; then exec 8<>"$lock"; fi
flock -n 8 || fail 'lab busy'
[[ $(cat "$run/status") == SOAK_PASS ]] || fail 'AP soak incomplete'
profile=$(jq -er .band_profile "$base/native-manifest.json")
case "$profile" in
    5g80|5g160) band=5 ;;
    6g80|6g160) band=6 ;;
    *) fail 'RF profile' ;;
esac
source "$h/trial-output.sh"
create_trial_output "$base" "$out"
exec > >(tee "$out/wrapper.log") 2>&1
boot=$(sed -n 's/^boot=//p' "$run/last-state.txt")
[[ $boot =~ ^[0-9a-f-]{36}$ ]] || fail 'boot identity'
rc=0
bash "$h/test-primary-client.sh" "$run" "--band=$band" --client-single-link --ap-association-trace | tee "$out/client.log" || rc=$?
trial=$(sed -n 's/^PRIMARY_CLIENT_TEST_DIR=//p' "$out/client.log" | tail -1)
[[ "$trial" == "$run"/client-ab-* && -d $trial && ! -L $trial ]] || fail 'client trial identity'
printf '%s\n' "$trial" > "$out/client-dir.txt"
printf '%s\n' "$rc" > "$out/client-exit.txt"
(cd "$trial"; sha256sum --strict -c SHA256SUMS > "$out/client-seal.txt") || fail 'client evidence seal'
rg -qx 'verified=1' "$trial/client-restore-status.txt" || fail 'client restoration'
rg -q "^CASE_COMPLETE band=$band client_rc=[0-9]+ " "$out/client.log" || fail 'case incomplete'
uv run --offline --no-project python -B "$h/summarize-mgmt-driver-lifetime.py" "$trial" --band "$band" > "$out/management.json" || fail 'management trace parse'
jq -e --arg boot "$(sed -n 's/^boot=//p' "$run/last-state.txt")" '
    .boot == $boot and .driver_trace_available and .driver_trace_captured and
    .userspace.submission_trace_available and (.attempts | length > 0)
' "$out/management.json" >/dev/null || fail 'missing management trace evidence'
# RF snapshots belong to the independently sealed client evidence.
for side in before after; do
    for ext in txt json; do
        [[ -s $trial/rf-$side.$ext ]] || fail "RF $side evidence"
        cp "$trial/rf-$side.$ext" "$out/"
    done
    jq -e --arg boot "$boot" --arg profile "$profile" '.boot == $boot and .profile == $profile' \
        "$out/rf-$side.json" >/dev/null || fail 'RF snapshot identity'
done
jq -e '.tx_ready == true' \
    "$out/rf-before.json" >/dev/null || fail 'RF preflight geometry/status/DFS'
[[ -s $trial/client-phy.txt ]] || fail 'client PHY capability evidence'
cp "$trial/client-phy.txt" "$out/"
(cd "$out"; sha256sum rf-before.txt rf-before.json rf-after.txt rf-after.json management.json client-phy.txt > diagnostic.sha256)
# Do not promote a failed association or turn this short case into a load result.
echo "ASSOCIATION_DIAGNOSTIC_COMPLETE $(date -Is) client_rc=$rc"
