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
