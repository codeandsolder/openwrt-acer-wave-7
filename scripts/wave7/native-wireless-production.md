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

## Real artifact regression

The image extractor can be checked without building a substitute driver:

```sh
scripts/wave7/host/tests/test-wave7-sysupgrade-extraction.sh \
    "$KNOWN_STOCK_SYSUPGRADE" "$HOST_TOOLS" "$SCRATCH"
```

The test repacks unchanged real stock FIT/SquashFS payloads with canonical
board metadata and checks the extractor, native exclusion and six rejection
paths. It is not a production image result. The production gate independently
compares the emitted FIT against the normal-build kernel and DTB.

The actual package-metadata/Kconfig merge retains the required built-in
crypto providers and modular CMAC. The minimal native profile's merged
kernel input fingerprint is 5fc5d8fb707555df0b924c00e511e011, distinct
from the previously built diagnostic kernel's acea0c779303a41aeb9f3d5638d8f074:
do not reuse that diagnostic kernel ABI for production.


The paired RAM/NAND regression uses retained real OpenWrt 6.18.60 images:

```sh
scripts/wave7/host/tests/test-wave7-ram-fit.sh \
    "$KNOWN_STOCK_SYSUPGRADE" "$KNOWN_STOCK_RAM_FIT" "$HOST_TOOLS" \
    0xeceb64 12464784 "$SCRATCH"
```

These offsets are the observed embedded archive range for the exact
2026-11-19 prod-integrated 0fbc2cc77b RAM FIT (SHA-256
baea1a6ad2d8fe23639e30c768c3f9ad127f905038a3728462bacd1203110b6e).
The historical debug ELF was removed; the regression constructs only a
symbol fixture from the real binary and this independently observed
range. Production must use the actual independently linked ELF.
A separate real ARM64 6.18.64 diagnostic ELF test matched GNU OpenWrt
objcopy output and extracted exactly the 512-byte kernel initramfs
witness. The paired real images matched 1,046 common entries and ten
declared RAM-only entries. Thirteen RAM rejection cases exercise image
alignment/padding, ELF identity and symbol bounds, compressed archive
and newc corruption, duplicate/unsafe paths, file bytes, permissions,
symlink destinations and missing/extra entries.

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
the actual emitted DTB pair. Do not automatically reuse the old stock
MLO configuration for the initial separate-wiphy driver.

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

The native regulatory adapter verifies the upstream detached PKCS#7
signature using the target kernel's regulatory trust anchors before
registering nl80211. Ship the original released database and signature,
rather than regenerating regulatory.db from db.txt. The ordinary
wireless-regdb APK now carries both original files for all image profiles.
The production-only Kconfig selector enables the required built-in
verification primitives without enabling C cfg80211/mac80211. The package
compile checks the resolved kernel config and actual GPL symbol export.

The release gate verifies each actual signed APK with the build public key
installed in the emitted image, checks the database APK against the pinned
upstream archive and installed package version, and verifies its detached
signature against the target kernel's exact regulatory certificates.
The paired RAM/NAND file identity check covers both database files.

### Signed data receipt — 2026-12-08

The original 2026.09.03 archive matches the recipe's SHA-256
b22e0901227b820cd1c280abe681a15b773a5103a5e10dc442e94ebb34cbf58d.
The released database and signature hashes are respectively
7e236caecd939c8ec98be4870bf30422f28ffef2565a38aaaa2d9ddabd0c2641 and
50332f0db09b8bcc719235ec4985c27377f2cc2f42abb7b5dcf951866c5a888a.
They exactly match the native adapter's real release fixture. The target
kernel's wens certificate verifies the detached signature, without any
additional trust authority. The actual OpenWrt package compile produced
wireless-regdb-2026.09.03-r2.apk. Two clean rebuilds, including explicit
removal of the first output and a second apk mkpkg invocation, produced
byte-identical signed APKs using the same build key. Both verified.
The real isolated APK installation and five negative cases passed:

    scripts/wave7/host/tests/test-wave7-regdb-apk.sh \
        "$OPENWRT" "$KERNEL" "$REGDB_APK" "$LIBC_APK" "$LIBGCC_APK" "$SCRATCH"

The cases reject a modified database, absent signature, symlink signature,
mismatched image APK trust key and wrong kernel regulatory certificate.
The actual resolved native kernel Kconfig enables all twelve required
built-in primitives. Stock and diagnostic package metadata do not select
the native-only verification feature. The earlier merged ABI fingerprint
above predates this signed-data feature and must not be used for it.

The obsolete downstream db.txt patch that removed NO-IR from the
world domain on channels 36–48 is intentionally removed. The signed
upstream release is authoritative in both image profiles; configure
the actual regulatory country for AP operation. The old unsigned
database policy is no longer built or retained.

For external toolchain kernel builds, use the actual OpenWrt
KERNEL_MAKE command and its resolved TARGET_PATH. The raw external
toolchain bin directory precedes the staged SDK wrappers. Do not pass
the staged userspace GCC wrapper as KERNEL_CC: it prepends libc/UAPI
headers and breaks kernel header resolution despite -nostdinc.
The managed cache invocation with the real compiler remains required.
The actual Wave7 external-toolchain rules resolve KERNEL_CC to the
managed client and raw AArch64 GCC. A focused real ARM64 compile of a
Linux offsetof assertion failed with the SDK wrapper and passed
with the underlying compiler, and the isolated corrected target build
passed the former devicetable-offsets preparation failure.

The real APK regression also independently signs a copy of the actual
package with a different temporary ECDSA key, verifies it using that
foreign public key, and removes all signatures from a second copy.
The production signature gate rejects both derived packages, including
a multi-APK request where a valid package follows the invalid one.
Eight negative cases now pass in total.

The exact APK and regdb checks also reject symlinked image trust
and firmware parent directories (even when the redirected bytes are
otherwise correct). APK architecture must be the actual v3 noarch value.
The real signed package regression passes ten negative cases.

### Target kernel and rebuild receipt — 2026-12-08

The actual Qualcomm OpenWrt 6.18.64 target Makefile, with its native
package metadata-derived kernel configuration and the existing managed
compiler cache, completed `Image modules` in an isolated reflink of the
prepared target tree. The staged SDK compiler wrapper injects userspace
includes and is not appropriate for Kbuild; the real target Makefile
selects the underlying cross-GCC. No local cache or substitute compiler
was used. The selector patch applied without fuzz. The full kernel exports
`verify_pkcs7_signature`, `keyring_alloc`, `key_create_or_update` and
`key_put`; the real wireless-redox signed-regdb test composite from
`4233289823f4366c8ce55e9d867fbe3e60baf955` links and imports all four.
Vermagic: `6.18.64 SMP mod_unload aarch64`.

- Kernel config SHA-256: `fb1e740057f8b0e2bba66b4f37312c7f387d3866c9c14d67459fae177a57942c`
- Module.symvers SHA-256: `6909ebab39f1b1164cc11d5678fa1a17640285d237115b1c2d9068e23b2884f5`
- Image SHA-256: `e9d78a04c550a9e1d933cb46767d0de3ea264d434807c5548d3a5394f1f32329`
- Test module SHA-256: `d3f366bf61e47758a30388663f6f54c27c12404ff99f2048b45c78a4ecee11d6`

This is a full target kernel and diagnostic regulatory module link,
not an actual native production APK or physical radio test.

The new rebuild helper was exercised with the real signed
wireless-regdb-2026.09.03-r2 APK. Both clean rounds ran `apk mkpkg`;
the three files had SHA-256
`39d2454c5d2665c9d0abd899ff0e579e9bb4e6204a44e1c9052d85b2ca6bbe59`
using the same temporary build key, and all three signatures verified.
Missing compile log, changed source digest, hardlinked rebuild outputs
and changed APK bytes were each rejected. Temporary build artifacts and
keys were removed after qualification.
