#!/usr/bin/env bash
# Matched client-side reproduction of the secondary-activation NoC fault.
# Run only after the independently verified native primary-UMAC boot soak.
set -Eeuo pipefail
umask 077
lab=/home/jan/firmware/wave7/trials/20261120-secondary-ap-guard8
variant=upstream-prefix22-authorize-primary-mld-trace
client=/home/jan/scripts/wave7/client-validation
client_data=/home/jan/firmware/wave7/client-validation
fail(){ echo "PRIMARY_CLIENT_TEST_FAIL $*" >&2; exit 1; }
[[ $# -ge 1 ]] || fail 'expected verified trial run'
run=$(realpath -e "$1")
base=$(dirname "$(dirname "$run")")
[[ $base == /home/jan/firmware/wave7/trials/* && $run == "$base"/runs/native-* ]] || fail 'expected verified native trial run'
manifest="$base/native-manifest.json"
[[ -f $manifest && ! -L $manifest ]] || fail 'native manifest missing'
shift
bands=(5 24)
wired_capture=none
dhcp_boundaries=0
icmp_boundaries=0
ip6_observe=0
dual_hold=0
dual_soak=0
dual_load=0
dual_reconnect=0
reconnect_count=1
reconnect_datapath=0
ap_association_trace=0
ap_irq_plan=none
ap_rps_mask=none
ap_edma_tx=0
flow_plan=a
flow_plan_selected=0
ap_bridge_table=''
ap_aql=none
ap_aql_high=''
ap_pmu=0
ap_perf=0
ap_load_series=0
ap_rx_error_stats=0
ap_pmu_dir=""
ap_ring3_probe=0
ap_link_stats=0
ap_channel_survey=0
ap_htt_tx_stats=0
ap_htt_mlo_stats=0
ap_htt_rate_stats=0
ap_reo_command_stats=0
ap_tx_attempt_stats=0
tso_payload=none
client_pm_profile=""
client_stall_observe=0
ap_link_tool=""
client_rx_arg=--none
variant_mgmt_profile=--none
variant_reconnect_profile=--none
select_variant() {
    variant=$1
    variant_mgmt_profile=${2:---none}
    variant_reconnect_profile=${3:---none}
}
for arg in "$@"; do
    case "$arg" in
        --band=5) bands=(5) ;;
        --band=6) bands=(6) ;;
        --band=24) bands=(24) ;;
        --wired-capture)
            [[ $wired_capture == none ]] || fail 'one wired capture profile'
            wired_capture=icmp ;;
        --wired-ndp)
            [[ $wired_capture == none ]] || fail 'one wired capture profile'
            wired_capture=ndp ;;
        --client-ip6-observe) ip6_observe=1 ;;
        --client-stall-observe) client_stall_observe=1 ;;
        --dhcp-boundaries) dhcp_boundaries=1 ;;
        --icmp-boundaries) icmp_boundaries=1 ;;
        --client-dual-hold) dual_hold=1 ;;
        --client-dual-soak) dual_hold=1; dual_soak=1 ;;
        --client-load) dual_hold=1; dual_load=1 ;;
        --tso-payload=off|--tso-payload=on)
            [[ $tso_payload == none ]] || fail 'one TSO payload profile'
            tso_payload=${arg#--tso-payload=} ;;
        --client-reconnect) dual_hold=1; dual_reconnect=1 ;;
        --client-reconnect-twice) dual_hold=1; dual_reconnect=1; reconnect_count=2 ;;
        --reconnect-datapath) reconnect_datapath=1 ;;
        --ap-association-trace) ap_association_trace=1 ;;
        --ap-bridge-table=*)
            [[ -z $ap_bridge_table && $arg =~ ^--ap-bridge-table=(wave7_bridge_[0-9a-f]{12})$ ]] || fail 'bridge table pin'
            ap_bridge_table=${BASH_REMATCH[1]} ;;
        --flow-plan=*)
            (( !flow_plan_selected )) || fail 'one TCP flow plan'
            flow_plan=${arg#--flow-plan=}
            flow_plan_selected=1 ;;
        --ap-irq-plan=spread|--ap-irq-plan=reo2|--ap-irq-plan=tx0|--ap-irq-plan=reo-all|--ap-irq-plan=reo-tx)
            [[ $ap_irq_plan == none ]] || fail 'one IRQ plan'
            ap_irq_plan=${arg#--ap-irq-plan=} ;;
        --ap-ethernet-rps=0|--ap-ethernet-rps=f)
            [[ $ap_rps_mask == none ]] || fail 'one Ethernet RPS profile'
            ap_rps_mask=${arg#--ap-ethernet-rps=} ;;
        --ap-edma-tx-spread) ap_edma_tx=1 ;;
        --ap-pmu) ap_pmu=1 ;;
        --ap-perf) ap_perf=1 ;;
        --ap-load-series) ap_load_series=1 ;;
        --ap-rx-error-stats) ap_rx_error_stats=1 ;;
        --ap-aql-be-high=*)
            [[ $ap_aql == none && -z $ap_aql_high && $arg =~ ^--ap-aql-be-high=([1-9][0-9]{0,8})$ ]] || fail 'one AQL limit profile'
            ap_aql_high=${BASH_REMATCH[1]} ;;
        --ap-aql-on|--ap-aql-off)
            [[ $ap_aql == none && -z $ap_aql_high ]] || fail 'one AQL profile'
            if [[ $arg == --ap-aql-on ]]; then ap_aql=1; else ap_aql=0; fi ;;
        --ap-ring3-probe) ap_ring3_probe=1 ;;
        --ap-link-stats) ap_link_stats=1 ;;
        --ap-channel-survey) ap_channel_survey=1 ;;
        --ap-htt-tx-stats) ap_htt_tx_stats=1 ;;
        --ap-htt-rate-stats) ap_htt_tx_stats=1; ap_htt_rate_stats=1 ;;
        --ap-htt-mlo-stats) ap_htt_tx_stats=1; ap_htt_mlo_stats=1 ;;
        --ap-reo-command-stats) ap_reo_command_stats=1 ;;
        --ap-tx-attempt-stats) ap_tx_attempt_stats=1 ;;
        --client-pm=normal|--client-pm=deep-sleep-off|--client-pm=runtime-pm-off|--client-pm=both-off)
            [[ -z $client_pm_profile ]] || fail 'one client PM profile'
            client_pm_profile="--pm=${arg#--client-pm=}" ;;
        --client-rx-trace) client_rx_arg=--rx-data ;;
        --client-single-link) select_variant upstream-prefix22-authorize-single-link-trace --none --none ;;
        --client-single-link-5g80) select_variant upstream-prefix22-authorize-single-link-5g80-trace --none --none ;;
        --client-delayed-links) select_variant upstream-prefix22-authorize-delayed-links-trace --none --none ;;
        --client-delayed-links-fw20261016) select_variant upstream-prefix22-authorize-delayed-links-fw20261016 --none --none ;;
        --client-header-trace) select_variant upstream-prefix22-authorize-delayed-links-header-trace --none --none ;;
        --client-wtbl-trace) select_variant upstream-prefix22-authorize-delayed-links-wtbl-trace --none --none ;;
        --client-mld-order-trace) select_variant upstream-prefix22-authorize-delayed-links-mld-order-trace --none --none ;;
        --client-mld-rebind-trace) select_variant upstream-prefix22-authorize-delayed-links-mld-rebind-trace --none --none ;;
        --client-mld-len-trace) select_variant upstream-prefix22-authorize-delayed-links-mld-len-trace --none --none ;;
        --client-bss-presetup-trace) select_variant upstream-prefix22-authorize-delayed-links-bss-presetup-trace --none --none ;;
        --client-roc-duration-trace) select_variant upstream-prefix22-authorize-delayed-links-roc-duration-trace --none --none ;;
        --client-cnm-trace) select_variant upstream-prefix22-authorize-delayed-links-cnm-trace --none --none ;;
        --client-omac-trace) select_variant upstream-prefix22-authorize-delayed-links-omac-trace --none --none ;;
        --client-starec-split-trace) select_variant upstream-prefix22-authorize-delayed-links-starec-split-trace --none --none ;;
        --client-eht-first-trace) select_variant upstream-prefix22-authorize-delayed-links-eht-first-trace --none --none ;;
        --client-band-primary-trace) select_variant upstream-prefix22-authorize-delayed-links-band-primary-trace --none --none ;;
        --client-band-primary-tx-trace) select_variant upstream-prefix22-authorize-delayed-links-band-primary-tx-trace --none --none ;;
        --client-join-band1-trace) select_variant upstream-prefix22-authorize-delayed-links-join-band1-trace --none --none ;;
        --client-band-primary-txd-trace) select_variant upstream-prefix22-authorize-delayed-links-band-primary-txd-trace --none --none ;;
        --client-band-primary-immediate-trace) select_variant upstream-prefix22-authorize-delayed-links-band-primary-immediate-trace --none --none ;;
        --client-group-raw-trace) select_variant upstream-prefix22-authorize-delayed-links-group-raw-trace --none --none ;;
        --client-mgmt-tx-trace) select_variant upstream-prefix22-authorize-delayed-links-mgmt-tx-trace --mgmt-tx --none ;;
        --client-mgmt-fixed-link-trace) select_variant upstream-prefix22-authorize-delayed-links-mgmt-fixed-link-trace --mgmt-tx --none ;;
        --client-mgmt-wmm-trace) select_variant upstream-prefix22-authorize-delayed-links-mgmt-wmm-trace --mgmt-tx --none ;;
        --client-mgmt-mat-trace) select_variant upstream-prefix22-authorize-delayed-links-mgmt-mat-trace --mgmt-tx --none ;;
        --client-host-flush-trace) select_variant upstream-prefix22-authorize-delayed-links-host-flush-trace --mgmt-tx --none ;;
        --client-data-txs-trace) select_variant upstream-prefix22-authorize-delayed-links-data-txs-trace --mgmt-tx --none ;;
        --client-mgmt-privilege-trace) select_variant upstream-prefix22-authorize-delayed-links-mgmt-privilege-trace --mgmt-tx --none ;;
        --client-mgmt-privilege-flush-trace) select_variant upstream-prefix22-authorize-delayed-links-mgmt-privilege-flush-trace --mgmt-tx --reconnect-datapath ;;
        --client-reconnect-data-tokens-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-data-tokens-trace --mgmt-tx --reconnect-data-tokens ;;
        --client-reconnect-roc-owner-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-roc-owner-trace --mgmt-tx --reconnect-data-tokens ;;
        --client-reconnect-roc-owner-auto-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-roc-owner-auto-trace --mgmt-tx --reconnect-data-tokens ;;
        --client-reconnect-mld-teardown-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-mld-teardown-trace --mgmt-tx --reconnect-data-tokens ;;
        --client-reconnect-mld-record-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-mld-record-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-bss-detach-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-bss-detach-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-bss-retire-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-bss-retire-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-wcid-rotate-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-wcid-rotate-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-wcid-device-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-wcid-device-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-primary-eht-mld-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-primary-eht-mld-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-initial-split-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-initial-split-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-record-bands-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-record-bands-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-defer-eht-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-defer-eht-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-defer-mld-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-defer-mld-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-defer-mld-fw20261016-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-defer-mld-fw20261016-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-secondary-rebind-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-secondary-rebind-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-bss-rotate-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-bss-rotate-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-bss-slot-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-bss-slot-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-bss-clear-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-bss-clear-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-bss-init-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-bss-init-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-group-id-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-group-id-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-band-retire-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-band-retire-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-unassign-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-unassign-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-group-retire-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-group-retire-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-group-band-retire-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-group-band-retire-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-active-detach-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-active-detach-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-primary-first-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-primary-first-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-band-group-refresh-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-band-group-refresh-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-teardown-privilege-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-teardown-privilege-trace --mgmt-tx --reconnect-mld-record ;;
        --client-reconnect-roc-window-trace) select_variant upstream-prefix22-authorize-delayed-links-reconnect-roc-window-trace --mgmt-tx --reconnect-mld-record ;;
        *) fail 'invalid argument' ;;
    esac
done
if (( (dual_soak || dual_load || dual_reconnect) && ${#bands[@]} != 1 )); then fail "select one band per extended trial"; fi
if (( dual_soak + dual_load + dual_reconnect > 1 )); then fail "select one extended trial mode"; fi
if [[ $variant == upstream-prefix22-authorize-single-link-trace ]] && (( dual_hold && !dual_load )); then
    fail 'single-active-link variant supports short IPv4 or controlled TCP load, not dual-link hold/reconnect/soak'
fi
if (( reconnect_datapath )) && { (( !dual_reconnect )) ||
    [[ $variant_reconnect_profile == --none ]]; }; then
    fail "reconnect datapath capture requires a reconnect-capable variant"
fi
if (( dhcp_boundaries )) && { [[ $wired_capture != ndp ]] ||
    (( !ip6_observe || !reconnect_datapath )); }; then
    fail "DHCP boundaries require wired provisioning, client clock and reconnect traces"
fi
if (( icmp_boundaries && !reconnect_datapath )); then
    fail "ICMP boundaries require reconnect traces"
fi
if (( client_stall_observe )); then
    (( dual_soak && !dual_load && !dual_reconnect )) || fail 'stall trace requires isolated dual-stack hold'
    [[ $variant == upstream-prefix22-authorize-delayed-links-reconnect-teardown-privilege-trace ]] ||
        fail 'stall trace requires attested TX token trace variant'
fi
if (( ap_association_trace )); then
    (( !dual_hold && !dual_load && !dual_reconnect && ${#bands[@]} == 1 )) ||
        fail 'association trace requires one short association case'
    [[ $variant == upstream-prefix22-authorize-single-link-trace ||
       $variant == upstream-prefix22-authorize-single-link-5g80-trace ]] ||
        fail 'association trace requires the single-link client variant'
fi
if [[ $variant == upstream-prefix22-authorize-single-link-5g80-trace ]]; then
    (( ap_association_trace && ${#bands[@]} == 1 )) && [[ ${bands[0]} == 5 ]] ||
        fail '80 MHz peer control requires a short 5 GHz association trace'
fi
boundary_profiles=()
if (( dhcp_boundaries )); then boundary_profiles+=(dhcp4); fi
if (( icmp_boundaries )); then boundary_profiles+=(echo4); fi
if [[ -n $ap_bridge_table ]]; then
    (( dual_load && ${#bands[@]} == 1 )) && [[ ${bands[0]} == 6 &&
        $ap_irq_plan == reo-all && $variant == upstream-prefix22-authorize-single-link-trace ]] ||
        fail 'bridge table witness requires single-link 6 GHz reo-all TCP load'
    jq -e 'has("kernel_notes_sha256") and (.full_module_sha256 | has("nf_conntrack_bridge.ko"))' "$manifest" >/dev/null ||
        fail 'bridge-capable full kernel closure required'
fi
if (( flow_plan_selected && !dual_load )); then fail 'flow plan requires TCP load'; fi
if (( dual_load )); then
    source "$(dirname "$(realpath "$0")")/flow-plan-options.sh"
    flow_spec=$(resolve_flow_plan "$flow_plan") || fail 'invalid TCP flow plan'
    streams=$(jq -er .streams <<< "$flow_spec")
fi
if [[ $ap_irq_plan != none ]] && (( !dual_load )); then fail "IRQ profile requires isolated TCP load trial"; fi
if (( ap_edma_tx && (!dual_load || ${#bands[@]} != 1) )); then fail "EDMA TX profile requires single-band load"; fi
if [[ $ap_rps_mask != none ]] && (( !dual_load || ${#bands[@]} != 1 )); then fail "RPS profile requires single-band load"; fi
if (( (ap_pmu || ap_perf) && !dual_load )); then fail "PMU profile requires isolated TCP load trial"; fi
if (( ap_pmu && ap_perf )); then fail "PMU counters and sampling require separate trials"; fi
if (( ap_perf && ${#bands[@]} != 1 )); then fail "perf sampling requires one band per trial"; fi
if (( ap_load_series && !dual_load )); then fail "load series requires isolated TCP load trial"; fi
if (( ap_rx_error_stats && !dual_load )); then fail "RX error statistics require isolated TCP load trial"; fi
if [[ $ap_aql != none ]] && (( !dual_load )); then fail "AQL profile requires isolated TCP load trial"; fi
if [[ -n $ap_aql_high ]]; then
    (( dual_load && ap_load_series && !ap_pmu && !ap_perf && ${#bands[@]} == 1 )) ||
        fail 'AQL limit requires isolated single-band TCP load with series'
fi
if (( ap_ring3_probe )); then
    [[ ${#bands[@]} == 1 && ${bands[0]} == 24 && $variant == upstream-prefix22-authorize-single-link-trace ]] || fail "ring3 probe requires single-link 2.4 GHz case"
    (( !dual_hold && !dual_load && !dual_reconnect )) || fail "ring3 probe requires short isolated hold"
fi
if (( ap_link_stats && !dual_load )); then fail "link stats require isolated TCP load trial"; fi
if (( ap_channel_survey && !dual_load )); then fail "channel survey requires isolated TCP load trial"; fi
if (( ap_htt_tx_stats && !dual_load )); then fail "HTT TX stats require isolated TCP load trial"; fi
if (( ap_reo_command_stats && !dual_load )); then fail "REO command stats require isolated TCP load trial"; fi
if (( ap_tx_attempt_stats && !dual_load )); then fail "TX attempt stats require isolated TCP load trial"; fi
if [[ $tso_payload != none ]]; then
    [[ $ap_irq_plan == none ]] && (( dual_load && ${#bands[@]} == 1 )) || fail 'TSO witness requires single default-IRQ load'
    [[ $variant == upstream-prefix22-authorize-single-link-trace ]] || fail 'TSO witness requires one active link'
fi
if [[ -n $client_pm_profile ]] && (( !dual_load || dual_reconnect || dual_soak )); then
    fail 'client PM profile requires isolated TCP load trial'
fi
if [[ $variant == upstream-prefix22-authorize-delayed-links-header-trace ]]; then
    client_rx_arg=--rx-header
elif [[ $variant == upstream-prefix22-authorize-delayed-links-wtbl-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-mld-order-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-mld-rebind-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-mld-len-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-bss-presetup-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-roc-duration-trace ]]; then
    client_rx_arg=--rx-wtbl
elif [[ $variant == upstream-prefix22-authorize-delayed-links-cnm-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-omac-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-starec-split-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-eht-first-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-band-primary-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-band-primary-tx-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-join-band1-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-band-primary-immediate-trace ||
        $variant == upstream-prefix22-authorize-delayed-links-group-raw-trace ]]; then
    client_rx_arg=--rx-cnm
elif [[ $variant == upstream-prefix22-authorize-delayed-links-band-primary-txd-trace ]]; then
    client_rx_arg=--rx-txd
fi
helper=$(dirname "$(realpath "$0")")/ap-control-trace.sh
delta_helper=$(dirname "$helper")/rx-counter-delta.py
[[ -r $helper && -r $delta_helper ]] || fail 'missing AP evidence helper'
if [[ $tso_payload != none ]]; then
    tso_peer="$(dirname "$helper")/tso-payload-peer"
    [[ -f $tso_peer && ! -L $tso_peer ]] || fail 'missing TSO payload peer'
    tso_peer_sha=$(sha256sum "$tso_peer" | cut -d' ' -f1)
    [[ $(cat "$(dirname "$helper")/specs/tso-payload-peer-x86_64.sha256") == "$tso_peer_sha  tso-payload-peer" ]] ||
        fail 'TSO peer digest'
fi
if (( ap_pmu )); then
    pmu_dir=$(dirname "$helper")
    pmu_binary="$pmu_dir/pmu-counter-arm64"
    [[ -f $pmu_binary && ! -L $pmu_binary && -f $pmu_dir/pmu-counter.sha256 ]] ||
        fail 'missing immutable PMU observer'
    pmu_hash=$(sha256sum "$pmu_binary" | cut -d' ' -f1)
    [[ $(cat "$pmu_dir/pmu-counter.sha256") == "$pmu_hash  pmu-counter-arm64" ]] ||
        fail 'PMU observer pin'
    pmu_notes=$(jq -er '.kernel_notes_sha256 | select(test("^[a-f0-9]{64}$"))' "$manifest") ||
        fail 'PMU requires attested diagnostic kernel'
fi
if (( ap_perf )); then
    perf_binary="$(dirname "$helper")/perf-arm64"
    [[ -f $perf_binary && ! -L $perf_binary ]] || fail 'missing immutable perf sampler'
    perf_hash=$(sha256sum "$perf_binary" | cut -d' ' -f1)
    [[ $(cat "$(dirname "$helper")/perf-arm64.sha256") == "$perf_hash  perf-arm64" ]] ||
        fail 'perf sampler pin'
    clock_binary="$(dirname "$helper")/perf-clock-arm64"
    [[ -f $clock_binary && ! -L $clock_binary ]] || fail 'missing immutable perf clock witness'
    clock_hash=$(sha256sum "$clock_binary" | cut -d' ' -f1)
    [[ $(cat "$(dirname "$helper")/perf-clock.sha256") == "$clock_hash  perf-clock-arm64" ]] ||
        fail 'perf clock witness pin'
    pmu_notes=$(jq -er '.kernel_notes_sha256 | select(test("^[a-f0-9]{64}$"))' "$manifest") ||
        fail 'perf requires attested diagnostic kernel'
fi
if (( ${#boundary_profiles[@]} )); then
    boundary_dir=$(dirname "$helper")
    boundary_arm="$boundary_dir/packet-boundary-arm64"
    boundary_x86="$boundary_dir/packet-boundary-x86_64"
    for tool in "$boundary_arm" "$boundary_x86"; do
        [[ -f $tool && ! -L $tool ]] || fail 'missing immutable packet observer'
    done
    boundary_arm_hash=$(sha256sum "$boundary_arm" | cut -d' ' -f1)
    boundary_x86_hash=$(sha256sum "$boundary_x86" | cut -d' ' -f1)
fi
[[ $(cat "$run/status") == SOAK_PASS ]] || fail 'trial not soaked'
acquire_lab_lock(){
    # A staging wrapper may hold the same open file description on fd 8.
    # Reopening it would lose atomicity or conflict with our own lock.
    if [[ ! /proc/self/fd/8 -ef "$lab/.lab-control.lock" ]]; then
        exec 8<>"$lab/.lab-control.lock"
    fi
    flock -n 8 || fail 'lab already reserved'
}
acquire_lab_lock
[[ $(id -un) == jan && -s $run/known_hosts ]] || fail 'host identity'
boot=$(sed -n 's/^boot=//p' "$run/last-state.txt")
rev=$(jq -er .revision "$manifest")
kernel=$(jq -er .kernel "$manifest")
builder=$(jq -er .builder_commit "$manifest")
wireless_sha=$(jq -er '.policy_sha256["etc/config/wireless"] | select(test("^[a-f0-9]{64}$"))' "$manifest")
[[ $boot =~ ^[0-9a-f-]{36}$ && $rev =~ ^r0\+[0-9]+-[a-f0-9]{10}-ap-dhcp-guard8$ && $kernel =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $builder =~ ^[a-f0-9]{40}$ ]] || fail 'trial identity'
for line in "rev=$rev" "merged_rev=$rev" "kernel=$kernel" "builder=$builder"; do
    rg -Fxq "$line" "$run/last-state.txt" || fail "sealed boot state differs: $line"
done
out="$run/client-ab-$(date +%Y%m%d-%H%M%S)"
mkdir -m 700 "$out"
printf "%s\n" "$variant" > "$out/client-variant.txt"
if [[ -n $client_pm_profile ]]; then
    printf '%s\n' "${client_pm_profile#--pm=}" > "$out/client-pm-profile.txt"
fi
if (( ${#boundary_profiles[@]} )); then
    printf '%s  packet-boundary-arm64\n%s  packet-boundary-x86_64\n' \
        "$boundary_arm_hash" "$boundary_x86_hash" > "$out/packet-boundary-binaries.sha256"
fi
remote_stream(){
    # Dropbear's MAX_CMD_LEN/MAX_STRING_LEN is 9000 bytes. Long
    # scripts must travel over channel stdin, not an exec request.
    local LC_ALL=C
    [[ $# == 1 && ${#1} -le 9000 ]] || fail 'AP SSH exec command exceeds Dropbear limit'
    ssh -T -i /home/jan/.ssh/wave7-root-rsa \
        -o BindInterface=enp4s0f4u2u4 -o BindAddress=192.168.76.2 \
        -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=3 \
        -o ServerAliveInterval=4 -o ServerAliveCountMax=2 \
        -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$run/known_hosts" root@192.168.76.1 "$@"
}
remote(){ remote_stream "$@" </dev/null; }
# Keep a single authenticated Asus->Acer transport for the duration of
# the trial. Each command still uses its own SSH channel and exit status.
# A busy Acer must not require a new TCP handshake for every observer.
ssh_dir=''
ssh_socket=''
open_wyse_transport(){
    local runtime
    runtime="/run/user/$(id -u)"
    [[ -d $runtime && -O $runtime ]] || fail 'missing user runtime directory'
    ssh_dir=$(mktemp -d "$runtime/wave7-ssh.XXXXXXXX")
    ssh_socket="$ssh_dir/control"
    ssh -MNf -S "$ssh_socket" -o ControlPersist=no \
        -o BatchMode=yes -o ConnectTimeout=20 \
        -o ServerAliveInterval=10 -o ServerAliveCountMax=3 acer
    ssh -S "$ssh_socket" -O check acer
}
wyse_stream(){
    ssh -T -S "$ssh_socket" -o ControlMaster=no \
        -o BatchMode=yes -o ConnectTimeout=20 \
        -o ServerAliveInterval=10 -o ServerAliveCountMax=3 acer \
        "ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 wyse-eth $(printf '%q' "$1")"
}
wyse(){ wyse_stream "$1" </dev/null; }
boundary_command(){
    # Only fixed interface names, validated digests, bounded durations,
    # boot IDs and enumerated profiles enter the remote command. Binary
    # bytes travel through stdin.
    [[ $5 == dhcp4 || $5 == echo4 ]] || return 2
    local body='set -eu; [ "$(cat /proc/sys/kernel/random/boot_id)" = "$4" ]; umask 077; d=$(mktemp -d /tmp/wave7-boundary.XXXXXXXX); trap "rm -f -- \"$d/observer\"; rmdir -- \"$d\"" EXIT; cat > "$d/observer"; [ "$(sha256sum "$d/observer" | cut -d " " -f 1)" = "$3" ]; chmod 700 "$d/observer"; "$d/observer" "$1" "$2" "$5"; [ "$(cat /proc/sys/kernel/random/boot_id)" = "$4" ]'
    printf "sh -c '%s' sh %s %s %s %s %s" "$body" "$1" "$2" "$3" "$4" "$5"
}

probe_client_wire_clock(){
    # One authenticated bidirectional channel. Measure only a request and
    # its response, not the nested SSH handshake on every sample.
    local before after client_epoch reply i rc=0 pid rx tx
    coproc WIRE_CLOCK { wyse_stream 'printf "READY\n"; while IFS= read -r line; do [ "$line" = PROBE ] || exit 2; date +%s.%N || exit; done'; }
    pid=$WIRE_CLOCK_PID
    exec {rx}<&"${WIRE_CLOCK[0]}" {tx}>&"${WIRE_CLOCK[1]}"
    # Close the original writer, otherwise EOF never reaches the peer.
    local original_tx=${WIRE_CLOCK[1]}
    exec {original_tx}>&-
    if ! IFS= read -r -t 25 -u "$rx" reply || [[ $reply != READY ]]; then
        rc=1
    else
        for ((i=0;i<8;i++)); do
            before=$(date +%s.%N)
            if ! printf 'PROBE\n' >&"$tx" || ! IFS= read -r -t 1 -u "$rx" client_epoch; then
                rc=1; break
            fi
            after=$(date +%s.%N)
            if [[ ! $before =~ ^[0-9]+[.][0-9]+$ || ! $client_epoch =~ ^[0-9]+[.][0-9]+$ ||
                  ! $after =~ ^[0-9]+[.][0-9]+$ ]]; then
                rc=1; break
            fi
            printf '%s %s %s\n' "$before" "$client_epoch" "$after"
        done
    fi
    exec {tx}>&- {rx}<&-
    if (( rc )); then kill "$pid" 2>/dev/null || :; fi
    wait "$pid" || rc=1
    return "$rc"
}

guard(){
    local s
    s=$(remote 'cat /proc/sys/kernel/random/boot_id; cat /rom/etc/openwrt_version; uname -r; sed -n "s/^builder_commit=//p" /rom/etc/wave7-role-profile; fw_printenv -n bootfail; for p in 0 1 2; do cat /sys/class/remoteproc/remoteproc$p/state; done; dmesg | grep -c "NOC ERROR DETECTED" || :')
    [[ $s == "$(printf '%s\n%s\n%s\n%s\n0\nrunning\nrunning\nrunning\n0' "$boot" "$rev" "$kernel" "$builder")" ]] || return 1
    [[ $(remote 'sha256sum /etc/config/wireless') == "$wireless_sha  /etc/config/wireless" ]] || return 1
    ping -I 192.168.76.2 -c 1 -W 1 192.168.76.1 >/dev/null &&
    ping -I 192.168.76.250 -c 1 -W 1 192.168.76.1 >/dev/null
}
debugfs_reader=$(cat "$(dirname "$helper")/ap-debugfs-reader.sh")
snapshot_rx(){
    remote "set -eu
        $debugfs_reader
        cat /proc/sys/kernel/random/boot_id
        cat /proc/uptime
        for f in /sys/kernel/debug/ath12k/*/device_dp_stats; do
            echo \"===\$f\"
            read_debugfs \"\$f\"
        done"
}
snapshot_srng(){
    remote "set -eu; $debugfs_reader
        cat /proc/sys/kernel/random/boot_id; cat /proc/uptime; read_debugfs /sys/kernel/debug/ath12k/ahb-c000000.wifi/srng_state"
}
snapshot_icmp(){
    remote 'cat /proc/sys/kernel/random/boot_id
        cat /proc/uptime
        cat /proc/net/snmp'
}
# No firmware requests or DMA/MMIO reads; the driver snapshots its
# own pending-slot state under the REO lock. Retry only transient EBUSY.
reo_command_reader=$(cat <<'REMOTE'
capture_reo_commands(){
    for d in /sys/kernel/debug/ath12k/ahb-c000000.wifi /sys/kernel/debug/ath12k/ahb-soc@0:wifi; do
        f="$d/reo_cmd_stats"
        [ -r "$f" ] || return 1
        result=$(read_debugfs "$f") || return 1
        printf '==== REO_CMD %s\n%s\n' "${d##*/}" "$result"
    done
}
REMOTE
)
snapshot_reo_commands(){
    remote "set -eu
        [ \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' ]
        cat /proc/sys/kernel/random/boot_id
        cat /proc/uptime
        $debugfs_reader
        $reo_command_reader
        capture_reo_commands
        echo ==== END
        cat /proc/sys/kernel/random/boot_id"
}
htt_reader=$(cat "$(dirname "$helper")/ap-htt-reader.sh")
tx_attempt_reader=$(cat "$(dirname "$helper")/ap-tx-attempt-reader.sh")
rps_reader=$(cat "$(dirname "$helper")/ap-rps-reader.sh")
snapshot_load(){
    local side=${1:?snapshot side required}
    [[ $side == before || $side == after ]] || return 2
    # Never query station firmware after an SSR. This executes at the
    # edges of each TCP case, not in the saturated packet path.
    # Stream the script instead of overflowing Dropbear's exec limit.
    local script
    script="set -eu
        [ \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' ]
        for p in 0 1 2; do
            [ \"\$(cat /sys/class/remoteproc/remoteproc\$p/state)\" = running ]
        done
        [ \"\$(dmesg | grep -c 'NOC ERROR DETECTED' || :)\" = 0 ]
        [ \"\$(sha256sum /etc/config/wireless)\" = '$wireless_sha  /etc/config/wireless' ]
        capture_channel_survey(){
            # Query only at the case boundaries. get_survey can send WMI
            # commands and wait for firmware, so never add it to load-series.
            echo GEOMETRY_BEFORE
            info_rc=0
            iw dev ap-mld0 info 2>&1 || info_rc=\$?
            echo GEOMETRY_BEFORE_END rc=\$info_rc
            read -r stamp rest </proc/uptime
            echo SURVEY_BEGIN \$stamp
            survey_rc=0
            iw dev ap-mld0 survey dump 2>&1 || survey_rc=\$?
            read -r stamp rest </proc/uptime
            echo SURVEY_END \$stamp rc=\$survey_rc
            echo GEOMETRY_AFTER
            info_rc=0
            iw dev ap-mld0 info 2>&1 || info_rc=\$?
            echo GEOMETRY_AFTER_END rc=\$info_rc
        }
        $debugfs_reader
        $htt_reader
        $tx_attempt_reader
        if [ '$ap_htt_tx_stats' = 1 ] && [ '$side' = before ]; then
            if ! htt_before=\$(capture_htt_tx); then
                printf '%s\\n' \"\$htt_before\"
                exit 1
            fi
            for p in 0 1 2; do
                [ \"\$(cat /sys/class/remoteproc/remoteproc\$p/state)\" = running ]
            done
            [ \"\$(dmesg | grep -c 'NOC ERROR DETECTED' || :)\" = 0 ]
        fi
        if [ '$ap_htt_rate_stats' = 1 ] && [ '$side' = before ]; then
            if ! rate_before=\$(capture_htt_rate); then
                printf '%s\n' \"\$rate_before\"
                exit 1
            fi
        fi
        if [ '$ap_htt_mlo_stats' = 1 ] && [ '$side' = before ]; then
            if ! mlo_before=\$(capture_htt_mlo); then
                printf '%s\\n' \"\$mlo_before\"
                exit 1
            fi
        fi
        if [ '$ap_channel_survey' = 1 ] && [ '$side' = before ]; then
            survey_before=\$(capture_channel_survey)
            for p in 0 1 2; do
                [ \"\$(cat /sys/class/remoteproc/remoteproc\$p/state)\" = running ]
            done
            [ \"\$(dmesg | grep -c 'NOC ERROR DETECTED' || :)\" = 0 ]
        fi
        if [ '$ap_tx_attempt_stats' = 1 ] && [ '$side' = before ]; then
            if ! attempts_before=\$(capture_tx_attempts); then
                printf '%s\\n' \"\$attempts_before\"
                exit 1
            fi
        fi
        cat /proc/sys/kernel/random/boot_id
        cat /proc/uptime
        $rps_reader
        capture_rps
        echo ==== CPU
        cat /proc/stat
        echo ==== SOFTIRQ
        cat /proc/softirqs
        echo ==== IRQ
        cat /proc/interrupts
        echo ==== STATION
        iw dev ap-mld0 station dump
        if [ '$ap_link_stats' = 1 ]; then
            echo ==== LINK_STATION
            '$ap_link_tool/iw' dev ap-mld0 station dump --links
            echo ==== LINK_DATAPATH
            cat /sys/kernel/debug/ieee80211/phy0/netdev:ap-mld0/link_stats
        fi
        echo ==== AGGREGATION
        for sta in /sys/kernel/debug/ieee80211/phy0/netdev:ap-mld0/stations/*; do
            [ -d \"\$sta\" ] || exit 1
            printf '%s\\n' \"\$sta\"
            cat \"\$sta/agg_status\"
            for link in \"\$sta\"/link-*; do
                [ -d \"\$link\" ] || continue
                echo \"\$link\"
                for f in addr rx_duplicates rx_fragments; do
                    printf '%s=' \"\$f\"
                    cat \"\$link/\$f\"
                done
            done
        done
        echo ==== AFFINITY
        for irq in \$(sed -n 's/^[[:space:]]*\\([0-9][0-9]*\\):.* pci2_wlan_dp_[0-9][0-9]*$/\\1/p' /proc/interrupts); do
            printf '%s ' \"\$irq\"
            cat \"/proc/irq/\$irq/effective_affinity_list\"
        done
        echo ==== EDMA_AFFINITY
        awk '\$NF ~ /^(rxdesc|txcmpl)_[0-9]+$/ { sub(/:$/, \"\", \$1); print \$1, \$NF }' /proc/interrupts |
        while read -r irq name; do
            printf '%s %s %s %s\n' \"\$irq\" \"\$name\" \
                \"\$(cat /proc/irq/\$irq/smp_affinity_list)\" \
                \"\$(cat /proc/irq/\$irq/effective_affinity_list)\"
        done
        if [ -e /sys/kernel/debug/ppe/lab_rss ]; then
            echo ==== PPE_RSS
            read_debugfs /sys/kernel/debug/ppe/lab_rss
        fi
        echo ==== CPUFREQ
        for f in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_cur_freq; do
            printf '%s ' \"\$f\"
            cat \"\$f\"
        done
        echo ==== AQL
        read_debugfs_once /sys/kernel/debug/ieee80211/phy0/aql_pending
        if [ -e /sys/kernel/debug/ieee80211/phy0/txq_arrival ]; then
            echo ==== TXQ_ARRIVAL
            cat /sys/kernel/debug/ieee80211/phy0/txq_arrival
        fi
        if [ -e /sys/kernel/debug/ieee80211/phy0/txq_trywake ]; then
            echo ==== TXQ_TRYWAKE
            cat /sys/kernel/debug/ieee80211/phy0/txq_trywake
        fi
        for f in /sys/kernel/debug/ath12k/*/device_dp_stats; do
            echo ==== \"\$f\"
            read_debugfs \"\$f\"
        done
        for f in /sys/kernel/debug/ath12k/*/lab_reo_hash; do
            [ -e \"\$f\" ] || continue
            d=\${f%/*}
            echo ==== LAB_REO_HASH \"\${d##*/}\"
            read_debugfs \"\$f\"
        done
        for f in /sys/kernel/debug/ath12k/*/rx_page_pool_stats; do
            [ -e \"\$f\" ] || continue
            d=\${f%/*}
            echo ==== PAGE_POOL \"\${d##*/}\"
            read_debugfs \"\$f\"
        done
        if [ '$ap_rx_error_stats' = 1 ]; then
            for f in /sys/kernel/debug/ath12k/*/device_dp_stats; do
                d=\${f%/*}
                [ -r \"\$d/rx_error_stats\" ] || exit 1
                echo ==== RX_ERROR \"\${d##*/}\"
                read_debugfs \"\$d/rx_error_stats\"
            done
        fi
        if [ '$ap_tx_attempt_stats' = 1 ]; then
            if [ '$side' = before ]; then
                printf '%s\\n' \"\$attempts_before\"
            else
                capture_tx_attempts || exit 1
            fi
        fi
        if [ '$ap_reo_command_stats' = 1 ]; then
            $reo_command_reader
            capture_reo_commands
        fi
        if [ '$ap_htt_rate_stats' = 1 ]; then
            echo ==== HTT_RATE
            if [ '$side' = before ]; then
                printf '%s\n' \"\$rate_before\"
            else
                capture_htt_rate || exit 1
            fi
        fi
        if [ '$ap_htt_mlo_stats' = 1 ]; then
            echo ==== HTT_MLO
            if [ '$side' = before ]; then
                printf '%s\\n' \"\$mlo_before\"
            else
                capture_htt_mlo || exit 1
            fi
        fi
        if [ '$ap_htt_tx_stats' = 1 ]; then
            echo ==== HTT_TX
            if [ '$side' = before ]; then
                printf '%s\\n' \"\$htt_before\"
            else
                capture_htt_tx || exit 1
            fi
            for p in 0 1 2; do
                [ \"\$(cat /sys/class/remoteproc/remoteproc\$p/state)\" = running ]
            done
            [ \"\$(dmesg | grep -c 'NOC ERROR DETECTED' || :)\" = 0 ]
        fi
        if [ '$ap_channel_survey' = 1 ]; then
            echo ==== CHANNEL_SURVEY
            if [ '$side' = before ]; then
                printf '%s\\n' \"\$survey_before\"
            else
                capture_channel_survey
            fi
            for p in 0 1 2; do
                [ \"\$(cat /sys/class/remoteproc/remoteproc\$p/state)\" = running ]
            done
            [ \"\$(dmesg | grep -c 'NOC ERROR DETECTED' || :)\" = 0 ]
        fi
        echo ==== END
        cat /proc/sys/kernel/random/boot_id"
    printf '%s\n' "$script" | remote_stream 'sh -s'
}
tso_payload_case(){
    local family=$1 source=$2 target=$3 expected_radio=$4
    local stem="$prefix.tso-v$family" peer_cmd peer_pid rc=0 deadline
    local witness="$(dirname "$helper")/tso-payload-witness.py"
    local body='set -eu; [ "$(cat /proc/sys/kernel/random/boot_id)" = "$1" ]; umask 077; d=$(mktemp -d /tmp/wave7-tso.XXXXXXXX); trap "rm -f -- \"$d/peer\"; rmdir -- \"$d\"" EXIT; cat > "$d/peer"; [ "$(sha256sum "$d/peer" | cut -d " " -f 1)" = "$2" ]; chmod 700 "$d/peer"; timeout --signal=TERM --kill-after=2s 25s "$d/peer" "$3" "$4" "$5" "$6" "$7"; [ "$(cat /proc/sys/kernel/random/boot_id)" = "$1" ]'
    ip "-$family" route get "$target" from "$source" oif enp4s0f4u2u4 > "$stem.route.txt" ||
        return 1
    rg -q 'dev enp4s0f4u2u4 ' "$stem.route.txt" || return 1
    printf -v peer_cmd 'sh -c %q sh %q %q %q %q %q %q %q' "$body" "$client_boot" "$tso_peer_sha" "$target" 52232 "$source" 1048699 5
    wyse_stream "$peer_cmd" < "$tso_peer" > "$stem.peer.txt" 2>"$stem.peer-errors.txt" &
    peer_pid=$!
    deadline=$((SECONDS + 8))
    until rg -qx READY "$stem.peer.txt"; do
        if ! kill -0 "$peer_pid" 2>/dev/null || (( SECONDS >= deadline )); then
            wait "$peer_pid" || :
            return 1
        fi
        sleep .1
    done
    snapshot_load before > "$stem.ap-before.txt" || rc=1
    if (( !rc )); then
        timeout --signal=TERM --kill-after=2s 18s uv run --offline --no-project python -B "$witness" client "$source" "$target" enp4s0f4u2u4 > "$stem.client.json" 2>"$stem.client-errors.txt" || rc=1
    fi
    wait "$peer_pid" || rc=1
    snapshot_load after > "$stem.ap-after.txt" || rc=1
    (( !rc )) || return 1
    uv run --offline --no-project python -B "$witness" attest "$tso_payload" "$stem.ap-before.txt" "$stem.ap-after.txt" "$stem.peer.txt" "$stem.client.json" "$expected_radio" > "$stem.qualified.json" 2>"$stem.attest-errors.txt"
}
run_tso_payload(){
    local target=$1 expected_radio v6 enabled
    enabled=$(remote 'cat /sys/module/ath12k/parameters/tx_tso') || return 1
    [[ "$tso_payload:$enabled" == off:N || "$tso_payload:$enabled" == on:Y ]] || return 1
    printf '%s\n' "$enabled" > "$prefix.tso-module-param.txt"
    v6=$(wyse "ip -6 -o addr show dev wlp2s0 | awk '\$3==\"inet6\" && \$4 ~ /^fd76:7:/ && \$0 !~ /tentative|dadfailed/ {split(\$4,a,\"/\"); print a[1]; exit}'") || return 1
    [[ $v6 =~ ^fd76:7:[0-9a-f:]+$ ]] || return 1
    if [[ $band == 24 ]]; then expected_radio=ahb-c000000.wifi; else expected_radio=ahb-soc@0:wifi; fi
    tso_payload_case 4 192.168.76.2 "$target" "$expected_radio" || return 1
    tso_payload_case 6 fd76:7::2 "$v6" "$expected_radio" || return 1
    echo TSO_PAYLOAD_QUALIFIED
}
guard || fail 'router no longer healthy'
systemctl is-active --quiet wave7-lab-upstream-guard8.service || fail 'lab upstream'
active=0
trace_pid=''
sample_pid=''
ap_trace_pid=''
client_control_pid=''
wired_capture_pid=''
ip6_pid=''
boundary_pids=()
boundary_logs=()
boundary_markers=()
boundary_errors=()
load_client_pid=''
ap_irq_pid=''
ap_rps_pid=''
ap_edma_tx_pid=''
ap_aql_pid=''
ap_pmu_pid=''
ap_series_pid=''
restore_client(){
    local deadline=$((SECONDS + $1)) request_rc=0
    local check="sudo -n bash $client/client-module-stack.sh $variant --check-original"
    # The watchdog may already have recovered the original boot. Never
    # request another reboot merely because candidate activation was attempted.
    if wyse "$check" > "$out/client-original-after.txt" 2>&1 &&
        grep -Eq '^STACK_ORIGINAL_PASS boot=[0-9a-f-]{36}$' "$out/client-original-after.txt"; then
        printf 'already_original=1\n' > "$out/client-restore-status.txt"
        return 0
    fi
    wyse "sudo -n bash $client/client-module-stack.sh $variant --restore" > "$out/client-restore.txt" 2>&1 || request_rc=$?
    printf 'request_exit=%s\n' "$request_rc" > "$out/client-restore-status.txt"
    # SSH may disappear during reboot; verify the original closure instead
    # of treating the reboot request's transport exit as the outcome.
    while :; do
        if wyse "$check" > "$out/client-original-after.txt" 2>&1 &&
            grep -Eq '^STACK_ORIGINAL_PASS boot=[0-9a-f-]{36}$' "$out/client-original-after.txt"; then
            printf 'verified=1\n' >> "$out/client-restore-status.txt"
            return 0
        fi
        if (( SECONDS >= deadline )); then
            printf 'verified=0\n' >> "$out/client-restore-status.txt"
            return 1
        fi
        sleep 3
    done
}
close_wyse_transport(){
    local deadline=$((SECONDS + 10))
    if [[ -n $ssh_socket ]]; then
        ssh -S "$ssh_socket" -O exit acer > "$out/ssh-control-close.txt" 2>&1 || :
        # OpenSSH acknowledges the exit request before unlinking its socket.
        while [[ -e $ssh_socket || -L $ssh_socket ]]; do
            (( SECONDS < deadline )) || return 1
            sleep 0.1
        done
    fi
    if [[ -n $ssh_dir ]]; then
        rmdir -- "$ssh_dir" || return 1
    fi
}
cleanup(){
    local rc=$?
    trap - EXIT
    if [[ -n $load_client_pid ]]; then
        # The remote session owns bounded listeners and the temporary
        # association; join it before restoring the module closure.
        wait "$load_client_pid" || :
    fi
    if [[ -n $trace_pid ]]; then wait "$trace_pid" || :; fi
    if [[ -n $sample_pid ]]; then wait "$sample_pid" || :; fi
    if [[ -n $ap_trace_pid ]]; then wait "$ap_trace_pid" || :; fi
    if [[ -n $client_control_pid ]]; then wait "$client_control_pid" || :; fi
    if [[ -n $wired_capture_pid ]]; then wait "$wired_capture_pid" || :; fi
    if [[ -n $ip6_pid ]]; then wait "$ip6_pid" || :; fi
    for pid in "${boundary_pids[@]}"; do wait "$pid" || :; done
    if [[ -n $ap_irq_pid ]]; then wait "$ap_irq_pid" || rc=1; fi
    if [[ -n $ap_rps_pid ]]; then wait "$ap_rps_pid" || rc=1; fi
    if [[ -n $ap_edma_tx_pid ]]; then wait "$ap_edma_tx_pid" || rc=1; fi
    if [[ -n $ap_aql_pid ]]; then wait "$ap_aql_pid" || rc=1; fi
    if [[ -n $ap_pmu_pid ]]; then wait "$ap_pmu_pid" || rc=1; fi
    if [[ -n $ap_series_pid ]]; then wait "$ap_series_pid" || rc=1; fi
    if [[ -n $ap_pmu_dir ]]; then
        remote "set -eu; [ \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' ]; cd '$ap_pmu_dir'; rm -f pmu perf clock perf.data perf.record.log perf.header perf.samples perf.decode.log kallsyms kallsyms-after ctl ack; cd /; rmdir '$ap_pmu_dir'" || rc=1
    fi
    if [[ -n $ap_link_tool ]]; then
        remote "set -eu; [ \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' ]; rm -f '$ap_link_tool/iw'; rmdir '$ap_link_tool'" || rc=1
    fi
    if (( active )); then
        restore_client 90 || rc=1
    fi
    close_wyse_transport || rc=1
    printf 'exit=%s\n' "$rc" > "$out/status"
    (cd "$out"; find . -maxdepth 1 -type f ! -name SHA256SUMS -printf '%P\0' | sort -z | xargs -0 sha256sum > SHA256SUMS)
    printf 'PRIMARY_CLIENT_TEST_DIR=%s\n' "$out"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
open_wyse_transport > "$out/ssh-control-open.txt" 2>&1
wyse "sudo -n bash $client/client-module-stack.sh $variant --check-original" > "$out/client-original.txt"
remote 'cat /proc/sys/kernel/random/boot_id; dmesg; iw dev ap-mld0 info' > "$out/ap-before.txt"
# A stale authorized MFP station may trigger SA Query on reassociation.
# Record the old station state rather than forcibly deleting it.
remote 'iw dev ap-mld0 station dump' > "$out/ap-stations-before.txt"
if (( dual_soak || dual_load || dual_reconnect || ap_association_trace )); then
    [[ ! -s $out/ap-stations-before.txt ]] || fail 'extended hold requires an empty AP station table'
fi
if (( ap_link_stats || ap_association_trace )); then
    tool=/home/jan/firmware/wave7/trials/20261125-netgear-primary-reo-lut/analysis/mt7925-mlo-data-20261125/iw-link-stats/iw
    digest=36d53ae834363dd824975a66d9f3efea53345c040568fc8e381b14b6f2c4a7ca
    [[ $(sha256sum "$tool" | cut -d' ' -f1) == "$digest" ]] || fail 'link stats tool identity'
    ap_link_tool=$(remote 'mktemp -d /tmp/wave7-iw.XXXXXX')
    [[ $ap_link_tool =~ ^/tmp/wave7-iw[.][a-zA-Z0-9]{6}$ ]] || fail 'link stats temporary path'
    remote_stream "set -eu; cat > '$ap_link_tool/iw'; [ \"\$(sha256sum '$ap_link_tool/iw' | cut -d' ' -f1)\" = '$digest' ]; chmod 700 '$ap_link_tool/iw'" < "$tool"
fi
if (( ap_association_trace )); then
    rf_profile=$(jq -er .band_profile "$manifest")
    rf_iw_digest=$digest
    capture_rf(){
        local side=$1
        remote_stream "sh -s -- '$boot' '$ap_link_tool/iw'" \
            < "$(dirname "$helper")/capture-rf-state.sh" > "$out/rf-$side.txt" || return 1
        uv run --offline --no-project python -B "$(dirname "$helper")/summarize-rf-state.py" \
            "$out/rf-$side.txt" --boot "$boot" --profile "$rf_profile" --iw-sha256 "$rf_iw_digest" \
            > "$out/rf-$side.json"
    }
    capture_rf before || fail 'RF before capture'
    jq -e '.tx_ready == true' \
        "$out/rf-before.json" >/dev/null || fail 'RF preflight geometry/status/DFS'
fi
if (( ap_pmu )); then
    [[ $(remote 'sha256sum /sys/kernel/notes') == "$pmu_notes  /sys/kernel/notes" ]] ||
        fail 'PMU running kernel identity'
    ap_pmu_dir=$(remote 'mktemp -d /tmp/wave7-pmu.XXXXXX')
    [[ $ap_pmu_dir =~ ^/tmp/wave7-pmu[.][a-zA-Z0-9]{6}$ ]] || fail 'PMU temporary path'
    remote_stream "set -eu; cat > '$ap_pmu_dir/pmu'; [ \"\$(sha256sum '$ap_pmu_dir/pmu' | cut -d' ' -f1)\" = '$pmu_hash' ]; chmod 700 '$ap_pmu_dir/pmu'" < "$pmu_binary"
    printf '%s  pmu-counter-arm64\n' "$pmu_hash" > "$out/pmu-counter.sha256"
fi
if (( ap_perf )); then
    [[ $(remote 'sha256sum /sys/kernel/notes') == "$pmu_notes  /sys/kernel/notes" ]] ||
        fail 'perf running kernel identity'
    ap_pmu_dir=$(remote 'mktemp -d /tmp/wave7-pmu.XXXXXX')
    [[ $ap_pmu_dir =~ ^/tmp/wave7-pmu[.][a-zA-Z0-9]{6}$ ]] || fail 'perf temporary path'
    remote_stream "set -eu; cat > '$ap_pmu_dir/perf'; [ \"\$(sha256sum '$ap_pmu_dir/perf' | cut -d' ' -f1)\" = '$perf_hash' ]; chmod 700 '$ap_pmu_dir/perf'" < "$perf_binary"
    remote_stream "set -eu; cat > '$ap_pmu_dir/clock'; [ \"\$(sha256sum '$ap_pmu_dir/clock' | cut -d' ' -f1)\" = '$clock_hash' ]; chmod 700 '$ap_pmu_dir/clock'" < "$clock_binary"
    printf '%s  perf-arm64\n' "$perf_hash" > "$out/perf-arm64.sha256"
    printf '%s  perf-clock-arm64\n' "$clock_hash" > "$out/perf-clock.sha256"
fi
active=1
wyse "sudo -n bash $client/client-module-stack.sh $variant --activate" > "$out/client-activate.txt" 2>&1
client_boot=$(wyse 'cat /proc/sys/kernel/random/boot_id')
[[ $client_boot =~ ^[0-9a-f-]{36}$ ]] || fail 'client boot'
if (( ap_association_trace )); then
    wyse 'iw phy' > "$out/client-phy.txt" || fail 'client PHY capability capture'
    [[ -s $out/client-phy.txt && $(wyse 'cat /proc/sys/kernel/random/boot_id') == "$client_boot" ]] ||
        fail 'client PHY capture identity'
fi
# Packet timestamp correlation must not straddle the client's first NTP
# correction after boot. Wait for synchronization without changing its clock
# or time-service policy; retain the strict observer clock-step checks.
if (( ${#boundary_profiles[@]} || client_stall_observe )); then
    wyse 'set -eu; for n in $(seq 1 90); do
        sync=$(timedatectl show -p NTPSynchronized --value)
        printf "CLOCK_SYNC_CHECK %s %s\n" "$(cut -d" " -f1 /proc/uptime)" "$sync"
        [ "$sync" != yes ] || exit 0
        sleep 1
    done; exit 1' > "$out/client-clock-sync.txt" 2>&1 || fail 'client time synchronization'
    [[ $(wyse 'cat /proc/sys/kernel/random/boot_id') == "$client_boot" ]] || fail 'client clock sync reboot'
fi
if [[ $client_rx_arg == --rx-cnm || $client_rx_arg == --rx-txd ]]; then
    # Query once while disconnected. Do not associate on a failed query.
    wyse "sudo -n bash -c 'set -eu; mapfile -t paths < <(find /sys/kernel/debug/ieee80211 -name lab_cnm -type f); [[ \${#paths[@]} == 1 ]]; cat \"\${paths[0]}\"'" > "$out/client-cnm-preflight.txt" 2>&1 || fail 'CNM preflight query'
    grep -q '^CNM_GET_INFO count=' "$out/client-cnm-preflight.txt" || fail 'CNM preflight response'
    [[ $(wyse 'cat /proc/sys/kernel/random/boot_id') == "$client_boot" ]] || fail 'CNM preflight reboot'
fi
# Per-case independent trace and passive Q6 samples. Only query station
# statistics before/after a healthy test, never during firmware teardown.
cases_failed=0
observe_seconds=150
client_seconds=75
if (( dual_soak || dual_load || dual_reconnect )); then observe_seconds=300; client_seconds=225; fi
for band in "${bands[@]}"; do
    guard || fail 'AP health before association'
    tag=0498-$(date +%Y%m%d-%H%M%S)
    prefix="$out/band-$band"
    if (( dual_load )); then
        printf '%s\n' "$flow_plan" > "$prefix.flow-plan.txt"
    fi
    # Exact same client helper: its BSSID pin selects link 1, not a frequency.
    bssid_band=$band
    if [[ $band == 6 ]]; then
        [[ $(jq -er .band_profile "$manifest") == 6g* ]] || fail '6 GHz requires attested RF profile'
        bssid_band=5
    elif [[ $band == 5 && $(jq -r '.band_profile // "5g80"' "$manifest") == 6g* ]]; then
        fail '5 GHz requested on 6 GHz RF profile'
    fi
    printf '%s\n' "$tag" > "$prefix.tag"
    if (( dhcp_boundaries )); then
        probe_client_wire_clock > "$prefix.client-wire-clock-before.txt" || fail 'client/wire clock preflight'
    fi
    if [[ $ap_rps_mask != none ]]; then
        printf '%s\n' "$ap_rps_mask" > "$prefix.rps-plan.txt"
        remote_stream "sh -s -- $boot 335 $ap_rps_mask" < "$(dirname "$helper")/ap-rps-profile.sh" \
            > "$prefix.ap-rps-profile.txt" 2>&1 &
        ap_rps_pid=$!
        deadline=$((SECONDS + 15))
        until [[ -s $prefix.ap-rps-profile.txt ]] && rg -q '^RPS_PROFILE_READY ' "$prefix.ap-rps-profile.txt"; do
            kill -0 "$ap_rps_pid" 2>/dev/null || fail 'RPS profile failed'
            (( SECONDS < deadline )) || fail 'RPS profile readiness timeout'
            sleep .25
        done
    fi
    if (( ap_edma_tx )); then
        remote_stream "sh -s -- $boot 335" < "$(dirname "$helper")/ap-edma-tx-profile.sh" \
            > "$prefix.ap-edma-tx-profile.txt" 2>&1 &
        ap_edma_tx_pid=$!
        deadline=$((SECONDS + 15))
        until [[ -s $prefix.ap-edma-tx-profile.txt ]] && rg -q '^EDMA_TX_READY ' "$prefix.ap-edma-tx-profile.txt"; do
            kill -0 "$ap_edma_tx_pid" 2>/dev/null || fail 'EDMA TX profile failed'
            (( SECONDS < deadline )) || fail 'EDMA TX profile readiness timeout'
            sleep .25
        done
    fi
    if [[ $ap_irq_plan != none ]]; then
        irq_pairs=$(awk -v plan="$ap_irq_plan" '$1 == plan {$1=""; print}' "$(dirname "$helper")/irq-plans.txt")
        [[ $irq_pairs =~ ^([[:space:]]+([0-9]|1[01]):[1-3])+$ ]] ||
            fail 'invalid sealed IRQ plan'
        printf '%s\n' "$ap_irq_plan" > "$prefix.irq-plan.txt"
        remote_stream "sh -s -- $boot 335 $irq_pairs" < "$(dirname "$helper")/ap-irq-profile.sh" \
            > "$prefix.ap-irq-profile.txt" 2>&1 &
        ap_irq_pid=$!
        deadline=$((SECONDS + 15))
        until [[ -s $prefix.ap-irq-profile.txt ]] && rg -q '^IRQ_PROFILE_READY ' "$prefix.ap-irq-profile.txt"; do
            kill -0 "$ap_irq_pid" 2>/dev/null || fail 'IRQ profile failed'
            (( SECONDS < deadline )) || fail 'IRQ profile readiness timeout'
            sleep .25
        done
    fi
    if [[ $ap_aql != none ]]; then
        { printf '%s\n' "$debugfs_reader"; cat "$(dirname "$helper")/ap-aql-profile.sh"; } |
            remote_stream "sh -s -- $boot 335 $ap_aql" \
            > "$prefix.ap-aql-profile.txt" 2>&1 &
        ap_aql_pid=$!
        deadline=$((SECONDS + 15))
        until [[ -s $prefix.ap-aql-profile.txt ]] && rg -q '^AQL_PROFILE_READY ' "$prefix.ap-aql-profile.txt"; do
            kill -0 "$ap_aql_pid" 2>/dev/null || fail 'AQL profile failed'
            (( SECONDS < deadline )) || fail 'AQL profile readiness timeout'
            sleep .25
        done
    fi
    if [[ -n $ap_aql_high ]]; then
        { printf '%s\n' "$debugfs_reader"; cat "$(dirname "$helper")/ap-aql-limit-profile.sh"; } |
            remote_stream "sh -s -- $boot 335 $ap_aql_high" \
            > "$prefix.ap-aql-limit-profile.txt" 2>&1 &
        ap_aql_pid=$!
        deadline=$((SECONDS + 15))
        until [[ -s $prefix.ap-aql-limit-profile.txt ]] && rg -q '^AQL_LIMIT_READY ' "$prefix.ap-aql-limit-profile.txt"; do
            kill -0 "$ap_aql_pid" 2>/dev/null || fail 'AQL limit profile failed'
            (( SECONDS < deadline )) || fail 'AQL limit profile readiness timeout'
            sleep .25
        done
    fi
    if (( ap_pmu )); then
        remote "exec '$ap_pmu_dir/pmu' '$boot'" > "$prefix.ap-pmu-profile.txt" 2>&1 &
        ap_pmu_pid=$!
        deadline=$((SECONDS + 15))
        until [[ -s $prefix.ap-pmu-profile.txt ]] && rg -qx "PMU_READY boot=$boot cpus=4 seconds=335" "$prefix.ap-pmu-profile.txt"; do
            kill -0 "$ap_pmu_pid" 2>/dev/null || fail 'PMU observer failed'
            (( SECONDS < deadline )) || fail 'PMU observer readiness timeout'
            sleep .25
        done
    fi
    if (( ap_perf )); then
        remote_stream "sh -s -- '$ap_pmu_dir' '$boot'" < "$(dirname "$helper")/ap-perf-profile.sh" \
            > "$prefix.ap-perf-profile.txt" 2>&1 &
        ap_pmu_pid=$!
        deadline=$((SECONDS + 20))
        until [[ -s $prefix.ap-perf-profile.txt ]] && rg -q "^PERF_READY boot=$boot uptime=[0-9]+[.][0-9]+ period=5000000$" "$prefix.ap-perf-profile.txt"; do
            kill -0 "$ap_pmu_pid" 2>/dev/null || fail 'perf sampler failed'
            (( SECONDS < deadline )) || fail 'perf sampler readiness timeout'
            sleep .25
        done
    fi
    if (( ap_reo_command_stats )); then snapshot_reo_commands > "$prefix.reo-command-before.txt"; fi
    snapshot_rx > "$prefix.rx-before.txt"
    snapshot_srng > "$prefix.rx-before.srng.txt"
    remote 'cat /proc/interrupts' > "$prefix.irq-before.txt"
    snapshot_icmp > "$prefix.icmp-before.txt"
    wyse "sudo -n bash $client/client-crash-stream.sh $tag $variant $client_boot $observe_seconds" > "$prefix.client-trace.txt" 2>&1 &
    trace_pid=$!
    (
        for seq in $(seq 1 "$((observe_seconds * 4))"); do
            printf '%s\n' "$seq"
            sleep .25
        done
    ) | remote_stream 'while IFS= read -r seq; do
        printf "%s %s " "$seq" "$(cut -d" " -f1 /proc/uptime)"
        for p in 0 1 2; do printf "%s " "$(cat /sys/class/remoteproc/remoteproc$p/state)"; done
        printf "\n"
    done' > "$prefix.ap-passive.txt" 2>&1 &
    sample_pid=$!
    ap_profile=full
    if (( dual_load || dual_reconnect )); then ap_profile=control; fi
    if (( reconnect_datapath )); then ap_profile=reconnect; fi
    if (( ap_association_trace )); then ap_profile=association; fi
    remote_stream "sh -s -- $boot $tag $observe_seconds $ap_profile" < "$helper" > "$prefix.ap-control-trace.txt" 2>&1 &
    ap_trace_pid=$!
    control_profile=$client_rx_arg
    if (( dual_load )); then control_profile=--none; fi
    if [[ $variant_mgmt_profile != --none ]]; then
        control_profile=$variant_mgmt_profile
    fi
    if (( reconnect_datapath )); then
        control_profile=$variant_reconnect_profile
    fi
    if [[ $wired_capture == ndp && $control_profile == --rx-cnm ]]; then
        control_profile=--rx-cnm-group
    fi
    if (( client_stall_observe )); then
        # Use the exact checked-out observer without replacing shared Wyse helpers.
        sha256sum "$(dirname "$helper")/client-control-trace.sh" > "$prefix.stall-observer.sha256"
        wyse_stream "sudo -n bash -s -- $tag $client_boot --stall $observe_seconds" \
            < "$(dirname "$helper")/client-control-trace.sh" > "$prefix.client-control-trace.txt" 2>&1 &
    else
        wyse "sudo -n bash $client/client-control-trace.sh $tag $client_boot $control_profile $observe_seconds" > "$prefix.client-control-trace.txt" 2>&1 &
    fi
    client_control_pid=$!
    if [[ $wired_capture != none ]]; then
        # Header summaries only, no payload or promiscuous capture.
        # The NDP profile uses the host's existing Wireshark capture-group
        # access; decode only explicitly selected discovery metadata.
        if [[ $wired_capture == ndp ]]; then
            (
                dumpcap -i enp4s0f4u2u4 -p -s 576 \
                    -f '(icmp6 and ip6[40] >= 133 and ip6[40] <= 136) or (udp and (port 67 or port 68))' \
                    -i enp4s0f4u2u2u4 -p -s 576 \
                    -f '(icmp6 and ip6[40] >= 133 and ip6[40] <= 136) or (udp and (port 67 or port 68))' \
                    -a "duration:$observe_seconds" -w - 2>"$prefix.wired-ndp-status.txt" |
                    tshark -n -l -r - -T fields \
                        -e frame.time_epoch -e eth.src -e eth.dst \
                        -e ipv6.src -e ipv6.dst -e icmpv6.type \
                        -e frame.interface_name -e ipv6.hlim \
                        -e icmpv6.nd.ns.target_address -e icmpv6.nd.na.target_address \
                        -e icmpv6.opt.linkaddr \
                        -e ip.src -e ip.dst -e udp.srcport -e udp.dstport \
                        -e dhcp.type -e dhcp.id -e dhcp.hw.mac_addr \
                        -e dhcp.ip.your -e dhcp.option.dhcp \
                        2>"$prefix.wired-ndp-decode.txt" | \
                    uv run --no-project python -B "$(dirname "$helper")/split-wired-provisioning.py" \
                        --ndp "$prefix.wired-ndp.txt" --dhcp "$prefix.wired-dhcp.txt" \
                        2>"$prefix.wired-provisioning-split.txt"
            ) &
            capture_ready='^File: -$'
        else
            timeout -s INT "$observe_seconds" sudo -n /usr/bin/tcpdump -p -nn -l -tt -s 96 \
                -i enp4s0f4u2u4 'icmp and host 192.168.76.2 and not host 192.168.76.1' \
                > "$prefix.wired-icmp.txt" 2> "$prefix.wired-icmp-status.txt" &
            capture_ready='listening on enp4s0f4u2u4'
        fi
        wired_capture_pid=$!
    fi
    if (( ip6_observe )); then
        wyse "bash $client/client-ip6-observe.sh $tag $client_boot $observe_seconds" > "$prefix.client-ip6.txt" 2>&1 &
        ip6_pid=$!
    fi
    for profile in "${boundary_profiles[@]}"; do
        case "$profile" in
            dhcp4) kind=dhcp; label=DHCP ;;
            echo4) kind=icmp4; label=ICMP4 ;;
        esac
        for side in ap client; do
            log="$prefix.$side-$kind-boundary.txt"
            err="$prefix.$side-$kind-boundary-error.txt"
            if [[ $side == ap ]]; then
                iface=ap-mld0
                remote_stream "$(boundary_command "$iface" "$observe_seconds" "$boundary_arm_hash" "$boot" "$profile")" \
                    < "$boundary_arm" > "$log" 2> "$err" &
            else
                iface=wlp2s0
                wyse_stream "sudo -n $(boundary_command "$iface" "$observe_seconds" "$boundary_x86_hash" "$client_boot" "$profile")" \
                    < "$boundary_x86" > "$log" 2> "$err" &
            fi
            boundary_pids+=("$!")
            boundary_logs+=("$log")
            boundary_errors+=("$err")
            boundary_markers+=("^${label}_OBSERVER_READY iface=$iface ")
        done
    done
    # Independent starts above may race for a busy host. No association
    # starts until each observer is live and has emitted its marker.
    pids=("$trace_pid" "$sample_pid" "$ap_trace_pid" "$client_control_pid")
    logs=("$prefix.client-trace.txt" "$prefix.ap-passive.txt"
          "$prefix.ap-control-trace.txt" "$prefix.client-control-trace.txt")
    markers=('^CRASH_STREAM_READY ' '^[0-9]+ [0-9.]+ running running running'
             '^AP_CONTROL_TRACE_READY ' '^CLIENT_CONTROL_TRACE_READY ')
    if [[ $wired_capture != none ]]; then
        pids+=("$wired_capture_pid")
        logs+=("$prefix.wired-$wired_capture-status.txt")
        markers+=("$capture_ready")
    fi
    if (( ip6_observe )); then
        pids+=("$ip6_pid")
        logs+=("$prefix.client-ip6.txt")
        markers+=('^CLIENT_IP6_OBSERVER_READY ')
    fi
    pids+=("${boundary_pids[@]}")
    logs+=("${boundary_logs[@]}")
    markers+=("${boundary_markers[@]}")
    deadline=$((SECONDS + 45))
    while :; do
        ready=1
        for i in "${!pids[@]}"; do
            kill -0 "${pids[i]}" 2>/dev/null || fail "observer exited: ${logs[i]}"
            if [[ ! -s ${logs[i]} ]] || ! rg -q "${markers[i]}" "${logs[i]}"; then
                ready=0
            fi
        done
        (( ready )) && break
        (( SECONDS < deadline )) || fail 'observer readiness deadline'
        sleep .25
    done
    printf 'ALL_OBSERVERS_READY epoch=%s\n' "$(date +%s.%N)" > "$prefix.observers-ready.txt"
    mode=early-only
    if (( dual_hold )); then mode=early-dual; fi
    if (( dual_soak )); then mode=early-soak; fi
    if (( dual_load )); then mode=early-load; fi
    if (( dual_reconnect )); then mode=early-reconnect; fi
    rc=0
    if (( dual_load )); then
        # Wyse listens only on its temporary Wi-Fi address. Initiate TCP
        # from the existing Asus direct NIC so no firewall change is needed.
        wyse "timeout $client_seconds bash $client/client-sustained.sh $tag --$mode-$variant --bssid-$bssid_band ${client_pm_profile}" \
            > "$prefix.client-run.txt" 2>&1 &
        load_client_pid=$!
        target=''
        for direction in uplink downlink bidirectional; do
            deadline=$((SECONDS + 90))
            if [[ -n $target ]]; then deadline=$((SECONDS + 45)); fi
            ready=''
            while (( SECONDS < deadline )); do
                if [[ -f $prefix.client-run.txt ]]; then
                    ready=$(rg -m 1 "^LOAD_READY mode=$direction address=192[.]168[.]76[.][0-9]{1,3}$" "$prefix.client-run.txt" || :)
                fi
                [[ -n $ready ]] && break
                kill -0 "$load_client_pid" 2>/dev/null || break
                sleep .25
            done
            if [[ -z $ready ]]; then cases_failed=1; break; fi
            peer=${ready##*address=}
            if [[ -n $target && $peer != "$target" ]]; then cases_failed=1; break; fi
            target=$peer
            if ! ip -4 route get "$target" from 192.168.76.2 oif enp4s0f4u2u4 \
                > "$prefix.load-$direction-route.txt" ||
                ! rg -q 'dev enp4s0f4u2u4 ' "$prefix.load-$direction-route.txt"; then
                cases_failed=1
                break
            fi
            if [[ $tso_payload != none && $direction == uplink ]]; then
                run_tso_payload "$target" > "$prefix.tso-witness.log" 2>&1 || { cases_failed=1; break; }
            fi
            if (( ap_load_series )) && [[ $direction == uplink ]]; then
                series="$prefix.ap-load-series.txt"
                { printf '%s\n' "$debugfs_reader"; cat "$(dirname "$helper")/ap-load-series.sh"; } |
                    remote_stream "sh -s -- $boot" > "$series" 2>&1 &
                ap_series_pid=$!
                deadline=$((SECONDS + 8))
                until [[ -s $series ]] && rg -qx 'LOAD_SERIES_READY' "$series"; do
                    if ! kill -0 "$ap_series_pid" 2>/dev/null || (( SECONDS >= deadline )); then
                        fail 'load series readiness failed'
                    fi
                    sleep .1
                done
            fi
            if [[ -n $ap_bridge_table ]]; then
                remote "set -e; test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot'; nft -j list table bridge $ap_bridge_table" \
                    > "$prefix.load-$direction-bridge-before.json" || { cases_failed=1; break; }
            fi
            snapshot_load before > "$prefix.load-$direction-ap-before.txt" || { cases_failed=1; break; }
            args=()
            case $direction in
                uplink) args=(-R) ;;
                bidirectional) args=(--bidir) ;;
            esac
            port=$(jq -er --arg m "$direction" '.ports[$m]' <<< "$flow_spec")
            load_rc=0
            timeout --signal=TERM --kill-after=2s 30s iperf3 -4 -c "$target" \
                -B 192.168.76.2 --bind-dev enp4s0f4u2u4 -p 52231 --cport "$port" -P "$streams" -t 15 -O 2 \
                --connect-timeout 4000 -J "${args[@]}" > "$prefix.load-$direction.json" \
                2>"$prefix.load-$direction-errors.txt" || load_rc=$?
            printf '%s\n' "$load_rc" > "$prefix.load-$direction-exit.txt"
            if (( load_rc )); then cases_failed=1; break; fi
            snapshot_load after > "$prefix.load-$direction-ap-after.txt" || { cases_failed=1; break; }
            if [[ -n $ap_bridge_table ]]; then
                remote "set -e; test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot'; nft -j list table bridge $ap_bridge_table" \
                    > "$prefix.load-$direction-bridge-after.json" || { cases_failed=1; break; }
            fi
        done
        wait "$load_client_pid" || rc=$?
        load_client_pid=''
        if (( ap_load_series )); then
            if [[ -z $ap_series_pid ]]; then
                cases_failed=1
            else
                wait "$ap_series_pid" || cases_failed=1
                ap_series_pid=''
                rg -qx "LOAD_SERIES_END boot=$boot samples=120" "$series" || cases_failed=1
                if (( !cases_failed && !rc )); then
                    for direction in uplink downlink bidirectional; do
                        uv run --no-project python -B "$(dirname "$helper")/load-series.py" "$series" \
                            --before "$prefix.load-$direction-ap-before.txt" \
                            --after "$prefix.load-$direction-ap-after.txt" > "$prefix.load-$direction-series.json" || cases_failed=1
                    done
                fi
            fi
        fi
    elif (( ap_ring3_probe )); then
        wyse "timeout $client_seconds bash $client/client-sustained.sh $tag --$mode-$variant --bssid-$bssid_band" > "$prefix.client-run.txt" 2>&1 &
        load_client_pid=$!
        deadline=$((SECONDS + 45))
        ready=''
        while (( SECONDS < deadline )); do
            ready=$(wyse "cat $client_data/$tag/early-only-snapshot.txt 2>/dev/null" || :)
            if [[ $ready == *' ipv4=192.168.76.145 '* ]] && rg -qx 'mac80211_active_links=0x0*1' <<< "$ready"; then break; fi
            ready=''
            kill -0 "$load_client_pid" 2>/dev/null || break
            sleep .25
        done
        printf '%s\n' "$ready" > "$prefix.ring3-client-ready.txt"
        if [[ -z $ready ]] || ! guard; then
            cases_failed=1
        else
            snapshot_rx > "$prefix.ring3-before.txt"
            snapshot_srng > "$prefix.ring3-before.srng.txt"
            # MLO unicast goes through the QCN6432 primary UMAC even
            # when only client link0 is active. Link-local multicast
            # exercises the per-link group TX path on both radios.
            echo link-local-ipv6-multicast > "$prefix.ring3-probe-mode.txt"
            probe_rc=0
            remote 'taskset -c 3 ping -6 -I br-lan -c 6 -i 1 -W 1 ff02::1' > "$prefix.ring3-ping.txt" 2>&1 || probe_rc=$?
            printf '%s\n' "$probe_rc" > "$prefix.ring3-ping-exit.txt"
            # Replies to group ICMP are optional; require actual ring3
            # submission, completion, IRQ delta and drain below instead.
            snapshot_rx > "$prefix.ring3-after.txt"
            snapshot_srng > "$prefix.ring3-after.srng.txt"
        fi
        wait "$load_client_pid" || rc=$?
        load_client_pid=''
    else
        if (( reconnect_count == 2 )); then
            wyse "timeout $client_seconds bash $client/client-sustained-cycle.sh $tag --$mode-$variant --bssid-$bssid_band --reconnect-count=2" > "$prefix.client-run.txt" 2>&1 || rc=$?
        else
            wyse "timeout $client_seconds bash $client/client-sustained.sh $tag --$mode-$variant --bssid-$bssid_band" > "$prefix.client-run.txt" 2>&1 || rc=$?
        fi
    fi
    printf '%s\n' "$rc" > "$prefix.client-exit.txt"
    # Let the bounded independent observers complete even if a client fault
    # interrupts the association; keep the evidence before any restore.
    wait "$trace_pid" || :
    trace_pid=''
    wait "$sample_pid" || :
    sample_pid=''
    wait "$ap_trace_pid" || cases_failed=1
    ap_trace_pid=''
    wait "$client_control_pid" || cases_failed=1
    client_control_pid=''
    if (( ip6_observe )); then
        wait "$ip6_pid" || cases_failed=1
        ip6_pid=''
        rg -qx "CLIENT_IP6_OBSERVER_END samples=$((observe_seconds + 1))" "$prefix.client-ip6.txt" || cases_failed=1
    fi
    for i in "${!boundary_pids[@]}"; do
        wait "${boundary_pids[i]}" || cases_failed=1
        [[ ! -s ${boundary_errors[i]} ]] || cases_failed=1
        # Derive the precise closing marker from the expected ready marker.
        end_marker=${boundary_markers[i]/_OBSERVER_READY/_OBSERVER_END}
        rg -q "${end_marker}.* malformed=0 packets=[0-9]+ drops=0$" \
            "${boundary_logs[i]}" || cases_failed=1
    done
    boundary_pids=()
    boundary_logs=()
    boundary_errors=()
    boundary_markers=()
    if [[ $wired_capture != none ]]; then
        capture_rc=0
        wait "$wired_capture_pid" || capture_rc=$?
        wired_capture_pid=''
        if [[ $wired_capture == ndp ]]; then
            if [[ $capture_rc != 0 ]] || [[ -s $prefix.wired-provisioning-split.txt ]] ||
               [[ -s $prefix.wired-ndp-decode.txt ]] ||
               ! uv run --no-project python -B "$(dirname "$helper")/split-wired-provisioning.py" \
                    --ndp "$prefix.wired-ndp.txt" --dhcp "$prefix.wired-dhcp.txt" \
                    --verify-status "$prefix.wired-ndp-status.txt"; then
                cases_failed=1
            fi
        elif [[ $capture_rc != 124 && $capture_rc != 0 ]] ||
             ! rg -qx '0 packets dropped by kernel' "$prefix.wired-icmp-status.txt"; then
            cases_failed=1
        fi
    fi
    if (( dhcp_boundaries )); then
        probe_client_wire_clock > "$prefix.client-wire-clock-after.txt" || cases_failed=1
    fi
    wyse "tar -C $client_data -cf - $tag" > "$prefix.client.tar" 2>"$prefix.client-archive-error.txt" || :
    remote 'cat /proc/sys/kernel/random/boot_id; dmesg' > "$prefix.ap-after.txt" 2>&1 || :
    if (( ap_association_trace )); then
        capture_rf after || fail 'RF after capture'
    fi
    if [[ $ap_rps_mask != none ]]; then
        wait "$ap_rps_pid" || cases_failed=1
        ap_rps_pid=''
        rg -qx 'RPS_PROFILE_END rc=0' "$prefix.ap-rps-profile.txt" || cases_failed=1
    fi
    if (( ap_edma_tx )); then
        wait "$ap_edma_tx_pid" || cases_failed=1
        ap_edma_tx_pid=''
        rg -qx 'EDMA_TX_END rc=0' "$prefix.ap-edma-tx-profile.txt" || cases_failed=1
    fi
    if [[ $ap_irq_plan != none ]]; then
        wait "$ap_irq_pid" || cases_failed=1
        ap_irq_pid=''
        rg -qx 'IRQ_PROFILE_END rc=0' "$prefix.ap-irq-profile.txt" || cases_failed=1
    fi
    if [[ $ap_aql != none ]]; then
        wait "$ap_aql_pid" || cases_failed=1
        ap_aql_pid=''
        rg -qx 'AQL_PROFILE_END rc=0' "$prefix.ap-aql-profile.txt" || cases_failed=1
    fi
    if [[ -n $ap_aql_high ]]; then
        wait "$ap_aql_pid" || cases_failed=1
        ap_aql_pid=''
        rg -qx 'AQL_LIMIT_END rc=0' "$prefix.ap-aql-limit-profile.txt" || cases_failed=1
    fi
    if (( ap_pmu )); then
        wait "$ap_pmu_pid" || cases_failed=1
        ap_pmu_pid=''
        rg -qx 'PMU_END rc=0' "$prefix.ap-pmu-profile.txt" || cases_failed=1
    fi
    if (( ap_perf )); then
        wait "$ap_pmu_pid" || cases_failed=1
        ap_pmu_pid=''
        rg -qx 'PERF_END rc=0' "$prefix.ap-perf-profile.txt" || cases_failed=1
        for file in perf.data perf.record.log perf.header perf.samples perf.decode.log kallsyms; do
            remote "set -eu; [ \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot' ]; cat '$ap_pmu_dir/$file'" \
                > "$prefix.$file" || cases_failed=1
        done
    fi
    if ! guard; then
        echo "AP_FAULT_AFTER_BAND_$band"
        exit 1
    fi
    if (( ap_reo_command_stats )); then
        snapshot_reo_commands > "$prefix.reo-command-after.txt"
        uv run --offline --no-project python -B "$(dirname "$helper")/reo-command-stats.py" \
            "$prefix.reo-command-before.txt" "$prefix.reo-command-after.txt" > "$prefix.reo-command-delta.json" || cases_failed=1
    fi
    snapshot_rx > "$prefix.rx-after.txt"
    snapshot_srng > "$prefix.rx-after.srng.txt"
    remote 'cat /proc/interrupts' > "$prefix.irq-after.txt"
    ring_args=()
    if (( ap_ring3_probe )); then ring_args=(--require-ring3); fi
    uv run --no-project python -B "$(dirname "$helper")/tx-ring-delta.py" "$prefix.rx-before.txt" "$prefix.rx-after.txt" --irq-before "$prefix.irq-before.txt" --irq-after "$prefix.irq-after.txt" "${ring_args[@]}" > "$prefix.tx-ring-delta.json" || cases_failed=1
    uv run --no-project python -B "$(dirname "$helper")/srng-pointer-delta.py" "$prefix.rx-before.srng.txt" "$prefix.rx-after.srng.txt" "$prefix.rx-before.txt" "$prefix.rx-after.txt" > "$prefix.srng-delta.json" || cases_failed=1
    uv run --no-project python -B "$(dirname "$helper")/tx-ring-delta.py" "$prefix.rx-before.txt" "$prefix.rx-after.txt" --device ahb-soc@0:wifi "${ring_args[@]}" > "$prefix.qcn-tx-ring-delta.json" || cases_failed=1
    if (( ap_ring3_probe )); then
        uv run --no-project python -B "$(dirname "$helper")/srng-pointer-delta.py" "$prefix.ring3-before.srng.txt" "$prefix.ring3-after.srng.txt" "$prefix.ring3-before.txt" "$prefix.ring3-after.txt" > "$prefix.ring3-srng-delta.json" || cases_failed=1
        jq -e '.correlation["3"] | .queued > 0 and .queued == .completed and .tcl_produced_matches and .wbm_consumed_matches and .drained' "$prefix.srng-delta.json" >/dev/null || cases_failed=1
        jq -e '.rings[] | select(.tcl == 3) | .queued > 0 and .queued == .completed' "$prefix.qcn-tx-ring-delta.json" >/dev/null || cases_failed=1
    fi
    snapshot_icmp > "$prefix.icmp-after.txt"
    uv run --no-project python -B "$delta_helper" "$prefix.rx-before.txt" "$prefix.rx-after.txt" > "$prefix.rx-delta.json" || cases_failed=1
    # WBM routing changes RX return buffers as well as TX completions.
    jq -e '(.increments | keys | sort) == ["ahb-c000000.wifi", "ahb-soc@0:wifi"] and all(.increments[]; (."RX totals/Invalid RBM" // 0) == 0)' "$prefix.rx-delta.json" >/dev/null || cases_failed=1
    result_file=short-hold-result.txt
    expected=short_hold_all_replies=1
    if (( dual_hold )); then
        result_file=short-dual-hold-result.txt
        expected=short_dual_hold_pass=1
    fi
    if (( dual_reconnect )); then
        result_file=reconnect-result.txt
        expected=reconnect_pass=1
    fi
    if (( dual_load )); then
        result_file=dual-stack-load-result.txt
        expected=dual_stack_load_pass=1
        uv run --no-project python -B "$(dirname "$helper")/load-result.py" \
            "$prefix.client.tar" "$tag" "$prefix" > "$prefix.load-result.json" 2>"$prefix.load-result-errors.txt" ||
            cases_failed=1
        if [[ -n $client_pm_profile ]]; then
            jq -e --arg p "${client_pm_profile#--pm=}" '.pm_load_profile == $p' "$prefix.load-result.json" >/dev/null || cases_failed=1
        else
            jq -e '.pm_load_profile == null' "$prefix.load-result.json" >/dev/null || cases_failed=1
        fi
    fi
    if (( client_stall_observe )); then
        uv run --offline --no-project python -B "$(dirname "$helper")/report-client-stall.py" \
            "$prefix.client.tar" "$tag" "$prefix.client-control-trace.txt" \
            > "$prefix.stall-report.json" 2>"$prefix.stall-report-errors.txt" || cases_failed=1
    fi
    result=$(tar -xOf "$prefix.client.tar" "$tag/$result_file" 2>/dev/null || :)
    if (( reconnect_count == 2 )); then
        cycle_count=$(tar -xOf "$prefix.client.tar" "$tag/reconnect-count.txt" 2>/dev/null || :)
        cycle_passes=$(tar -xOf "$prefix.client.tar" "$tag/reconnect-cycles.txt" 2>/dev/null || :)
        if [[ $cycle_count != expected=2 || $cycle_passes != $'cycle=1 result=pass\ncycle=2 result=pass' ]]; then
            cases_failed=1
        fi
    fi
    if [[ $rc != 0 || $result != "$expected" ]]; then
        cases_failed=1
    fi
    printf 'CASE_COMPLETE band=%s client_rc=%s hold=%s tag=%s\n' "$band" "$rc" "$result" "$tag"
done
echo PRIMARY_CLIENT_CASES_COMPLETE
exit "$cases_failed"
