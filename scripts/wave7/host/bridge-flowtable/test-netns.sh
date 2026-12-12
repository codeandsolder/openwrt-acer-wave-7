#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Run only in a dedicated guest or isolated user/mount/network namespace.
set -Eeuo pipefail
# One authoritative matrix for guest execution and host-side admission.
for_each_case() {
    local callback=$1 family proto topology action
    for family in 4 6; do
        for proto in tcp udp; do
            for topology in plain pvid upper tagged tag-pop-pvid tag-pop-other; do
                "$callback" "$family" "$proto" "$topology" none
            done
        done
    done
    for action in isolation stp fdb age rules locked detach mtu promisc; do
        "$callback" 4 udp plain "$action"
    done
    "$callback" 4 udp pvid vlan-change
    "$callback" 4 udp pvid pvid-move
}
list_case() { printf '%s-%s-%s-%s\n' "$@"; }
if [[ $# == 1 && $1 == --list-cases ]]; then
    for_each_case list_case
    exit
fi
[[ $# -ge 2 && $# -le 4 ]] || { echo 'usage: test-netns.sh baseline|accelerated ECHO_PEER [CASE [--split-cpus]]' >&2; exit 2; }
mode=$1
peer=$(realpath -e "$2")
selected=${3:-all}
[[ $mode == baseline || $mode == accelerated ]] || exit 2
[[ -x $peer ]]
client_prefix=() server_prefix=()
if [[ $# == 4 ]]; then
    [[ $4 == --split-cpus ]]
    # Explicitly place the two endpoint processes on different online CPUs.
    # Only the disposable two-vCPU guest uses this mode.
    [[ $(cat /sys/devices/system/cpu/online) == 0-1 ]]
    client_prefix=(taskset -c 0)
    server_prefix=(taskset -c 1)
fi
umask 077
scratch=$(mktemp -d)
a="w7-$BASHPID-a"
b="w7-$BASHPID-b"
sw="w7-$BASHPID-sw"
server_pid='' client_pid=''
cleanup_case() {
    for pid in "$client_pid" "$server_pid"; do
        if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi
    done
    client_pid='' server_pid=''
    for ns in "$a" "$b" "$sw"; do ip netns del "$ns" 2>/dev/null || :; done
}
cleanup() {
    local rc=$?
    if (( rc )); then
        echo "BRIDGE_FLOWTABLE_FAIL rc=$rc" >&2
        for log in "$scratch"/*/*.log; do [[ ! -f $log ]] || { echo "=== $log"; cat "$log"; }; done
    fi
    cleanup_case
    rm -rf "$scratch"
    trap - EXIT
    exit "$rc"
}
trap cleanup EXIT
fail(){ echo "BRIDGE_FLOWTABLE_FAIL $*" >&2; exit 1; }
nft_ns(){ ip netns exec "$1" nft "${@:2}"; }
bridge_ns(){ ip netns exec "$sw" bridge "$@"; }
wait_file() {
    local f=$1 pid=$2 i
    for ((i=0;i<200;i++)); do
        [[ ! -f $f ]] || return 0
        kill -0 "$pid" 2>/dev/null || return 1
        sleep .05
    done
    return 1
}
counter() {
    local ns=$1 family=$2 table=$3 name=$4
    nft_ns "$ns" list counter "$family" "$table" "$name" |
        awk '$1=="packets" && $2~/^[0-9]+$/ { print $2; found++ } END { if(found!=1) exit 1 }'
}

run_case() {
    local family=$1 proto=$2 topology=$3 action=$4 name="$1-$2-$3-$4"
    [[ $selected == all || $selected == "$name" ]] || return 0
    local gate="$scratch/$name" pa=p1 pb=p2 ea=a0 eb=b0 dest iprule
    mkdir "$gate"
    for ns in "$a" "$b" "$sw"; do ip netns add "$ns"; ip -n "$ns" link set lo up; done
    ip -n "$sw" link add p1 type veth peer name a0 netns "$a"
    ip -n "$sw" link add p2 type veth peer name b0 netns "$b"
    ip -n "$a" link set a0 address 02:00:00:00:00:01
    ip -n "$b" link set b0 address 02:00:00:00:00:02
    for pair in "$sw p1" "$sw p2" "$a a0" "$b b0"; do
        read -r ns dev <<< "$pair"; ip -n "$ns" link set "$dev" up
    done
    if [[ $topology == pvid || $topology == tagged || $topology == tag-pop-* ]]; then
        ip -n "$sw" link add br0 type bridge vlan_filtering 1 vlan_default_pvid 0
    else
        ip -n "$sw" link add br0 type bridge
    fi
    if [[ $topology == upper || $topology == tagged ]]; then
        ip -n "$a" link add link a0 name av type vlan id 17
        ip -n "$b" link add link b0 name bv type vlan id 17
        ea=av eb=bv
        ip -n "$a" link set "$ea" up
        ip -n "$b" link set "$eb" up
    fi
    if [[ $topology == upper ]]; then
        ip -n "$sw" link add link p1 name p1v type vlan id 17
        ip -n "$sw" link add link p2 name p2v type vlan id 17
        pa=p1v pb=p2v
        ip -n "$sw" link set "$pa" up
        ip -n "$sw" link set "$pb" up
    fi
    ip -n "$sw" link set "$pa" master br0
    ip -n "$sw" link set "$pb" master br0
    if [[ $topology == pvid || $topology == tag-pop-* ]]; then
        for dev in "$pa" "$pb"; do bridge_ns vlan add dev "$dev" vid 17 pvid untagged; done
    elif [[ $topology == tagged ]]; then
        for dev in "$pa" "$pb"; do bridge_ns vlan add dev "$dev" vid 17; done
    fi
    ip -n "$sw" link set br0 up
    local tag_vid=0
    if [[ $topology == tag-pop-* ]]; then
        tag_vid=17
        if [[ $topology == tag-pop-other ]]; then
            tag_vid=23
            for dev in "$pa" "$pb"; do
                bridge_ns vlan add dev "$dev" vid "$tag_vid" untagged
            done
            # Make the erroneous PVID-based admission appear valid for
            # the same MAC pair, even though these packets used VID23.
            bridge_ns fdb replace 02:00:00:00:00:01 dev "$pa" master static vlan 17
            bridge_ns fdb replace 02:00:00:00:00:02 dev "$pb" master static vlan 17
        fi
        # Both endpoints send tagged frames and receive untagged frames.
        # The bridge forward hook sees the post-egress tag removal.
        for pair in "$a $ea" "$b $eb"; do
            read -r ns dev <<< "$pair"
            ip netns exec "$ns" tc qdisc add dev "$dev" clsact
            ip netns exec "$ns" tc filter add dev "$dev" egress protocol all matchall action vlan push id "$tag_vid"
        done
    fi
    if [[ $family == 4 ]]; then
        ip -n "$a" addr add 192.0.2.1/24 dev "$ea"
        ip -n "$b" addr add 192.0.2.2/24 dev "$eb"
        ip -n "$a" neigh replace 192.0.2.2 lladdr 02:00:00:00:00:02 nud permanent dev "$ea"
        ip -n "$b" neigh replace 192.0.2.1 lladdr 02:00:00:00:00:01 nud permanent dev "$eb"
        for ns in "$a" "$b"; do ip netns exec "$ns" sysctl -qw net.ipv4.ip_default_ttl=1; done
        dest=192.0.2.2:19071
        iprule='ip ttl'
    else
        ip -n "$a" -6 addr add 2001:db8:17::1/64 dev "$ea" nodad
        ip -n "$b" -6 addr add 2001:db8:17::2/64 dev "$eb" nodad
        ip -n "$a" -6 neigh replace 2001:db8:17::2 lladdr 02:00:00:00:00:02 nud permanent dev "$ea"
        ip -n "$b" -6 neigh replace 2001:db8:17::1 lladdr 02:00:00:00:00:01 nud permanent dev "$eb"
        ip netns exec "$a" sysctl -qw "net.ipv6.conf.$ea.hop_limit=1"
        ip netns exec "$b" sysctl -qw "net.ipv6.conf.$eb.hop_limit=1"
        dest='[2001:db8:17::2]:19071'
        iprule='ip6 hoplimit'
    fi
    for ns in "$a" "$b"; do
        nft_ns "$ns" -f - <<EOF
table inet endpoint {
    counter received {}
    chain input {
        type filter hook input priority 0; policy accept;
        meta l4proto $proto $iprule != 1 drop
        meta l4proto $proto counter name received
    }
}
EOF
    done
    local ft='' admit='' mirror=''
    if [[ $action == promisc ]]; then
        mirror='counter local_rx {}
    chain input { type filter hook input priority 0; policy accept; meta l4proto udp counter name local_rx; }'
    fi
    if [[ $mode == accelerated ]]; then
        ft="flowtable f { hook ingress priority 0; devices = { $pa, $pb }; counter; }"
        admit="meta l4proto $proto ct state established flow add @f"
    fi
    nft_ns "$sw" -f - <<EOF
table bridge wave {
    counter slow_ab {}
    counter slow_ba {}
    $ft
    $mirror
    chain forward {
        type filter hook forward priority 0; policy accept;
        iifname "$pa" meta l4proto $proto counter name slow_ab
        iifname "$pb" meta l4proto $proto counter name slow_ba
        $admit
        ct state established,related accept
    }
}
EOF
    ip netns exec "$sw" sysctl -qw net.netfilter.nf_conntrack_acct=1
    ip netns exec "$b" "${server_prefix[@]}" "$peer" server "$proto" "$dest" "$gate" > "$gate/server.log" 2>&1 &
    server_pid=$!
    wait_file "$gate/ready" "$server_pid" || fail "$name server not ready"
    local role=client
    case "$action" in isolation|stp|fdb|rules|locked|detach|vlan-change|mtu) role=client-block;; esac
    ip netns exec "$a" "${client_prefix[@]}" "$peer" "$role" "$proto" "$dest" "$gate" > "$gate/client.log" 2>&1 &
    client_pid=$!
    wait_file "$gate/phase" "$client_pid" || fail "$name first phase"
    local slow_ab slow_ba recv_a recv_b
    slow_ab=$(counter "$sw" bridge wave slow_ab)
    slow_ba=$(counter "$sw" bridge wave slow_ba)
    recv_a=$(counter "$a" inet endpoint received)
    recv_b=$(counter "$b" inet endpoint received)
    echo "PHASE $name slow=$slow_ab/$slow_ba receive=$recv_a/$recv_b"
    (( recv_a >= 64 && recv_b >= 64 )) || fail "$name TTL/hoplimit or payload traffic absent"
    if (( tag_vid )); then
        for pair in "$a $ea" "$b $eb"; do
            read -r ns dev <<< "$pair"
            ip netns exec "$ns" tc -s filter show dev "$dev" egress |
                awk '/Sent [0-9]+ bytes [0-9]+ pkt/{if ($4 >= 64) ok=1} END{exit !ok}' ||
                fail "$name no tagged TX witness"
        done
        bridge_ns fdb show dev "$pa" vlan "$tag_vid" |
            awk '/^02:00:00:00:00:01 /{ok=1} END{exit !ok}' || fail "$name no source FDB witness"
        bridge_ns fdb show dev "$pb" vlan "$tag_vid" |
            awk '/^02:00:00:00:00:02 /{ok=1} END{exit !ok}' || fail "$name no reverse FDB witness"
    fi
    if [[ $mode == accelerated && $topology != tagged && $topology != tag-pop-* ]]; then
        (( slow_ab <= 20 && slow_ba <= 20 )) || fail "$name no bidirectional shortcut"
        ip netns exec "$sw" cat /proc/net/nf_conntrack > "$gate/conntrack.log"
        awk 'index($0,"[OFFLOAD]") && index($0,"dport=19071"){hit=1} END{exit !hit}' "$gate/conntrack.log" ||
            fail "$name missing conntrack offload witness"
    else
        (( slow_ab >= 64 && slow_ba >= 64 )) || fail "$name unexpectedly bypassed normal bridge"
        if [[ $mode == accelerated ]]; then
            ip netns exec "$sw" cat /proc/net/nf_conntrack > "$gate/conntrack.log"
            awk 'index($0,"[OFFLOAD]") && index($0,"dport=19071"){hit=1} END{exit hit}' "$gate/conntrack.log" ||
                fail "$name tagged traffic unexpectedly admitted"
        fi
    fi
    local local_rx=0
    if [[ $action == promisc ]]; then local_rx=$(counter "$sw" bridge wave local_rx); fi
    case "$action" in
        none) ;;
        isolation)
            bridge_ns link set dev "$pa" isolated on
            bridge_ns link set dev "$pb" isolated on ;;
        stp)
            bridge_ns link set dev "$pb" state 0
            bridge_ns link show dev "$pb" | awk '/state disabled/{ok=1} END{exit !ok}' || fail "$name port did not enter disabled STP state" ;;
        locked)
            bridge_ns link set dev "$pa" locked on
            bridge_ns fdb del 02:00:00:00:00:01 dev "$pa" master ;;
        detach) ip -n "$sw" link set "$pb" nomaster ;;
        vlan-change) bridge_ns vlan del dev "$pb" vid 17 ;;
        pvid-move)
            # Both ports still have a valid bidirectional path, but its
            # VLAN identity is not the one admitted by the old flow.
            for dev in "$pa" "$pb"; do bridge_ns vlan add dev "$dev" vid 23 pvid untagged; done
            bridge_ns fdb replace 02:00:00:00:00:01 dev "$pa" master static vlan 23
            bridge_ns fdb replace 02:00:00:00:00:02 dev "$pb" master static vlan 23 ;;
        mtu)
            # A 512-byte UDP payload can no longer traverse this port.
            ip -n "$sw" link set "$pb" mtu 400
            ip -n "$sw" -o link show "$pb" | awk '/ mtu 400 /{ok=1} END{exit !ok}' || fail "$name MTU unchanged" ;;
        promisc) ip -n "$sw" link set br0 promisc on ;;
        fdb)
            ip -n "$sw" link add p3 type veth peer name sink
            ip -n "$sw" link set p3 master br0
            ip -n "$sw" link set sink up
            ip -n "$sw" link set p3 up
            bridge_ns fdb replace 02:00:00:00:00:02 dev p3 master static ;;
        age) bridge_ns fdb del 02:00:00:00:00:02 dev "$pb" master ;;
        rules)
            nft_ns "$sw" -f - <<'EOF'
delete table bridge wave
table bridge wave {
    chain forward {
        type filter hook forward priority 0; policy drop;
    }
}
EOF
            ;;
        *) fail "invalid action $action";;
    esac
    touch "$gate/continue"
    wait "$client_pid" || fail "$name client failed"
    client_pid=
    if [[ $role == client-block ]]; then
        kill -0 "$server_pid" || fail "$name server died during blocking test"
        [[ $(counter "$b" inet endpoint received) == "$recv_b" ]] ||
            fail "$name payload reached blocked destination"
        awk '/^PEER_BLOCK_PASS$/{ok=1} END{exit !ok}' "$gate/client.log" || fail "$name missing blocked witness"
    else
        wait "$server_pid" || fail "$name server failed"
        server_pid=
        awk '/^PEER_COMPLETE$/{ok=1} END{exit !ok}' "$gate/client.log" || fail "$name missing peer witness"
        case "$action" in
            age|pvid-move)
                # Delivery alone would also pass with an obsolete shortcut.
                # The first packet must return to the ordinary bridge.
                (( $(counter "$sw" bridge wave slow_ab) > slow_ab )) || fail "$name stale shortcut survived path change" ;;
            promisc)
                # The bridge's local input path must receive each request
                # and reply, while forwarding still delivers both ways.
                (( $(counter "$sw" bridge wave local_rx) - local_rx >= 128 )) || fail "$name missing local promiscuous delivery"
                (( $(counter "$sw" bridge wave slow_ab) - slow_ab >= 64 && $(counter "$sw" bridge wave slow_ba) - slow_ba >= 64 )) || fail "$name promiscuous traffic bypassed bridge" ;;
        esac
    fi
    echo "PASS $mode $name"
    cleanup_case
    passed=$((passed+1))
}

passed=0
for_each_case run_case
(( passed > 0 )) || fail "unknown case $selected"
echo "BRIDGE_FLOWTABLE_TEST_PASS mode=$mode cases=$passed"
