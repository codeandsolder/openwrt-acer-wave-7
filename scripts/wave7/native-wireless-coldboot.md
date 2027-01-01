# Wave7 native cold-boot diagnostic

This is an isolated RAM-only diagnostic for wireless-redox #404 and
the #355 concrete module owner. It does not qualify production runtime
recovery or provide a substitute for #354's physical retirement fence.

Use the managed compiler configuration from
[the native production build](native-wireless-production.md) with
`native-wireless-coldboot.config` in place of its production fragment.
Select one physical RF path and resolve the OpenWrt Kconfig. The profile
is acer_wave7_native_coldboot and the package is
kmod-wireless-redox-ath12k-coldboot. It shares the production driver
source, dependencies, firmware pins, userspace, and startup frontend,
but the concrete native Kbuild receives WIRELESS_REDOX_COLD_BOOT=1 and
must emit wireless_ath12k_coldboot_native.ko. For a supervised off-air
recovery trial, explicitly select `CONFIG_WAVE7_COLD_BOOT_LIVE_UMAC_TEST=y`.
Record the resolved configuration and the exact module identity for each
trial. The one-shot test is disabled by default.

The diagnostic requires a different kernel ABI: MODULE_UNLOAD,
WATCHDOG/QCOM_WDT, MAGIC_SYSRQ, KEXEC/KEXEC_FILE, CRASH_DUMP,
OF_DYNAMIC/OF_OVERLAY, KEXEC_CORE, DEBUG_FS, and REMOTEPROC_CDEV are disabled.
PANIC_TIMEOUT is zero, and IKCONFIG and IKCONFIG_PROC are enabled. The built-in Q6 MPD
driver publishes the Wi-Fi root and UserPDs with recovery disabled and
lifecycle controls read-only. It omits its platform bind and unbind
attributes. All actual kernel modules must be rebuilt and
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

Starting the diagnostic requires the supervised #404 admission,
including independent evidence of complete cold power loss and a verified
stock return path. The lab harness and the optional integrated AP operator
command use the same `wave7_native_radio_start` function and physical
preflight. The diagnostic checks the effective boot mode,
the ready receipt, live panic timeout and absence of Linux watchdog
devices/hard recovery timer; verifies all visible sysfs mounts and
superblocks are read-only, with no debugfs or tracefs. The diagnostic
package overrides OpenWrt's default panic timeout with a late sysctl
configuration. The enabled S99 firstboot service waits for the wired LAN
and configured management bridge, verifies the unexposed radio state,
checks the three original remoteproc control surfaces, reasserts panic=0
and remounts sysfs read-only. It does not reserve an
attempt or start the module. An unsuccessful seal leaves the independent
admission check closed. Stock and ordinary production keep their existing
recovery policy. Admission atomically reserves
/tmp/wave7-coldboot-attempt before the one insertion. Any exposed or
uncertain attempt consumes that boot's reservation. Do not retry,
unbind, unload, restart remoteproc, or reboot into another kernel.
Module/driver lifetime, devres, IRQ/work, remoteproc and DMA retention
are enforced by #355; the complete external reset contract is #403.
A normal warm reboot is not a qualified reset.

## Local driver checkpoints

Use a private OpenWrt worktree and a separate output directory for each
checkpoint. Record the exact OpenWrt and wireless-redox revisions. Leave the
archived build directory and its locks with the existing lab workflow.

With OpenWrt host `zstd`, `mkhash`, `cargo` and `rustc` prepared, seed the
OpenWrt host package Cargo cache with the locked DFS crate archives and their
sparse index entries. Set the following in the scratch
`staging_dir/hostpkg/cargo/config.toml` so Cargo uses those cache entries.

```toml
[net]
offline = true
```

The archive helper uses the local driver commit and cached dependencies. If
the Rust compiler is outside the staged host tools, set `RUSTC` to its absolute
path.

```sh
scripts/wave7/host/archive-wireless-redox-checkpoint.sh \
    "$DRIVER_WORKTREE" "$DRIVER_REVISION" "$PACKAGE_VERSION" "$NEW_ARCHIVE_DIR"
```

For a local-only revision, commit the version, revision and both archive
digests from `archives.sha256` to `package/kernel/wireless-redox/source.mk`
in the scratch worktree. Populate its `dl/` with those exact archives.
Keep the publication reference absent for a local pin. The release gate
requires an independently published source reference and artifact qualification.

Resolve the coldboot profile using the fragments described above. Keep
`CONFIG_WAVE7_COLD_BOOT_LIVE_UMAC_TEST` disabled for the ordinary checkpoint.
Select one RF path, keep `wifi-scripts` and `wpad-basic-mbedtls`, and check the
resolved config before compiling. Run these steps from the scratch worktree
with the configured toolchain and pinned public source archives available.

```sh
REVISION=$(scripts/getver.sh)
SOURCE_DATE_EPOCH=$(git log -1 --format=%ct)
export REVISION SOURCE_DATE_EPOCH
make defconfig
make -j"$JOBS" toolchain/install
make -C target/linux/qualcommbe TOPDIR="$PWD" TARGET_BUILD=1 PATCH='patch --fuzz=0' -j"$JOBS" V=s compile
```

When reusing an already installed, version-matched host tool cache with an
external cross compiler, `make -C toolchain/wrapper TOPDIR="$PWD" compile`
can install the scratch wrappers. Check the actual host tools and compiler
versions before that step. Keep host cache copies, download inputs, and fresh
target objects in the scratch worktree.

If the managed worker fails to link host Rust proc macros because its compiler
closure is incomplete, record that failure. For exploratory results, the
previous lab kernel build used `KERNEL_RUSTC="$PWD/staging_dir/host/bin/rustc"`
on the kernel `compile` command, while using the configured managed C compiler.
Keep the managed compiler configuration for the external module build. Record
the actual kernel and module compiler commands with the result.

Create a fresh, disposable APK test key in the private checkpoint directory
outside the worktree and keep only its public counterpart at `public-key.pem`
in the worktree. OpenWrt uses this key to sign the test APKs and their local
index. Keep the approved vendor firmware and any private lab inputs outside
the worktree during managed compilation.

```sh
(
    set -C
    umask 077
    openssl ecparam -name prime256v1 -genkey -noout > "$TEST_APK_KEY"
)
umask 022
openssl pkey -in "$TEST_APK_KEY" -pubout -out public-key.pem
make -j"$JOBS" V=s BUILD_KEY_APK_SEC="$TEST_APK_KEY" package/compile
```

An external compiler may need OpenWrt's generated wrappers for Meson compiler
probes. If Meson cannot find `stdc-predef.h` when it runs the external GCC with
no include flags, prepend the generated wrapper directory. The wrapper supplies
the target sysroot includes. Keep an explicit managed cross compiler for Kbuild
so its kernel headers retain precedence over userspace headers. Use the same
managed compiler client configured in the scratch `.config`.

```sh
wrapper_bin="$PWD/staging_dir/toolchain-aarch64-openwrt-linux-musl/bin"
cross_bin=${ARM64_CROSS_PREFIX%/*}
make -j"$JOBS" V=s BUILD_KEY_APK_SEC="$TEST_APK_KEY" \
    KERNEL_CC="$SCCACHE_CLIENT ${ARM64_CROSS_PREFIX}gcc" \
    TOOLCHAIN_BIN_DIRS="$wrapper_bin ${cross_bin%/*}/usr/bin $cross_bin" package/compile
```

If the host CMake probe invokes the managed client twice, use the staged
managed host wrappers directly for the CMake host compiler. Check that the
staged `gcc` and `g++` resolve to the lab's managed wrappers before applying
these overrides. Keep the target wrapper and Kbuild compiler selections from
the previous command when they are also needed.

```sh
make -j"$JOBS" V=s BUILD_KEY_APK_SEC="$TEST_APK_KEY" \
    CMAKE_HOST_C_COMPILER="$PWD/staging_dir/host/bin/gcc" \
    CMAKE_HOST_CXX_COMPILER="$PWD/staging_dir/host/bin/g++" package/compile
```

If the worker's host linker closure also blocks Cargo build scripts, an
exploratory run can compile the affected Rust packages with the local compiler
after `package/libs/toolchain/compile` has installed the runtime dependencies.
Keep the managed compiler for the driver. Record the actual commands used for
the Rust packages and rerun `package/compile` after the scoped retries.

```sh
for package in libs/libstd-rust utils/wireless-dfs-store; do
    make -C "package/$package" TOPDIR="$PWD" -j"$JOBS" V=s \
        BUILD_KEY_APK_SEC="$TEST_APK_KEY" RUST_CACHE_WRAPPER= compile
done
```

Preserve the normal kernel config and `Module.symvers`, the linked module and
the `.module.o.cmd` witness. The package checks the linked module identity,
the actual Rust configuration options and the frame sizes. Keep the actual
qcom-ppe provider APK with that kernel and module.
After all managed builds finish, stage manifest-verified firmware in a
separate root using `stage-firmware.sh`. Pass that root and the raw local
cross prefix ending in `aarch64-openwrt-linux-musl-` into the offline assembler.

The assembler installs the signed test packages, temporarily stages firmware
and emits the RAM FIT in an isolated network namespace with managed compiler
sockets hidden. Keep the ordinary kernel ABI and the driver's prepared Kbuild
directory in place before assembly. The assembler saves both across target
preparation and writes the actual built RAM config at
`vmlinux-initramfs.config` alongside the RAM kernel.
It creates the temporary firmware overlay with the same parent permissions
as an independent root rebuild. Run it in a user namespace with root mapped
to your login and the package owners mapped to your assigned subordinate IDs.
Substitute the starts of your allocated 65,536-ID ranges from `/etc/subuid`
and `/etc/subgid`.
When inspecting root ownership, use the same mapping.

```sh
unshare --map-root-user --map-users="1:$SUBUID_START:65536" \
    --map-groups="1:$SUBGID_START:65536" -- \
    scripts/wave7/host/assemble-coldboot-test-fit.sh \
    "$PWD" "$VERIFIED_FIRMWARE_ROOT" "$TEST_APK_KEY" "$ARM64_CROSS_PREFIX" "$JOBS"
```

Keep the assembled tree on the host. For another managed driver build, start
from a worktree that has only compile inputs. Preserve the
FIT, flat kernel, linked ELF, exact DTB, built RAM config, staged root and APKs
for the checks below. Run the existing FIT layout and stock environment
checks before seeking independent physical admission for the new checksum.

## Integrated AP diagnostic profile

The integrated AP checkpoint uses `native-wireless-coldboot-ap.config`,
`acer_wave7_native_coldboot_ap` and `kmod-wireless-redox-ath12k-coldboot-ap`.
It retains the original cold-boot module identity and has a distinct
RAM FIT and APK. The QCN6432 selector defaults to 5 GHz and can select
6 GHz for discovery. The AP role is on the integrated IPQ5332, on the
single 2.4 GHz 20 MHz channel in the independently qualified RF record.

Set `CONFIG_WAVE7_COLD_BOOT_AP_RF_SHA256` to the chosen RF record’s
lowercase SHA-256 before `make defconfig`. AP package compilation requires
that pin, the AP Rust configuration and its matching C define, and the same
`wave7_rf_sha256` value in the linked module. A missing value stops the build.
The profile excludes live UMAC recovery, the live UMAC test, powered modes
and the composition check. The ordinary cold-boot image requires no AP
configuration, metadata, helper or RF file.

Keep the verified 76-byte `ath12k/IPQ5332/hw1.0/wave7-rf-v1.bin` outside the
compiler worktree. Add it to the private verified firmware root for this
checkpoint, retaining the regular firmware for the selected discovery band.
The filename is shared by W7RF versions 1 and 2. The stock-comparison version
2 admits HT20 or HE20, channel 1 at 2412 MHz and country PL. Then use the
explicit AP assembly and verification modes.

```sh
scripts/wave7/stage-firmware.sh verify-ap-root "$VERIFIED_FIRMWARE_ROOT" .config
unshare --map-root-user --map-users="1:$SUBUID_START:65536" \
    --map-groups="1:$SUBGID_START:65536" -- \
    scripts/wave7/host/assemble-coldboot-test-fit.sh \
    "$PWD" "$VERIFIED_FIRMWARE_ROOT" "$TEST_APK_KEY" "$ARM64_CROSS_PREFIX" "$JOBS" wave7-ap
scripts/wave7/host/verify-wave7-coldboot-fit.sh \
    "$FIT" "$RAM_BINARY" "$RAM_DEBUG" "$RAM_DTB" .config "$BUILT_RAM_CONFIG" \
    "$STAGED_ROOT" "$KERNEL_SOURCE" "$AP_MODULE_BUILD_DIRECTORY"
```

The AP FIT verifier checks the staged firmware and kernel archive, links the
Rust and C command records to the staged module by build ID, and checks its
configuration, firmware digest and package-owned startup files. An off-board
fixture can use a deliberately invalid 76-byte record with a matching test
pin to exercise the APK and FIT checks. Label the complete fixture
nondeployable. The runtime policy must reject that record before requesting
a regulatory change. The package verifier also rejects it when it replays
the RF inputs.

During supervised module startup, the immutable AP package requests the
record's country once through `iw reg set`, after both native wiphys are
ready. The worker waits for the integrated hardware's self-managed country,
AP capability and one available 20 MHz channel. It makes no wireless
interface or AP request. A startup failure consumes the reserved cold-boot
attempt. The subsequent read-only physical AP preflight checks the live
artifact and channel before any separate UCI configuration.

### Integrated AP IRQ placement

The cold-boot AP package enables placement of the integrated radio's
dedicated TX ring 0 IRQ on CPU1 and RX ring 0 IRQ on CPU2. This takes
work off CPU0, where Ethernet TX completions run on the stock IRQ layout.
To keep the kernel's initial placement, run the following in the current
RAM boot before the supervised module start.

```sh
printf '0\n' > /etc/wave7/native-ap-dp-affinity
```

Only a regular file containing exactly `1` and a newline enables the option.
Removing the file also disables placement. It requires a wireless-redox
driver exposing the exclusive `wireless-redox-dp-ipq5332-tx0` and
`wireless-redox-dp-ipq5332-rx0` actions. The helper resolves the IRQs by
these names. The option only runs after the original integrated 2.4 GHz
wiphy passes the normal cold AP readiness checks. It requires four
online CPUs and the default affinity policy. Existing IRQ affinity or
hints, CPU isolation, custom boot IRQ policy and a configured or active
irqbalance cause it to skip. The two configured and effective affinities
are verified after the writes. If a write or verification fails, the
helper attempts to restore its changes and reports whether it confirmed
the rollback. It leaves conflicting affinity changes to the administrator.

The result is logged with the supervised startup. A skipped or failed
placement leaves AP readiness unchanged. Do not edit affinity concurrently
with that one-shot start. The placement takes effect for the current
kernel only. The companion AP and the other image profiles keep their
existing IRQ policies.

## Qualifying a candidate for physical AP testing

Pin the full wireless-redox commit, package version, published source
archive hash, DFS vendor archive hash and exact source ref in `source.mk`.
The AP package verifier accepts a commit from the declared integration ref
or from `refs/heads/main` when explicitly selected. Record the OpenWrt image
commit, the published OpenWrt host-verifier commit and the observed source
ref heads. Use a clean OpenWrt worktree and unchanged feed revisions.

For `WIRELESS_REDOX_SOURCE_HASH`, measure the downloaded Codeload archive of
the exact published commit. The scratch helper's `git archive` may have the
same tracked files and different compressed bytes. Generate the DFS vendor
archive from the published archive with the staged OpenWrt tools, using the
same package version that will enter `source.mk`.

```sh
scripts/gen-cargo-vendor-tarball.sh archive wireless-dfs-store "$PACKAGE_VERSION" \
    --cached-source "$PUBLISHED_SOURCE_ARCHIVE" --subdir scripts/dfs-store \
    --output "$VENDOR_ARCHIVE"
```

Stage the RF binary alongside the manifest-verified firmware. Follow
`docs/qualification/wave7-rf-profile.md` in wireless-redox for the two
supported inputs. Version 1 uses the measurement record. Version 2 uses
the original Wave7 controller settings, including the stock firmware,
board and calibration digests. It needs a capture from that same unit.
The configured power request does not measure radiated power.
The verifier regenerates the binary and compares it with both the
package pin and the exact file in the linked image. Preserve the resolved OpenWrt config, ordinary
kernel ABI and Kbuild witnesses, actual RAM kernel config, FIT, flat ARM64
kernel, linked debug ELF, DTB, staged root, trust key, signed package index
and signed APK set. Include the `r12` AP-capable hostapd and wpad packages
or the verified successors. Retain the package signatures and replay the
exact installed root against its authenticated inputs.

Run the wireless-redox verifier from a clean checkout. Use the profile JSON
and matching evidence file for the selected version. Pass the original
offline firmware directory to replay the same overlay in the signed root.

```sh
scripts/wave7-coldboot-package.sh --ap "$PROFILE" "$EVIDENCE" \
    --firmware-root "$VERIFIED_FIRMWARE_ROOT" \
    "$OPENWRT" "$KERNEL_SOURCE" "$STAGED_ROOT" "$FIT" "$RAM_DTB" \
    "$BUILT_RAM_CONFIG" "$DRIVER_REVISION" "$HOST_VERIFIER_REVISION" "$RESULT"
```

For HE20, use the matching `wave7-ap-config.uc` from wireless-redox.
It disables spatial reuse and BSS coloring while keeping HE enabled.
The diagnostic wiphy cannot configure the default spatial reuse parameters.

Run `fit-layout` from
`scripts/physical-wireless/wave7-bootenv.sh` against that same FIT and flat
kernel. Record the compressed load range, decompressed kernel and workspace
ranges, and the stock environment and rollback plan for the candidate FIT
digest. Follow the independent cold-reset and boot admission before a
physical test. The result remains a RAM-only diagnostic. The native
production device still needs the separate production driver and package
qualification.

## Original userspace AP lifecycle

For the first single-link encrypted AP, use the normal netifd wireless
handler and retained wpad, with exactly one enabled AP device and BSS.
Do not use `wifi up` (it runs down, reload, then up); write the explicit
RAM-only UCI configuration before one `wifi reload`. Do not issue a
second reload, down, reconf or retry after exposure.

When both the diagnostic DT property and the AP package firmware manifest
are present, Wi-Fi discovery generates disabled default BSS sections.
Provisioned SSIDs and keys, including U-Boot wireless defaults, do not
enable a BSS on this profile. An existing explicit UCI configuration is
preserved. The offline replay uses the signed ARM64 ucode and UCI
executables with synthetic board defaults and checks both profile markers
independently.

```sh
scripts/wave7/host/tests/coldboot-ap-wifi-defaults.sh "$VERIFIED_RAM_ROOT" "$OUT"
```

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

### Start the packaged integrated AP over wired management

Use a verified integrated AP RAM FIT with its original signed modules and
pinned, board-specific RF profile. Before a start, complete the same external
cold-reset and rollback admission as above. Independently confirm that both
radio power domains and DDR lost power, with sufficient discharge and no
backfeed, and that your stock recovery path is available. A new boot ID
identifies the running image session. It supplies no physical reset evidence.

This command is installed only with the integrated AP package and is never
called at boot. Run it as root from an authenticated wired management
session. Finish any wired LAN or uplink configuration first. The command
expects an empty wireless configuration, no service-supplied Wi-Fi settings,
and no previous radio or AP attempt. It refuses to overwrite a configured
wireless package.

```sh
wave7-native-ap status
```

Look for `state=awaiting-operator-confirmed-cold-cycle` and record `boot_id`.
This status means the local boot and configuration checks allow a request.
It does not certify the physical operation. After independently confirming
the cold cycle for this boot, from the wired administration host run:

```sh
ssh -T root@192.168.76.1 'wave7-native-ap start --cold-cycle-confirmed BOOT_ID' < "$AP_INPUT"
```

Replace `BOOT_ID` with the observed value. `AP_INPUT` is a private stdin
source on the administration host. Supply a JSON object with two string keys
`ssid` and `key`. The SSID must contain 1–32 printable ASCII bytes and the SAE
passphrase 8–63 printable ASCII bytes, excluding `|`, which hostapd uses as a
password-file delimiter. Keep the passphrase out of shell arguments, command
history and backups. The command accepts no country, channel, power, radio or
encryption overrides. It takes the 2.4 GHz channel and HT20 or HE20 mode from
the image's pinned RF record. The AP requires WPA3 SAE, CCMP and PMF and uses
the existing `lan` bridge through netifd.

The AP command parses and verifies private UCI before attempting the module.
After the actual integrated PHY and self-managed country/channel are ready,
it publishes one configuration in the RAM root and requests one normal
`wifi reload`. The passphrase lives in a root-only SAE file in RAM, with
only the file path in UCI. Power loss clears the runtime configuration.
Invalid input leaves both hardware and netifd attempts available. If either
attempt is reserved or a launch result is uncertain, keep the boot held.
Use `status` for the integrated PHY, admitted live frequency, BSS state and
LAN bridge forwarding. Client association and traffic need separate checks.
The command has no stop, restart, power or recovery operation. An OS reboot,
poweroff request, or radio shutdown does not establish a safe cold reset.

The offline fixture uses the signed ARM64 ucode, UCI and jsonfilter with
synthetic kernel and service observations. It tests denial before the
one-shot, private configuration, a successful single reload, and the
retained failure branch.

```sh
scripts/wave7/host/tests/coldboot-ap-operator.sh "$VERIFIED_RAM_ROOT" "$OUT"
```

### Observe LAN and routing during the admitted AP trial

Keep one wired management port connected to `br-lan`. On a fresh Wave7
root, `lan`, `lan1`, `lan2`, and `game` are all LAN ports, and the
default management address is `192.168.76.1/24`. Use the explicit BSS
configuration with `option network 'lan'`. Set any independent uplink
configuration before AP exposure. For an ordinary DHCP uplink, assign one
dedicated Ethernet port to the `wan` interface and remove that port from
the `br-lan` port list. The default firewall already forwards LAN to WAN
with IPv4 masquerading.

From the wired management session, set `AP_IFACE` to the interface name
used in the admitted BSS configuration. After the single `wifi reload`, check LAN and
bridge membership, the forwarding state, and the active AP.

```sh
ubus call network.interface.lan status | jsonfilter -e '@.up' -e '@.l3_device'
readlink "/sys/class/net/$AP_IFACE/master"
cat "/sys/class/net/br-lan/brif/$AP_IFACE/state"
ubus call "hostapd.$AP_IFACE" get_status | jsonfilter -e '@.status' -e '@.freq'
```

Expect LAN up on `br-lan`, the AP interface's master to resolve to
`br-lan`, bridge port state `3` (forwarding), and hostapd `ENABLED` with
the admitted frequency. For datapath evidence, have one qualified station
join, obtain a lease on the LAN subnet and exchange traffic with an
independent wired LAN peer. If a distinct WAN is configured, also record
its active gateway and exchange traffic with a controlled off-subnet
endpoint. Capture those observations separately from bridge state.

Offline verification runs the packaged ucode modules on the actual
retained ARM64 ucode, libubox timer and ubus implementations, under
QEMU and an isolated user/network/mount/PID namespace:

```sh
scripts/wave7/host/tests/coldboot-ap-retention.sh "$VERIFIED_RAM_ROOT" "$OUT"
```

The test uses mocked netifd process/link callbacks and actual isolated
ubusd/ubus service requests. It compares normal startup, teardown and
retry to the pre-diagnostic wifi-scripts at OpenWrt commit `0742d38ae2`.
It also exercises retained success/failure,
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
