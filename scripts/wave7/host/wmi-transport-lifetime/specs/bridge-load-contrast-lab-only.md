# Physical bridge load qualification

On a fully qualified bridge-capable 6g160 image, invoke
`run-bridge-load-contrast.sh RUN OUTPUT CLIENT_IPV4 FLOW_PLAN`. The same
boot, same exact module closure, radio, client, IRQ plan and benchmark
tuples are used for disabled/enabled/disabled flow admission. Both controls
also use bridge conntrack and an empty flowtable, so this measures incremental
shortcut benefit, not conntrack cost relative to the original unmodified AP.
A separate original-image load is needed for that absolute comparison.

The runner requires the direct LAN and AP bridge ports in forwarding state,
no VLAN filtering, no pre-existing bridge rules or flowtables, and an exact
kernel notes/module witness. It owns a private nft table with the two
benchmark addresses and exact registered TCP port set. A separate bounded
SSH guard owns table cleanup, including EOF/timeout; normal release and
failure paths remove only this table. It retains and verifies unrelated
firewall structure. Each direction has sealed before/after nft JSON and
the existing measured receiver payload, CPU, throughput and latency evidence.
A slow-path byte deficit relative to delivered payload is a conservative lower
bound on shortcut payload (normal packet headers and retransmissions only
increase slow-path bytes). A lack of deficit is inconclusive, not proof of
no hits. Report per-phase witnesses and A/B/A drift. No automatic startup
policy changes or production flowtable activation.

The exact generated baseline and accelerated rules, normal release, EOF
cleanup and refusal to replace a pre-existing table passed in a diskless
two-CPU guest using nftables 1.1.7. Captured raw JSON is stored in
`fixtures/bridge-load` and used to validate the real schema and complete
admission expressions.
