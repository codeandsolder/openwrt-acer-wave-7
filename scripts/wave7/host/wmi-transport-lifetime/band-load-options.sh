source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/flow-plan-options.sh"
# Parse independent measurement and observer controls; caller provides fail().
parse_band_load_options(){
    resume=''
    rate_diagnostic=0
    irq_diagnostic=0
    irq_plan=spread
    single_link=0
    tso_payload=none
    rps_mask=none
    profile_args=()
    flow_plan=a
    ppe_seed=''
    reo_seed=''
    aql_be_high=''
    bridge_table=''
    local mode='' observer='' flow_set=0 arg
    for arg in "$@"; do
        case "$arg" in
            --bridge-table=*)
                [[ -z $bridge_table && $arg =~ ^--bridge-table=(wave7_bridge_[0-9a-f]{12})$ ]] || fail 'bridge table pin'
                bridge_table=${BASH_REMATCH[1]} ;;
            --flow-plan=*)
                (( ! flow_set )) || fail 'duplicate flow plan'
                flow_plan=${arg#*=}; flow_set=1 ;;
            --require-ppe-seed=*)
                [[ -z $ppe_seed && $arg =~ ^--require-ppe-seed=([a-f0-9]{8})$ ]] || fail 'PPE seed pin'
                ppe_seed=${BASH_REMATCH[1]} ;;
            --require-reo-seed=*)
                [[ -z $reo_seed && $arg =~ ^--require-reo-seed=([a-f0-9]{64})$ ]] || fail 'REO seed pin'
                reo_seed=${BASH_REMATCH[1]} ;;
            --aql-be-high=*)
                [[ -z $aql_be_high && $arg =~ ^--aql-be-high=([1-9][0-9]{0,8})$ ]] || fail 'AQL high limit'
                aql_be_high=${BASH_REMATCH[1]} ;;
            --profile=perf|--profile=pmu)
                [[ -z $observer ]] || fail 'one profiler per load'
                observer=${arg#*=} ;;
            --rate-diagnostic|--single-link|--edma-tx-diagnostic|--completion-affinity-both|--rps-diagnostic=0|--rps-diagnostic=f|--tso-payload=on|--tso-payload=off|--irq-diagnostic|--irq-diagnostic=reo2|--irq-diagnostic=tx0|--irq-diagnostic=reo-all|--irq-diagnostic=reo-tx)
                [[ -z $mode && -z $resume ]] || fail 'one load mode'
                mode=$arg ;;
            --*) fail "unknown load option $arg" ;;
            *)
                [[ -z $mode && -z $resume ]] || fail 'one load mode'
                resume=$(realpath -e "$arg") || fail 'resume path'
                [[ "$resume" == "$base"/harness-verification/* && "$resume" != "$out" ]] || fail 'resume matrix' ;;
        esac
    done
    resolve_flow_plan "$flow_plan" >/dev/null || fail "invalid flow plan"
    case "$mode" in
        '') ;;
        --single-link) single_link=1 ;;
        --rate-diagnostic) rate_diagnostic=1 ;;
        --edma-tx-diagnostic|--completion-affinity-both)
            single_link=1; irq_diagnostic=1; irq_plan=reo-all
            [[ $mode != --completion-affinity-both ]] || irq_plan=reo-tx
            profile_args+=(--ap-edma-tx-spread) ;;
        --rps-diagnostic=*)
            single_link=1; irq_diagnostic=1; irq_plan=reo-all; rps_mask=${mode#*=} ;;
        --tso-payload=*)
            single_link=1; tso_payload=${mode#*=} ;;
        --irq-diagnostic*)
            irq_diagnostic=1
            if [[ $mode == *=* ]]; then irq_plan=${mode#*=}; fi ;;
    esac
    if [[ -n $aql_be_high ]]; then
        [[ -z $resume && $rate_diagnostic == 0 && $tso_payload == none && -z $observer ]] ||
            fail 'AQL limit requires an independent TCP load'
        single_link=1
        profile_args+=("--ap-aql-be-high=$aql_be_high")
    fi
    if [[ -n $bridge_table ]]; then
        [[ $mode == --irq-diagnostic=reo-all && -z $resume && -z $observer && -z $aql_be_high ]] ||
            fail 'bridge witness requires independent reo-all TCP load'
        profile_args+=("--ap-bridge-table=$bridge_table")
    fi
    if [[ -n $observer ]]; then
        [[ -z $resume && $rate_diagnostic == 0 && $tso_payload == none ]] ||
            fail 'profiler requires an independent TCP load'
        single_link=1
        profile_args+=("--ap-$observer")
    fi
}
