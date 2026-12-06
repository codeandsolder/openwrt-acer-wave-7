# Native wireless qualification package (Wave 7)

This is the isolated production-registration test, not a radio driver. It
registers only a management-only native nl80211 fixture, with no physical
netdev, RF, firmware or data-plane capability. It must not be autoloaded or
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
vermagic and undefined symbols, records hashes and sizes, and removes its
temporary extraction. The APK formatter regression uses the real shared
make function, with an optional actual apk solver fixture:

```sh
.github/workflows/scripts/test-wave7-apk-dependencies.sh staging_dir/host/bin/apk
```

The physical production image must wait for the real shared netdev and
ath12k platform composite (wireless-redox #273 and #265). It will select
that actual module and its explicit firmware, QMI/QRTR, crypto and userspace
dependencies, not this diagnostic fixture. No device deployment is part of
this qualification.
