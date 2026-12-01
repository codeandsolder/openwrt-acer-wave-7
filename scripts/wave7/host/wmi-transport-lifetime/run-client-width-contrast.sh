#!/usr/bin/env bash
# Same-boot A/B/A; each short case independently restores the original client.
set -Eeuo pipefail
umask 077
fail(){ echo "CLIENT_WIDTH_CONTRAST_FAIL $*" >&2; exit 1; }
[[ $# == 2 ]] || fail 'usage: RUN OUTPUT'
run=$(realpath -e "$1"); base=$(dirname "$(dirname "$run")"); out=$(realpath -m "$2")
lab=/home/jan/firmware/wave7/trials
[[ "$run" == "$lab"/*/runs/native-* && "$out" == "$base"/harness-verification/* ]] || fail 'trial directory'
lock="$lab/20261120-secondary-ap-guard8/.lab-control.lock"
[[ -f $lock && ! -L $lock && -O $lock ]] || fail 'lab lock'
if [[ ! /proc/self/fd/8 -ef "$lock" ]]; then exec 8<>"$lock"; fi
flock -n 8 || fail 'lab busy'
[[ $(cat "$run/status") == SOAK_PASS && $(jq -er .band_profile "$base/native-manifest.json") == 5g160 ]] || fail 'AP160 qualification'
h=$(dirname "$(realpath "$0")")
source "$h/trial-output.sh"
create_trial_output "$base" "$out"
exec > >(tee "$out/wrapper.log") 2>&1
cases=()
for label in a b a2; do
    result=$(contrast_load_output "$base" "$out" "$label")
    args=()
    [[ $label != b ]] || args=(--client-5g80)
    bash "$h/run-association-diagnostic.sh" "$run" "$result" "${args[@]}" || fail "$label observer/client restore"
    (cd "$result"; sha256sum --strict -c diagnostic.sha256) || fail "$label evidence seal"
    printf '%s\n' "$result" > "$out/$label-evidence.txt"
    cases+=("$result")
done
uv run --offline --no-project python -B "$h/summarize-client-width-contrast.py" "${cases[@]}" > "$out/contrast.json" || fail 'inconclusive peer-width witness'
sha256sum "$out/contrast.json" > "$out/contrast.sha256"
echo "CLIENT_WIDTH_CONTRAST_COMPLETE $(date -Is) verdict=$(jq -er .verdict "$out/contrast.json")"
