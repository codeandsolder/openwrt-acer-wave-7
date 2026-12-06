#!/usr/bin/env bash
# Compare the same bridge-capable kernel with and without scoped flow admission.
set -Eeuo pipefail
umask 077
fail(){ echo "BRIDGE_LOAD_CONTRAST_FAIL $*" >&2; exit 1; }
[[ $# == 4 ]] || fail 'usage: RUN OUTPUT CLIENT_IPV4 FLOW_PLAN'
run=$(realpath -e "$1"); base=$(dirname "$(dirname "$run")"); out=$(realpath -m "$2")
peer=$3; plan=$4
h=$(dirname "$(realpath "$0")")
lab=/home/jan/firmware/wave7/trials
[[ "$run" == "$lab"/*/runs/native-* && "$out" == "$base"/harness-verification/* ]] || fail 'trial directory'
manifest="$base/native-manifest.json"
[[ $(cat "$run/status") == SOAK_PASS && $(jq -er .band_profile "$manifest") == 6g160 ]] || fail 'AP qualification'
jq -e '.full_module_sha256 == .module_sha256 and (.full_module_sha256 | has("nf_conntrack_bridge.ko")) and has("kernel_notes_sha256")' "$manifest" >/dev/null || fail 'complete bridge-capable kernel required'
boot=$(sed -n 's/^boot=//p' "$run/last-state.txt")
[[ $boot =~ ^[0-9a-f-]{36}$ ]] || fail 'boot pin'
lock="$lab/20261120-secondary-ap-guard8/.lab-control.lock"
[[ -f $lock && ! -L $lock && -O $lock ]] || fail 'lab lock'
if [[ ! /proc/self/fd/8 -ef "$lock" ]]; then exec 8<>"$lock"; fi
flock -n 8 || fail 'lab busy'
source "$h/trial-output.sh"
create_trial_output "$base" "$out"
exec > >(tee "$out/wrapper.log") 2>&1
remote_stream(){
    ssh -T -i /home/jan/.ssh/wave7-root-rsa -o BindInterface=enp4s0f4u2u4 -o BindAddress=192.168.76.2 \
        -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=3 -o ServerAliveInterval=4 -o ServerAliveCountMax=2 \
        -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$run/known_hosts" root@192.168.76.1 "$@"
}
remote(){ remote_stream "$@" </dev/null; }
witness(){ uv run --offline --no-project python -B "$h/bridge-load-witness.py" "$@"; }
guard_fd=''; guard_pid=''; loaded=0; table=''
# A separate SSH channel owns each temporary nft table. Its shell removes
# the table on release, EOF, signal, or a bounded read timeout.
release(){
    local rc=0
    if [[ -n $guard_fd ]]; then
        printf 'release\n' >&"$guard_fd" || rc=1
        exec {guard_fd}>&-
        guard_fd=''
    fi
    if [[ -n $guard_pid ]]; then
        wait "$guard_pid" || rc=1
        guard_pid=''
    fi
    return "$rc"
}
unload(){
    if (( loaded )); then
        remote "set -e; test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot'; rmmod nf_conntrack_bridge; test ! -d /sys/module/nf_conntrack_bridge" || return 1
        loaded=0
    fi
}
cleanup(){
    local rc=$?
    trap - EXIT INT TERM
    release || rc=1
    unload || rc=1
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap '' PIPE
# Validate all input interpolations before accessing the device.
table=wave7_bridge_$(printf '%s' "$out" | sha256sum | cut -c1-12)
witness rules "$table" "$peer" "$plan" baseline > "$out/preflight.nft"
kernel=$(jq -er .kernel "$manifest")
[[ $kernel =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]] || fail 'kernel pin'
notes=$(jq -er .kernel_notes_sha256 "$manifest")
module=$(jq -er '.full_module_sha256["nf_conntrack_bridge.ko"]' "$manifest")
[[ $notes =~ ^[a-f0-9]{64}$ && $module =~ ^[a-f0-9]{64}$ ]] || fail 'hash pins'
remote "set -e
    test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot'
    test \"\$(sha256sum /sys/kernel/notes | cut -d ' ' -f1)\" = '$notes'
    for f in /rom/lib/modules/$kernel/nf_conntrack_bridge.ko /lib/modules/$kernel/nf_conntrack_bridge.ko; do
        test \"\$(sha256sum \"\$f\" | cut -d ' ' -f1)\" = '$module'
    done
    test \"\$(cat /sys/class/net/br-lan/bridge/vlan_filtering)\" = 0
    for p in lan ap-mld0; do
        test -d /sys/class/net/br-lan/brif/\$p
        test \"\$(cat /sys/class/net/\$p/brport/state)\" = 3
    done
    nft -j list ruleset" > "$out/preflight-ruleset.json"
# Avoid unrelated existing bridge rules or flowtables which could intercept
# the test before our software shortcut. No changes to the ordinary fw4 table.
jq -e 'all(.nftables[]; (.table.family // "") != "bridge" and (has("flowtable") | not))' "$out/preflight-ruleset.json" >/dev/null || fail 'existing bridge policy/flowtable'
policy_structure(){
    jq -cS '[.nftables[] | select(has("metainfo")|not)] |
        walk(if type=="object" and has("counter") and (.counter|type=="object")
             then .counter |= del(.packets,.bytes) else . end)' "$1"
}
policy_structure "$out/preflight-ruleset.json" > "$out/preflight-policy.json"
if ! remote 'test -d /sys/module/nf_conntrack_bridge'; then
    remote "set -e; test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot'; insmod /lib/modules/$kernel/nf_conntrack_bridge.ko"
    loaded=1
fi
remote 'test -d /sys/module/nf_conntrack_bridge' || fail 'bridge conntrack module not loaded'
cases=()
for label in a b a2; do
    case_dir="$out/$label"; mkdir "$case_dir"
    mode=baseline; [[ $label != b ]] || mode=accelerated
    table=wave7_bridge_$(printf '%s' "$case_dir" | sha256sum | cut -c1-12)
    witness rules "$table" "$peer" "$plan" "$mode" > "$case_dir/rules.nft"
    rules=$(cat "$case_dir/rules.nft")
    # nft -c validates actual userspace/kernel support. Refuse existing
    # tables before installing; never flush or delete another ruleset.
    command="set -- '$boot' '$table'
rules=\$(cat <<'WAVE7_RULES'
$rules
WAVE7_RULES
)
$(cat "$h/bridge-load-guard.sh")"
    [[ ${#command} -lt 9000 ]] || fail 'guard command size'
    coproc GUARD { remote_stream "$command" > "$case_dir/guard.log" 2>&1; }
    guard_pid=$GUARD_PID
    exec {guard_fd}>&"${GUARD[1]}"
    deadline=$((SECONDS + 30))
    until rg -qx BRIDGE_TABLE_READY "$case_dir/guard.log"; do
        kill -0 "$guard_pid" 2>/dev/null && (( SECONDS < deadline )) || fail 'table installation'
        sleep .2
    done
    remote "set -e; test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot'; nft -j list table bridge $table" > "$case_dir/before.json"
    result=$(contrast_load_output "$base" "$out" "$label")
    bash "$h/run-band-load.sh" "$run" "$result" --irq-diagnostic=reo-all "--flow-plan=$plan" "--bridge-table=$table" || fail 'load qualification'
    remote "set -e; test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot'; nft -j list table bridge $table" > "$case_dir/after.json"
    release || fail 'table cleanup'
    rg -qx BRIDGE_TABLE_REMOVED "$case_dir/guard.log" || fail 'missing cleanup witness'
    remote "set -e; test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot'; ! nft list table bridge $table >/dev/null 2>&1" || fail 'table remained'
    remote "set -e; test \"\$(cat /proc/sys/kernel/random/boot_id)\" = '$boot'; nft -j list ruleset" > "$case_dir/policy-after.json"
    [[ $(policy_structure "$case_dir/policy-after.json") == "$(cat "$out/preflight-policy.json")" ]] || fail 'unrelated firewall policy changed'
    archive=$(realpath -e "$(cat "$result/single-6-dir.txt")")
    [[ "$archive" == "$run"/client-ab-* && $(cat "$archive/status") == exit=0 ]] || fail 'load archive'
    (cd "$archive"; sha256sum --strict -c SHA256SUMS >/dev/null) || fail 'load archive seal'
    cp "$archive/band-6.load-result.json" "$case_dir/traffic.json"
    for direction in uplink downlink bidirectional; do
        for side in before after; do
            cp "$archive/band-6.load-$direction-bridge-$side.json" "$case_dir/$direction-$side.json"
        done
    done
    cp "$result/single-6-qualified.json" "$case_dir/load.json"
    witness witness "$table" "$peer" "$plan" "$mode" "$case_dir/before.json" "$case_dir/after.json" "$case_dir/traffic.json" --phase-dir "$case_dir" > "$case_dir/witness.json"
    (cd "$case_dir"; sha256sum rules.nft guard.log before.json after.json *-before.json *-after.json traffic.json load.json witness.json policy-after.json > SHA256SUMS)
    printf '%s\n' "$archive" > "$case_dir/archive.txt"
    cases+=("$case_dir")
done
witness summarize "${cases[@]}" > "$out/summary.json"
unload || fail 'conntrack module restoration'
sha256sum "$out/summary.json" > "$out/summary.sha256"
# A lack of shortcut hits is evidence too; do not claim acceleration
# solely because iperf throughput changed.
echo "BRIDGE_LOAD_CONTRAST_COMPLETE $(date -Is) shortcut=$(jq -er .bidirectional_shortcut_proven "$out/summary.json")"
