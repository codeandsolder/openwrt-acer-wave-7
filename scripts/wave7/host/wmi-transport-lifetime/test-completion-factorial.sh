#!/usr/bin/env bash
# Execute the actual option and orchestration fragments without a router.
set -Eeuo pipefail
cd "$(dirname "$(realpath "$0")")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail(){ echo "fixture failure: $*" >&2; exit 1; }
for option in --edma-tx-diagnostic --completion-affinity-both; do
    set -- run out "$option"
    single_link=0 irq_diagnostic=0 irq_plan=spread profile_args=()
    source <(sed -n '/^if \[\[ \$# -ge 3 \]\]; then$/,/^fi$/p' run-band-load.sh)
    [[ $single_link == 1 && $irq_diagnostic == 1 && ${profile_args[*]} == --ap-edma-tx-spread ]]
    if [[ $option == --edma-tx-diagnostic ]]; then
        [[ $irq_plan == reo-all ]]
    else
        [[ $irq_plan == reo-tx ]]
    fi
done
run_load(){ printf 'load %s\n' "$*" >> "$tmp/trace"; }
compare(){ printf 'compare %s\n' "$*" >> "$tmp/trace"; }
uv(){ printf 'summary\n' >> "$tmp/trace"; }
h=.; out=$tmp
set -- run out factorial
source <(sed -n '/^run_load a --irq-diagnostic=reo-all$/,$p' run-completion-affinity-contrast.sh)
diff -u - "$tmp/trace" <<'EXPECT'
load a --irq-diagnostic=reo-all
load wifi --irq-diagnostic=reo-tx
load both --completion-affinity-both
load edma --edma-tx-diagnostic
load a2 --irq-diagnostic=reo-all
compare a wifi a-wifi matched_except_irq --compare-irq
compare a edma a-edma matched_except_edma_tx --compare-edma-tx
compare wifi both wifi-both matched_except_edma_tx --compare-edma-tx
compare edma both edma-both matched_except_irq --compare-irq
compare a2 wifi a2-wifi matched_except_irq --compare-irq
compare a2 edma a2-edma matched_except_edma_tx --compare-edma-tx
compare a a2 drift matched
summary
EXPECT
echo COMPLETION_FACTORIAL_SHELL_PASS
