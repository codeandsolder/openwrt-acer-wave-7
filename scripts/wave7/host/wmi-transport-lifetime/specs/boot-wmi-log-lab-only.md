# Autonomous VDEV boot log (lab-only)

The SSH pre-probe observer can attach too late because the first radio probe
starts autonomously before management access. The 2026-12-01 07:28 witness6
boot explicitly rejected the late arm. Do not change the existing radio or
recovery delay to accommodate an observer.

This patch is applied on top of the exact `peer-wmi-witness-lab-only.patch`
module closure, not to production OpenWrt. It logs the serialized scalar
VDEV channel command immediately before publication and the original WMI
VDEV response before the driver completion. This includes firmware status,
response type, chain mask, configured stream counts and raw power. No key,
frame payload, command modification or new dependency is introduced. Logging
is limited to VDEV start/restart, so it remains visible in ordinary boot dmesg.

Exact seed `peer-wmi-witness-20261201/exact-source`; rebuild one WMI source
object and relink through managed sccache, unchanged Module.symvers and
remaining closure. Parent module reproduced byte-for-byte, SHA256
`1f04bdb5f44d98b5a866a168f71b435e2bad3c512f8e81e0f6e795e0948afed7`.
Replacement SHA256
`bde6c4352171f31d37671b39f955c2e5106e2dfba98978aa8d215c95e8291b01`.

Run `run-peer-wmi-contrast.sh CONTROL_6G LOG_6G LOG_5G PREDECESSOR OUTPUT
--boot-log`. This mode captures boot records without repeating the already
established association test. It verifies the same-boot initial and final
snapshots against the native manifest and supervisor's identity witness,
requires both radios' start records, correlates responses by device/pdev/vdev,
rejects ambiguous/incomplete histories, and preserves unexpected geometry and
nonzero firmware status as evidence. Each transition remains independently
supervised; the original six GHz image is restored. The optional external
tracefs observer is not used in this mode. Boot logs are sealed on Asus.
