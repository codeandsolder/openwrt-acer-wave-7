# Signed regulatory database

The wireless-regdb package ships the original release's regulatory.db
and detached regulatory.db.p7s, from the pinned upstream source archive.
Do not regenerate the database with a local db.txt patch. The old
unsigned world-domain channel 36–48 NO-IR override is intentionally
removed. Configure the actual country for AP operation.

The Qualcomm kernel's WIRELESS_REDOX_REGDB_VERIFY selector enables the
native driver's signature verification prerequisites without enabling
the legacy cfg80211 regulatory owner. It is off by default; the native
package selects it explicitly. The existing diagnostic and stock
profiles do not acquire a native family or change their kernel
verification configuration from this selector.

## Verification

Build with the ordinary OpenWrt package recipe, managed compiler and
resolved board configuration. Keep the actual release tarball, APK
build public key and generated package. With an existing target kernel
tree and the real architecture-matched libc and libgcc APKs:

```sh
scripts/wave7/host/tests/test-wave7-regdb-apk.sh \
    "$OPENWRT" "$KERNEL" "$REGDB_APK" "$LIBC_APK" "$LIBGCC_APK" "$SCRATCH"
scripts/wave7/host/tests/test-wave7-package-rebuild.sh \
    "$OPENWRT" "$OPENWRT/package/firmware/wireless-regdb" "$REGDB_APK" "$SCRATCH" 1
```

The first test installs the actual package into a private APK root,
verifies its build signature, metadata, complete file inventory,
version and exact upstream pair, and authenticates the detached
signature against the target kernel's regulatory certificates.
It exercises foreign/unsigned APKs and mutated installed files or
trust anchors. The second runs the actual clean/compile recipe twice,
then tests the receipt verifier against altered logs, source digests
and package outputs. The helper is also usable for other real packages
after their dependencies and toolchain have been built.

The actual ARM64 native-configured Linux 6.18.64 kernel and signed-regdb
test module built and passed modpost on 2026-12-08. The Kconfig selector
provided the PKCS#7 and keyring imports, with no C wireless family.
See wireless-redox issue #272 for exact artifact hashes. This does not
publish a physical native driver or authorize a router deployment.
