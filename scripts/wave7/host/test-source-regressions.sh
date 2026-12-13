#!/usr/bin/env bash
# Run the production actual-source regressions against prepared Linux and
# backports trees. Select tests by name to avoid rebuilding unrelated fixtures.
set -euo pipefail
if (( $# < 4 )); then
    echo "usage: $0 KERNEL BACKPORTS UCODE OUTPUT [TEST ...]" >&2
    exit 2
fi
root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
kernel=$(realpath -e "$1")
backports=$(realpath -e "$2")
ucode=$(realpath -e "$3")
output=$(realpath -m "$4")
shift 4
ath="$backports/drivers/net/wireless/ath/ath12k"
ppe="$kernel/drivers/net/ethernet/qualcomm/ppe"
rtl="$kernel/drivers/net/dsa/realtek/rtl8365mb_main.c"
wifi="$root/wmi-transport-lifetime"
[[ -f "$ppe/edma.c" && -f "$rtl" && -f "$ath/wifi7/dp_tx.c" && -f "$backports/net/mac80211/tx.c" && -x "$ucode" ]]
tests=(packet-steering edma-ds edma-ds-provider ppe-flow-engine dma-no-bounce edma-rx edma-tx rtl-policy rtl-recovery
       tx-aql-ownership tx-completion-batching tx-retirement-batch monitor-refill
       tx-scatter-gather tx-tso wmi-service-capabilities)
if (( $# == 0 )); then set -- "${tests[@]}"; fi
declare -A seen=()
for test in "$@"; do
    found=false
    for candidate in "${tests[@]}"; do
        if [[ "$candidate" == "$test" ]]; then found=true; break; fi
    done
    [[ "$found" == true && ! -v 'seen[$test]' ]] || {
        echo "unknown or repeated test: $test" >&2
        exit 2
    }
    seen[$test]=1
done
# Evidence is append-only. A selected rerun gets a separate output directory.
[[ ! -e "$output" && ! -L "$output" ]] || {
    echo "output already exists: $output" >&2
    exit 2
}
mkdir "$output"
run_test() {
    local name=$1
    local -a args
    case "$name" in
        packet-steering) args=("$wifi/test-packet-steering.py" "$ucode" "$output/$name");;
        edma-ds) args=("$root/edma-feature-init/test-ds-resources.py" "$ppe" "$output/$name");;
        edma-ds-provider) args=("$root/edma-feature-init/test-ds-provider.py" "$ppe" "$output/$name");;
        ppe-flow-engine) args=("$root/edma-feature-init/test-flow-engine.py" "$ppe" "$output/$name");;
        dma-no-bounce) args=("$root/edma-feature-init/test-dma-no-bounce.py" "$kernel" "$output/$name");;
        edma-rx) args=("$root/edma-feature-init/test-rx-ownership.py" "$ppe" "$output/$name");;
        edma-tx) args=("$root/edma-tx-ownership/test-ownership.py" "$kernel" "$output/$name");;
        rtl-policy) args=("$root/rtl8367d-trunk-health/test-policy.py" "$rtl");;
        rtl-recovery) args=("$root/rtl8367d-trunk-health/test-native-recovery.py" "$rtl");;
        tx-aql-ownership|tx-retirement-batch|monitor-refill)
            args=("$wifi/test-$name.py" "$backports" "$output/$name");;
        tx-completion-batching|tx-scatter-gather|tx-tso|wmi-service-capabilities)
            args=("$wifi/test-$name.py" "$ath" "$output/$name");;
        *) return 2;;
    esac
    uv run --offline --no-project python -B "${args[@]}"
}
failures=0
for test in "$@"; do
    printf '=== %s\n' "$test"
    if run_test "$test" > "$output/$test.log" 2>&1; then
        cat "$output/$test.log"
        printf '%s\tPASS\n' "$test" >> "$output/results.tsv"
    else
        cat "$output/$test.log" >&2
        printf '%s\tFAIL\n' "$test" >> "$output/results.tsv"
        failures=$((failures+1))
    fi
done
(( failures == 0 ))
echo "WAVE7_SOURCE_REGRESSIONS_PASS tests=$#"
