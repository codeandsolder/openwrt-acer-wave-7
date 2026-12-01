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
source learning and FDB used time. Bridge ingress records original untagged
status and the admitted VID in the bridge control block: the forward hook
may see a VLAN tag that was removed on egress, and must not infer the
original VID from the current port PVID. Switchdev TX forwarding offload
ports are not eligible for this software path, including after admission. Unsupported paths stay in the normal
bridge. Hardware/XDP offload and builds with br_netfilter are explicitly
excluded from this prototype; the latter can install additional runtime L3
hooks, so checking an skb extension at ingress alone is insufficient.

## Evidence and gate

Exact prepared 6.18.64 source: the current-native-closure used for the Wave 7
main consolidation. Strict git apply check passed. Six changed C translation
units and all 25 recorded bridge translation units (including br.c's
control-block size assertion) compiled with their recorded Kbuild commands
through managed sccache and Werror. The dependency files confirmed the
replacement headers were used. This is a compile smoke test only.

Before a live trial, build the full kernel/module closure (both headers change
shared data structures), enable NF_CONNTRACK_BRIDGE through kmod-nft-bridge,
check the matching nft userspace's bridge-family support and run the
[namespace integration tests](../../bridge-flowtable/README.md). Require observed offload hits in both directions
as well as IPv4/IPv6 TCP/UDP delivery with unchanged TTL/hop limit. Exercise
VLAN uppers and untagged PVID, tagged traffic fallback, FDB learning and ageing,
MAC movement, STP/MST, locked and isolated ports, interface removal, ruleset
replacement, MTU/GSO, and switchdev interactions. Verify that normal routed
flowtables are unchanged. No acceleration or policy-equivalence result yet.

## Full kernel trial packaging

Use the full kernel closure audit with explicit `--add-module NAME.ko`
for each newly introduced module. The candidate must retain every module in
the parent. An addition has `parent_sha256: null`; no removal, undeclared
addition, duplicate filename, unresolved import, invalid vermagic or
dependency cycle is permitted. The kernel-trial spec pins the resulting
closure, config, replacement FIT and every candidate module. Only declared
module additions are allowed to extend the root inventory; they are
regular root-owned 0644 files and do not alter autoload policy. All existing
RF/policy/FIT metadata and root roundtrip gates remain active. Runtime
attestation checks the complete module-file inventory and exact hashes,
not only the expected files. Load the new conntrack module explicitly for
the isolated bridge experiment, and require an eligible bridge ruleset and
actual shortcut counters before measuring load. This generic identity
gate does not assert PMU availability; measurement-specific feature gates
belong to the corresponding experiment.
