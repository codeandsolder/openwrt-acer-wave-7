# Bridge-family software flowtable prototype (Linux 6.18.64)

Experimental patch, deliberately outside OpenWrt's applied patch directories.
Do not enable it in a normal board build or treat object compilation as a
functional validation. Based on Pablo Neira Ayuso's [v5 bridge flowtable
proposal](https://github.com/intel-lab-lkp/linux/commit/2cd4b09edee4ed6ef7facb595c41262805dea082),
adapted to the actual Wave 7 kernel and existing OpenWrt 708 FDB callback.

The prototype registers a software-only bridge-family table, admits confirmed
TCP and reply-seen UDP conntracks, preserves Ethernet and IP headers, and uses
the actual ingress and egress bridge ports rather than peeling VLAN netdevices.
It revalidates the bridge, source and destination FDB, port state, PVID,
untagged egress policy and isolation on each accelerated packet. It refreshes
source learning and FDB used time. Unsupported paths stay in the normal
bridge. Hardware/XDP offload and builds with br_netfilter are explicitly
excluded from this prototype; the latter can install additional runtime L3
hooks, so checking an skb extension at ingress alone is insufficient.

## Evidence and gate

Exact prepared 6.18.64 source: the current-native-closure used for the Wave 7
main consolidation. Strict git apply check passed. Five changed C translation
units (br_nf_utils, nf_flow_table_inet, nf_flow_table_ip,
nf_flow_table_path and nft_flow_offload) compiled with their recorded Kbuild
commands through managed sccache and Werror. The dependency files confirmed
the replacement headers were used. This is a compile smoke test only.

Before a live trial, build the full kernel/module closure (both headers change
shared data structures), enable NF_CONNTRACK_BRIDGE through kmod-nft-bridge,
check the matching nft userspace's bridge-family support and add actual
namespace integration tests. Require observed offload hits in both directions
as well as IPv4/IPv6 TCP/UDP delivery with unchanged TTL/hop limit. Exercise
VLAN uppers and untagged PVID, tagged traffic fallback, FDB learning and ageing,
MAC movement, STP/MST, locked and isolated ports, interface removal, ruleset
replacement, MTU/GSO, and switchdev interactions. Verify that normal routed
flowtables are unchanged. No acceleration or policy-equivalence result yet.
