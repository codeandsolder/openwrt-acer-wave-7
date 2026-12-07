# Native wireless qualification package (Wave 7)

This is the isolated production-registration test, not a radio driver. It
registers only a management-only native nl80211 fixture with the shared
wiphy sysfs projection. It has no physical netdev, RF, firmware or
data-plane capability. It must not be autoloaded or
loaded with the original C cfg80211 family.

The normal `acer-wave7.config` and device package defaults remain unchanged.
Use a dedicated build tree and append the qualification fragment:

```sh
cat scripts/wave7/acer-wave7.config \
    scripts/wave7/native-wireless-qualification.config > .config
make defconfig
```

Verify both profiles and the explicit conflict case without overwriting the
active build configuration:

```sh
scripts/wave7/host/verify-native-wireless-profile.sh "$SCRATCH"
```

The fragment selects the pinned OpenWrt Rust 1.99.1 toolchain, kernel Rust
and bindgen through ordinary OpenWrt configuration. It builds the qualification
APK as a module package only (not part of the image) and deselects C ath12k,
ath, mac80211 and cfg80211. The package also carries explicit build-time
exclusions and APK conflicts, including ABI-versioned legacy package providers.
It never claims the exported C cfg80211/mac80211 ABI.

A local managed build may select the version-matched host Rust toolchain
instead of the prebuilt choice and use the existing external cross-toolchain
and `CONFIG_EXTERNAL_SCCACHE=y`. The external mode excludes OpenWrt's optional
private C/Rust cache. Set `CONFIG_EXTERNAL_SCCACHE_COMMAND` to the managed
compiler-client executable (on the fleet, `/usr/local/libexec/sccache-client`).
Rust tool staging installs a single-executable Kbuild rustc wrapper. The
kernel's proc-macro linker receives the actual configured host C driver,
not a multiword cache command; its execution is already part of the managed
Rust job. Cargo Rust builds and separate C/C++ build-script compilations
also use the selected external cache.

Build the normal target and the selected package:

```sh
make -j6 tools/install toolchain/install
make -j6 target/linux/prepare PATCH="patch --fuzz=0"
make -j6 target/compile
make -j6 package/linux/compile
make -j6 package/kernel/wireless-redox/compile
```

The package is pinned by source commit and
archive hash in `package/kernel/wireless-redox/Makefile`; prepare verifies
the checked-in generic-netlink kernel patch against the archive. Compile
requires actual kernel Rust support, absence of the in-tree C cfg80211
module and both real generic-netlink core exports in the full kernel
`Module.symvers`. No stub symbol table or out-of-tree Cargo archive is used.
The normal KernelPackage machinery provides the exact kernel ABI dependency.

Verify the built package, supplying the actual paths from the selected build:

```sh
scripts/wave7/host/verify-native-wireless-package.sh \
    .config "$KERNEL_DIR" "$NATIVE_APK" staging_dir/host/bin/apk "$SCRATCH"
```

The verifier checks config, real kernel ABI, APK metadata and conflicts,
absence of autoload files, extracts the single AArch64 module, checks its
vermagic against an actual in-tree kernel module, independently checks every
strong undefined symbol against the genuine kernel exports, records hashes
and sizes, and removes its temporary extraction. The full replacement image
can use the same common module closure audit in standalone mode with its
actual root module directory, exact kernel vermagic and explicit required
and forbidden module filenames. This verifies candidate dependencies and
exports without assuming the legacy C modules remain installed. It decodes
the actual AArch64 PREL32 export tables and name/namespace relocations
instead of relying on local symbol names that OpenWrt may strip or rename.
GPL-only imports, ordinary and module-restricted namespaces, and inherited
proprietary taint are checked in dependency order. Weak references with
no provider are allowed; available weak providers must satisfy the same
deterministic dependency and loader-policy checks. This audit applies to
the Wave7 kernel's non-MODVERSIONS configuration; it rejects CRC-enabled
modules rather than pretending to verify their version records.

The APK formatter regression uses the real shared
make function, with an optional actual apk solver fixture:

```sh
.github/workflows/scripts/test-wave7-apk-dependencies.sh staging_dir/host/bin/apk
```

The shared wiphy sysfs projection (wireless-redox #274) is included in
the pinned diagnostic package. The physical production image must wait
for the concrete ath12k platform composite (#265). It will select
that actual module and its explicit firmware, QMI/QRTR, crypto and userspace
dependencies, not this diagnostic fixture. The production package must
explicitly select iw, wifi-scripts, wireless-regdb and the appropriate
hostapd capability selectors (DRIVER_11AC_SUPPORT, DRIVER_11AX_SUPPORT,
DRIVER_11BE_SUPPORT); hidden Kconfig capability symbols cannot be enabled
by simply assigning them in a profile fragment. Select them only for the
qualified frontend's actual capabilities. No device deployment is part of
this qualification.


## Userspace and transport configuration

The shared native kernel-package definition selects the hidden
`DRIVER_11AC_SUPPORT`, `DRIVER_11AX_SUPPORT` and
`DRIVER_11BE_SUPPORT` Kconfig booleans. These are build-time hostapd/
supplicant feature selections, not an assertion that any native wiphy
supports those generations. Without them the actual hostapd Makefile
omits VHT, HE and EHT when the legacy C ath12k package is absent.

The native qualification profile explicitly selects the unchanged
userspace nl80211 clients (`iw`, `wifi-scripts` using ucode,
`wireless-regdb`, and the board's normal `wpad-basic-mbedtls`).
It also retains the original Wave7 QRTR SMD and MHI transport packages
and their native kernel dependencies. The wireless-redox QRTR adapter
uses the kernel socket API and the Rust WLFW/QMI codec; it does not
require the separate backports `kmod-qcom-qmi-helpers` C module.

The real resolved Kconfig verifier checks all of these selections,
and confirms the C wireless packages remain absent. Keep these shared
feature selections when adding the actual production kernel package;
the production package must declare its own actual runtime transport
and userspace dependencies. The isolated test module's runtime APK
dependency contract is unchanged.

## Native production boot contract

The native production package, once the concrete ath12k frontend is
qualified, installs exactly one immutable image file
`/etc/wave7/native-radio-policy` containing two space-separated fields:
the concrete normalized kernel module name and either `separate` or
`group`. The diagnostic package never installs this marker. A NAND boot
reads the marker from /rom, not the persistent upperdir; an initramfs
reads its own root. The final root= argument determines the boot type.

Do not install an autoload entry for the concrete native module. The
existing one-shot 35-second probe worker checks that neither the native
nor legacy/diagnostic wireless modules have loaded, both original
IPQ5332/QCN6432 platform devices exist unbound, and their exact UserPDs
(selected by original DT phandles) and shared root remoteproc are offline.
It then inserts the explicitly selected module once, and checks its
actual device-driver ownership, both UserPDs and root running, and real
sysfs and nl80211 wiphy publication.

- `separate`: each original platform device must own at least one of the
  actual wiphys and every reported wiphy must match its sysfs identity.
- `group`: exactly one actual wiphy under an original physical device,
  both original platform bindings live, and the concrete frontend must
  be qualified to publish one WIPHY_RADIOS record per original physical
  member. The installed iw rendering must show two distinct radio indices
  and nonempty valid frequency ranges. The package must select group only
  after that original physical-radio mapping is qualified; this shell
  verifier cannot derive a chip ID from a radio index alone.

Malformed or unsupported policy is a failure, never an implicit fallback
to C ath12k. In native mode the probe worker is the sole boot acceptance
owner: it rechecks the live radio and existing NAND-root/LAN/bootloader
gates before accepting. Late init cannot accept LAN alone. The independent
120-second hard recovery deadline never invokes native nl80211 or waits
on the probe worker; diagnostics record its progress but do not compete
for boot acceptance or change Ethernet link state. The original C image
has no marker and retains its established path.

This is a hardware-independent boot-policy qualification, not evidence
that the production composite has completed real RF startup. The concrete
module name, layout, physical radio mapping and runtime dependencies are
part of the #265/#272 production image receipt.
