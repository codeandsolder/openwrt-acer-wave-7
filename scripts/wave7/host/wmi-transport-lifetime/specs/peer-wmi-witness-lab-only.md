# Lab-only peer/WMI witness

This instrumentation changes no firmware command or radio policy. It captures
peer-association parameters and confirmation identity, VDEV channel command
parameters, and raw management completion metadata. Rate maps describe the
encoder inputs; the link field is meaningful for MLO peers only. The raw ACK
RSSI and PPDU fields are preserved without interpreting firmware units.

The association observer starts after AP boot; absence of a VDEV command in
this window is not proof of missing firmware setup. Initial VDEV start needs
a separate boot-window capture. A peer confirmation is matched only when one
pending command has its exact radio, VDEV and peer identity. A firmware
completion is matched to the live descriptor generation and checked against
the driver terminal result. Ambiguous peer confirmations are retained.

Exact seeded parent source: `reo-hash-20261130/aql-source`. Managed sccache
rebuild covered mac.o, wmi.o and mgmt_trace.o, relinked ath12k.ko, retained
identical Module.symvers and all other objects/modules. Parent strip policy
reproduces SHA256 `0305f554c045bdb7df6caf0fd8e978744bc719617d4966b7caeb6c0bf9313d30`;
replacement SHA256 `1f04bdb5f44d98b5a866a168f71b435e2bad3c512f8e81e0f6e795e0948afed7`.
The patch is not applied to production builds. Preserve the exact FIT and
radio firmware per profile; RF transitions must have identical module closure.

For initial VDEV start, `trial-native-image.sh --run-native CANDIDATE
PARENT PREDECESSOR --boot-wmi-trace` arms a private tracefs instance
with `ath12k_mgmt:ath12k_wmi_vdev_channel:mod:ath12k` before modprobe.
Linux 6.18 caches this module selector until registration. The option
uses the existing 35-second delayed autoprobe window and mounts the
same tracefs normally mounted by the watchdog. It verifies the boot,
revision, builder and exact module hash, checks for pre-probe races,
and records the original command and complete trace-loss statistics.
No initial VDEV command is inferred from a late or incomplete capture.
The optional diagnostic never waives normal boot acceptance.
