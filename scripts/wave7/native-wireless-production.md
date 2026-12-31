# Wave7 physical native wireless image

The opt-in `acer_wave7_native` image uses the same board DTS, boot modes and
vendor firmware manifest as the normal `acer_wave7` image. It selects the
physical `kmod-wireless-redox-ath12k` package, not the management-only
qualification APK. The production package uses the actual ARM64 Kbuild
composite `kernel/production/ath12k/wireless_ath12k_native.ko`, native Rust
nl80211, and QRTR SMD/MHI transports, without the legacy wireless family.
CMAC is an explicit module package dependency: the crypto helper dynamically
requests cmac(aes), while CCM, GCM, AES, ARC4 and CRC32 are built into the
pinned Wave7 kernel. These provider prerequisites are checked before Kbuild.
The original `kmod-qcom-ppe` package is a direct dependency, not just a
board default: the native direct-switch owner imports its GPL EDMA provider
API from the modular Ethernet driver. The five Rust objects and final
unstripped linked composite must satisfy the 2048-byte stack limit before
package stripping.
The initial physical layout is two separate wiphys, not an MLO group.

Build in a dedicated tree using the existing managed compiler client:

```sh
cat scripts/wave7/acer-wave7.config scripts/wave7/native-wireless-production.config > .config
printf '%s\n' CONFIG_EXTERNAL_SCCACHE=y \
    'CONFIG_EXTERNAL_SCCACHE_COMMAND="/usr/local/libexec/sccache-client"' >> .config
make defconfig
scripts/wave7/host/verify-native-wireless-profile.sh "$SCRATCH"
```

The stock, diagnostic and production selections are distinct. The package
metadata conflicts with cfg80211/mac80211 and the qualification APK;
simultaneous diagnostic/physical package builds are rejected. Multi-profile
production builds are not supported because the radio stacks cannot coexist
in the same kernel configuration. The production profile is not enabled by
default for multi-profile builds. The image profile is distinct from the
physical board ABI: both profiles use sysupgrade-acer_wave7 and exactly
one supported device acer,wave7. The actual Wave7 upgrader and vendor
OTA packer require that archive identity.

Use the version-matched OpenWrt Rust toolchain, the real target kernel and
its complete Module.symvers, and the managed compiler configuration. Follow
the normal toolchain/kernel/package/image build sequence described in
[native-wireless-qualification.md](native-wireless-qualification.md).
Do not repurpose the diagnostic module or synthesize the policy marker.
The production package installs the marker only after building the actual
module. Both NAND and RAM FIT pipelines validate the assembled image root
before producing an image. The existing immutable-marker preinit gate owns
the single explicit module insertion and subsequent hardware readiness.

## Release gate

Before the production profile can be published, repin the source commit
and SHA-256 archive hash to a validated concrete module from wireless-redox
#355, not a work-in-progress branch. After the ordinary image build,
run the actual package clean/compile targets twice:

```sh
scripts/wave7/host/rebuild-package.sh build "$PWD" \
    "$PWD/package/kernel/wireless-redox" "$PRODUCTION_APK" "$REBUILD_RECEIPT" 8
```

The receipt directory must be new and outside the checkout. The helper
preserves the image-build APK, requires clean to remove the package output
each time, and verifies both rebuilt APKs against it. Retain all four
command logs, the source-input digests and the three APKs. Pass the receipt
directory, not an arbitrary second APK path, to the wireless-redox gate.
The gate revalidates the receipt, source revision and digests, and checks
the actual image-installed APK signature. Receipts document execution;
their log authorship is not cryptographically attested.

Validate the exact APK, kernel ABI, emitted NAND sysupgrade and RAM FIT images,
firmware manifest, full
module closure and actual userspace APKs using the wireless-redox #272
`scripts/target-kbuild-qualification.sh wave7-production-package` gate.
That gate extracts the actual NAND tar, verifies its board metadata,
FIT CRC32/SHA1, exact normal-build kernel binary and DTB, pinned NAND
boot arguments and SquashFS root revision. A staged root cannot substitute
for the emitted image. The real extracted root is used for the APK,
module-closure, firmware and userspace checks. The RAM FIT must match
the independently linked `vmlinux-initramfs` and its own DTB, with
exact 64-KiB zero padding. The verifier derives the compressed archive
from the actual `vmlinux-initramfs.debug` symbol boundaries, checks the
debug ELF's stripped flat binary equals the emitted payload, and parses
the kernel newc archive without extracting special nodes. All ordinary
files, modes, symlinks, directory membership and root ownership must
match the attested NAND filesystem; the only additional entries are the
actual generic init script and kernel initramfs device-node manifest.
Keep both Kbuild outputs and their ELF witness until acceptance completes.
Separate physical RAM and NAND boot qualification is still required.


The profile/Kconfig and structural image-policy tests are not evidence of
a real module build, firmware boot, or RF qualification. Do not deploy
until the physical recovery/DMA-fence and module owners have qualified
the required prerequisites.

## Common artifact verification

The independently published [image attestation tools](image-attestation.md)
are now on OpenWrt main, with the canonical stock upgrade identity.
Use the same tools for the native profile. The production gate additionally
checks native module identity, exclusive ownership and the calibrated RF
path. Do not treat historical RAM symbol fixtures as release witnesses.

The actual package-metadata/Kconfig merge retains built-in CCM/GCM and
related crypto providers, with modular CMAC. The native kernel ABI must
be derived from the final configuration; the previous diagnostic ABI
cannot substitute for it.

## Physical RF selection

The QCN6432 front end has two distinct hardware selections, not two
simultaneously usable RF bands. Native Kconfig explicitly selects
WAVE7_NATIVE_RF_5GHZ (default, board ID 0x53) or
WAVE7_NATIVE_RF_6GHZ (board ID 0x91). Both native NAND and RAM DTBs
drive GPIO49/50 to the corresponding verified RF switch state. The
original stock image retains its original 5 GHz DTB and pins.
Channel width is still userspace policy.

For the currently deployed 6 GHz lab RF path, replace the 5 GHz
selection in the production fragment before resolving Kconfig.
After make defconfig, stage the verified base vendor tree:

    scripts/wave7/stage-firmware.sh selected-band .config
    # 5 GHz:
    scripts/wave7/stage-firmware.sh stage "$VENDOR_ATH12K"
    # 6 GHz, after resolving that choice:
    scripts/wave7/stage-firmware.sh stage "$VENDOR_ATH12K" "$SIX_GHZ_DONOR"

The donor root must contain exactly QCN6432/hw1.0/board.bin and
QCN6432/hw1.0/caldata_1.bin. Use the already verified board-specific
pair from the retained 20261128-band-6g160 image; extract only those
paths in private scratch and use the extracted ath12k directory.
The base source is the original 45-file WBE1.4-01734 vendor tree.
Both selections stage exactly 46 files, including QDSS. The existing
RF trial tools use the same base and 6 GHz override pins. Both image
recipes verify the resolved choice and complete firmware closure.

The production APK contains both complete pinned manifests, independently
of band. The startup owner selects the immutable manifest according to
the live DT board ID, rejects higher-priority firmware loader paths and
nonregular entries, and hashes the live /lib/firmware/ath12k tree
immediately before modprobe. This prevents a stale NAND overlay from
substituting calibration or executable firmware. The artifact gate
checks the manifests against the APK and image, the resolved band and
the actual emitted DTB pair. For the initial separate-wiphy driver, use the independently published
[offline configuration converter](separate-wiphy-config.md) on the
actual stock grouped configuration. The existing stock secondary-AP
role and persistent overlay policy require explicit adaptation in the
physical qualification workflow; they cannot qualify two independent APs
by expecting ap-mld0.

### RF integration receipt — 2026-12-08

The restored stock image (boot a0a58c7e-3367-47f1-b2ce-6817babc4ff1)
is Linux 6.18.64 r0+39019-fd9d5b09c1-ap-dhcp-guard8. It runs board ID
0x91, channel 5 / 160 MHz (center 6025 MHz), and the 2.4 GHz link.
Both immutable and live firmware trees match all 46 hashes under the
6 GHz manifest. The new firmware guard passed on the actual device's
BusyBox/sysfs, with no custom or higher-priority firmware path.
Read-only leases were released, with no configuration changes.

All six DTBs (original NAND/RAM and native 5/6 GHz pairs) compiled
with the actual prepared OpenWrt ARM64 CPP and Linux 6.18.64 DT
compiler. Native DT property inventory matched the existing exact RF
transition contract, including bootargs and reserved memory. Both
resolved native band selections staged actual private firmware and
passed the actual image recipe, rejected cross-band selection, and
generated exact immutable manifests through the real package install
recipe (not a built APK). Wrong donor, corrupt donor and symlink
rejections preserved the valid overlay. The existing 25-case RF
transition matrix, supervisor contrast regression, upgrade identity,
boot policy and ten real Kconfig scenarios passed. No native driver
build or physical RF operation is claimed.

## Signed regulatory database

The original upstream signed regulatory database, detached signature,
native-only kernel verification selector and real package/rebuild
regressions are published independently on OpenWrt main. See
[signed-regulatory-database.md](signed-regulatory-database.md).
The native package explicitly selects the verification provider, depends
on wireless-regdb and tracks its kernel-preflight helper as a build
input. Both the actual kernel exports and the module imports must
resolve. The production acceptance checks the exact released pair
against the target anchors and installed image files.

The actual ARM64 native-configured kernel and the signed-regdb test
composite linked successfully on 2026-12-08; stock-profile package
installation and all fourteen signed-data/rebuild negatives also pass.
See wireless-redox #272 for detailed hashes and receipts. These are
independent prerequisites, not evidence of physical production startup.

## Boot payload

The [common RF staging and native boot payload contract](native-boot-payload.md)
is published on OpenWrt main. It validates the current module and
regulatory payload before normal service autoload, then verifies
physical offline ownership and RF firmware before one-shot insertion.
The production profile uses the common image guard; the wireless
qualification gate also calls it rather than maintaining a second
boot-owner list. No automatic overlay/config migration occurs.

## Persistent DFS journal package

The physical native package selects wireless-dfs-store, using the
same source revision in package/kernel/wireless-redox/source.mk.
The current pin is published #376 (78c26792); the concrete physical
module is still pending. When repinning, update the source archive
hash and generate the matching vendored archive through the existing
OpenWrt gen-cargo-vendor-tarball.sh archive wireless-dfs-store command
using the exact source archive. Cargo builds locked and offline via
the common Rust package infrastructure. The single executable links
Rust std statically and uses the ordinary target musl ABI.

The procd service is enabled with the native image and starts only
when /dev/wireless-redox-dfs is present, including its later misc
add event, and the actual writable NAND overlay is mounted. It
explicitly uses /overlay/persistent/wireless-redox-dfs rather than
the generic daemon's default /etc path. The native profile selects
BusyBox stat with custom format support to check directory ownership
and filesystem identity. The parent is created privately and synced
before the Rust store creates and fsyncs its journal directory.
The RAM FIT deliberately has no durable storage service, so it
cannot return a successful journal ACK backed by volatile memory.
STOP=95 follows network shutdown (90) and wpad (21).
For explicit module removal, drain the RF owner and complete its
journal checkpoints, stop the daemon to release the module file
reference, then unload. The production driver must handle a delayed
or disconnected daemon without preventing unrelated non-DFS operation.
The kernel owner, not the service, qualifies CAC and radar evidence.

No journal or installation directory is owned by the APK. The
installation state lives outside the configuration upper/work; the
[common named-overlay reset policy](persistent-installation-state.md)
preserves it during factory reset and interrupted-reset cleanup.
Normal config backups do not walk this directory. The same-slot
Wave7 upgrader preserves UBI1 even with sysupgrade -n. No automatic
migration is required because the earlier /etc location was never
deployed. Explicit installation reset is never called by the service
or package scripts. After a drained physical relocation or qualified
first installation, use:

```sh
wireless-dfs-store install RADIO_KEY /overlay/persistent/wireless-redox-dfs
```

The daemon must be stopped before this operation. Do not restore an
older archived journal over live state. Vendor firmware update that
formats the entire partition or deliberate raw erasure needs separate
qualified state transfer.

Use the actual signed package lifecycle regression:

```sh
scripts/wave7/host/tests/test-wave7-dfs-store-apk.sh \
    "$PWD" "$DFS_APK" "$LIBC_APK" "$LIBGCC_APK" "$SCRATCH"
```

This installs the actual APK without executing service scripts on
the host, runs the target daemon through its real musl loader under
QEMU, creates two explicit test installation journals, removes and
reinstalls the APK, checks both unchanged, then resets only one.
Actual target build with the published #376 pin and OpenWrt 1.99.1
Rust toolchain produced signed ARM64 package 20261208~78c2679-r1:
installed size 54340 bytes, libc and libgcc1 runtime dependencies,
verified signature and successful installation. The generic linker
fix is published in OpenWrt #50 (1607040ac0); the real libstd build
and daemon compile both passed through the managed cache.
Physical daemon/broker and radar qualification belongs to #377.

The complete target lifecycle regression passed on 2026-12-08 against
the published source and build checkpoint 5fcb3ccbd7187c7d912967708d508828c7127c34.
Both installation journals survived actual APK removal and reinstall
byte-for-byte, and explicit reset changed only the selected journal.
The private directory and files had modes 0700 and 0600 respectively.
Two additional clean package Makefile builds using the same temporary
signing key produced identical signed APKs, SHA-256
96c72a72a61abbcfe9802cf360d0dbf57ba324e6ed48422289b922fdebec44a1.
The standard package rebuild receipt and complete host regression
harness passed. Build trees, test journals and temporary key were removed.
