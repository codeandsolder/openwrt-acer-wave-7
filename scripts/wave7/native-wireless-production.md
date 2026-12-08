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
#355, not a work-in-progress branch. Build the production APK twice from
clean package output, retain the two managed build receipts, and validate
the exact APK, kernel ABI, emitted NAND sysupgrade and RAM FIT images,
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
