# Wave7 native cold-boot diagnostic

This is an isolated RAM-only diagnostic for wireless-redox #404 and
the #355 concrete module owner. It does not qualify production runtime
recovery or provide a substitute for #354's physical retirement fence.

Append native-wireless-coldboot.config to acer-wave7.config and resolve
with the actual OpenWrt Kconfig. Select one physical RF path. The profile
is acer_wave7_native_coldboot and the package is
kmod-wireless-redox-ath12k-coldboot. It shares the production driver
source, dependencies, firmware pins, userspace, and startup frontend,
but the concrete native Kbuild receives WIRELESS_REDOX_COLD_BOOT=1 and
must emit wireless_ath12k_coldboot_native.ko. Use an exact coordinated
diagnostic source revision on this separate branch; do not repin the
production branch to an unpublished or diagnostic-only driver.

The diagnostic requires a different kernel ABI: MODULE_UNLOAD,
WATCHDOG/QCOM_WDT, MAGIC_SYSRQ, KEXEC/KEXEC_FILE, CRASH_DUMP, and
OF_DYNAMIC/OF_OVERLAY, KEXEC_CORE and DEBUG_FS disabled; PANIC_TIMEOUT=0; IKCONFIG and
IKCONFIG_PROC enabled. All actual kernel modules must be rebuilt and
qualified for this exact configuration. Do not copy production modules
with their incompatible vermagic. A kernel config without Linux watchdog
support is not proof that the hardware watchdog was disarmed.

The image recipe emits only the diagnostic initramfs FIT. There is no
NAND sysupgrade image, kernel install target, or supported upgrade ID.
The diagnostic marker is exactly:
`wireless_ath12k_coldboot_native separate` followed by one newline.
The diagnostic DT selects root=/dev/ram0, rdinit=/init, panic=0,
wave7.coldboot=1 and ubi.no_autoattach=1, with the immutable chosen
boolean wireless-redox,coldboot-diagnostic. The ordinary autonomous radio
probe and hard recovery timer are not armed; a mismatched diagnostic
marker/boot mode is held before procd. The independent stock/production
image policy continues to reject this module and marker.

Only the supervised #404 harness may start the diagnostic, after an
independent complete cold-power-loss and rollback admission. It uses
the existing wave7_native_radio_start function and actual physical
preflight. The diagnostic additionally checks the effective boot mode,
the ready receipt, live panic timeout and absence of Linux watchdog
devices/hard recovery timer; verifies all visible sysfs mounts and
superblocks are read-only, with no debugfs or tracefs. The diagnostic
package overrides OpenWrt's default panic timeout with a late sysctl
configuration. The enabled S99 firstboot service waits for the wired LAN
and configured management bridge, verifies the unexposed radio state,
reasserts panic=0 and remounts sysfs read-only. It does not reserve an
attempt or start the module. An unsuccessful seal leaves the independent
admission check closed. Stock and ordinary production keep their existing
recovery policy. Admission atomically reserves
/tmp/wave7-coldboot-attempt before the one insertion. Any exposed or
uncertain attempt consumes that boot's reservation. Do not retry,
unbind, unload, restart remoteproc, or reboot into another kernel.
Module/driver lifetime, devres, IRQ/work, remoteproc and DMA retention
are enforced by #355; the complete external reset contract is #403.
A normal warm reboot is not a qualified reset.

## Original userspace AP lifecycle

For the first single-link encrypted AP, use the normal netifd wireless
handler and retained wpad, with exactly one enabled AP device and BSS.
Do not use `wifi up` (it runs down, reload, then up); write the explicit
RAM-only UCI configuration before one `wifi reload`. Do not issue a
second reload, down, reconf or retry after exposure.

The ordinary wifi-scripts owner now recognizes the existing diagnostic
DT property. Empty or disabled device configuration does not consume an
attempt. Before running the first actual wireless setup handler it
atomically reserves `/tmp/wave7-coldboot-ap-attempt`; a subsequent setup,
including after netifd process restart or on another radio, is refused.
A setup callback without up, explicit failure notification, handler
timeout, process loss, stop/deletion or changed configuration retains
the original handler configuration and process/virtual-interface
identities. The `held` status is not up, reports the first reason and
cannot publish a late up notification. A timed-out setup script is
not cancelled as a substitute for completion. Netifd does not run
its normal teardown/retry or its startup `wifi_reset` after the
reservation; global MLD updates and subsequent up/down/retry/reconf
requests are refused rather than silently reporting success. Production
boots without the diagnostic DT property retain the original behavior.

This policy limits the original userspace owner only. In particular,
ordinary hostapd error handling can issue STOP_AP or DEL_INTERFACE
itself, and a process exit may close a management socket. The coldboot
kernel must independently retain every uncertain physical owner; no
userspace state or `/tmp` marker proves DMA quiescence. Do not restart
netifd or hostapd as a recovery method. Use the independent #404 cold
reset and full stock/NAND restoration. The subsequent live encrypted
proof still requires an actual AP owner, approved RF channel, SAE/PMF
peer association and measured traffic; a netifd up notification is
not acceptance.

Offline verification runs the packaged ucode modules on the actual
retained ARM64 ucode, libubox timer and ubus implementations, under
QEMU and an isolated user/network/mount/PID namespace:

```sh
scripts/wave7/host/tests/coldboot-ap-retention.sh "$VERIFIED_RAM_ROOT" "$OUT"
```

The test uses mocked netifd process/link callbacks and actual isolated
ubusd/ubus service requests. It exercises normal startup/teardown/retry
against the original unmodified package, retained success/failure,
explicit failure followed by a late up, the real 30-second timeout,
process loss, stop, deletion, config change, empty/disabled radios,
second-radio and same-boot restarted-process refusal, and real UBus
mutation denial. The actual original firmware image remains read-only.

Host verification uses verify-wave7-coldboot-fit.sh against the actual
emitted FIT, flat RAM kernel, linked ELF, exact selected DTB, resolved
OpenWrt config, actual built RAM kernel config, staged root and kernel
source. It verifies the immutable image policy, exact RF firmware,
FIT bytes and boot mode, all linked initramfs entries against that root,
and exact embedded IKCONFIG. The runtime /proc/config.gz must match
the actual built RAM config, not the pre-initramfs normal ABI config.
#272 separately attests signed package identities and linked-module
closure, and #404 pins exact image/kernel/module/firmware and cold-reset
evidence. Neither the structural fixture nor a successful image build
establishes physical operation.
