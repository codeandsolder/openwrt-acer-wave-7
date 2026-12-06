#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$(realpath "$0")")"
source band-load-options.sh
fail(){ exit 17; }
seed=106fa7782cdda329d52cf97c5b110cf0714e22cb56aaa61b0cca01d68998d04b
parse_band_load_options
[[ $single_link == 0 && $irq_diagnostic == 0 && ${#profile_args[@]} == 0 && $flow_plan == a ]]
for observer in perf pmu; do
    for mode in --single-link --irq-diagnostic=reo-all --irq-diagnostic=reo-tx --edma-tx-diagnostic --completion-affinity-both --rps-diagnostic=f; do
        parse_band_load_options "--profile=$observer" "--require-reo-seed=$seed" "$mode" --flow-plan=b --require-ppe-seed=106fa778
        [[ $single_link == 1 && $flow_plan == b && $reo_seed == "$seed" && $ppe_seed == 106fa778 && ${profile_args[-1]} == --ap-$observer ]]
        if [[ $mode == --edma-tx-diagnostic || $mode == --completion-affinity-both ]]; then
            [[ ${profile_args[0]} == --ap-edma-tx-spread && ${#profile_args[@]} == 2 ]]
        else
            [[ ${#profile_args[@]} == 1 ]]
        fi
    done
done
reject(){ if (parse_band_load_options "$@"); then echo "accepted invalid options: $*" >&2; exit 1; else [[ $? == 17 ]]; fi; }
reject --profile=perf --profile=pmu
reject --profile=perf --tso-payload=on
reject --profile=perf --rate-diagnostic
reject --single-link --irq-diagnostic
reject --flow-plan=a --flow-plan=b
reject --require-ppe-seed=106fa778 --require-ppe-seed=106fa778
reject "--require-reo-seed=$seed" "--require-reo-seed=$seed"
reject --require-ppe-seed=BAD
reject --require-reo-seed=bad
reject --unknown
echo BAND_LOAD_OPTIONS_PASS
parse_band_load_options --irq-diagnostic=reo-all --flow-plan=b --aql-be-high=18000
[[ $single_link == 1 && $irq_plan == reo-all && $flow_plan == b && ${profile_args[0]} == --ap-aql-be-high=18000 ]]
reject --aql-be-high=0
reject --aql-be-high=18000 --aql-be-high=20000
reject --aql-be-high=18000 --profile=perf
reject --aql-be-high=18000 --tso-payload=on
reject --aql-be-high=18000 --rate-diagnostic
echo AQL_LIMIT_OPTIONS_PASS
parse_band_load_options --irq-diagnostic=reo-all --flow-plan=c
[[ $flow_plan == c && $(resolve_flow_plan c | jq -er .streams) == 8 ]]
reject --flow-plan=nonexistent
echo FLOW_PLAN_OPTIONS_PASS

table=wave7_bridge_0123456789ab
parse_band_load_options --irq-diagnostic=reo-all "--bridge-table=$table"
[[ ${profile_args[-1]} == --ap-bridge-table=$table ]]
reject "--bridge-table=$table" --single-link
reject "--bridge-table=$table" --irq-diagnostic=reo-all --profile=perf
reject --bridge-table=invalid --irq-diagnostic=reo-all
reject "--bridge-table=$table" "--bridge-table=$table" --irq-diagnostic=reo-all
echo BRIDGE_TABLE_OPTIONS_PASS
