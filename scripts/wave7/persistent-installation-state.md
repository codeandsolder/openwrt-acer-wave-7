# Wave7 persistent installation state

Wave7 boots from UBI0 and mounts its own UBI1 volume
`openwrt_data` at /overlay, with `upper` and `work` as the
configuration overlayfs directories. The vendor rootfs_data is not
the OpenWrt overlay and must never be selected by its reset utility.

The named-overlay policy reserves `/overlay/persistent` for physical
installation state, outside the configuration upperdir. The generic
fstools mount and reset paths now share the same configured volume
selection. File-level factory reset clears settings and package files,
but leaves this reserved directory and all its descendants untouched.
Pending/unknown filesystem initialization cleanup preserves it too.
An unmounted or incorrectly mounted named volume is not eligible for
raw marking or erasure. Unnamed/default overlay behavior is unchanged.

This is not a second UBI volume: the real Wave7 has 56 logical
eraseblocks allocated to openwrt_data and no partition changes are
needed. Same-slot sysupgrade updates only UBI0 kernel/rootfs; ordinary
configuration backup scans /overlay/upper, not the reserved state.
Do not restore an older backup over live installation state. A vendor
update that reformats rootfs_overlay, physical flash replacement or
deliberate raw erasure needs separate explicit state transfer.

The native wireless DFS daemon (separate production package) uses
`/overlay/persistent/wireless-redox-dfs` explicitly. A configuration
reset is not a physical relocation and must not reset CAC/NOP
history. The RAM FIT intentionally does not mount persistent storage.

## Qualification

The actual OpenWrt fstools 2026.11.28~b5f65a44 source and both
downstream patches compiled using the managed ARM64 compiler in the
real package CMake/Ninja context. The selected `factoryreset`,
`mount_root` and `libfstools.so` targets linked successfully.
The runtime regression uses the actual ARM64 musl loader and
unmodified target binaries/library, with only device/mount boundaries
substituted; a private user/mount namespace exposes the isolated
fixture as /tmp for real interrupted-reset cleanup. No device writes.

```sh
scripts/wave7/host/tests/test-wave7-fstools-reset.sh \
    "$OPENWRT" "$TARGET_ROOT" "$SCRATCH"
```

TARGET_ROOT must contain the actual sbin/factoryreset, sbin/mount_root,
lib/libfstools.so, musl loader, libgcc and libubox runtime files. For
release testing extract the signed fstools APK and its runtime
dependencies into the root and verify the signature using
verify-wave7-apk-signatures.sh. The test compiles only the test boundary
library and recovery launcher against the actual development libraries;
it does not rebuild or replace the tested production implementation.
It requires qemu-aarch64 and unprivileged user/mount namespaces.

Actual 2026-12-09 regression passed: named reset; pending and unknown
recovery; ready recovery; missing named volume, no mount, wrong
mountpoint, wrong root and raw mark rejection; default overlay
reset. Journal and raw-volume sentinel hashes stayed identical on
all named cases, and ordinary configuration including a nested
same-named directory was removed. The physical router's read-only
mount inspection confirmed /rom SquashFS and writable
ubi1:openwrt_data under /overlay with the expected overlayfs root.

### Real UBI lookup and complete mount-table parsing (2026-12-09)

The physical stock mount uses source `ubi1:openwrt_data`, while
`/dev/ubi1_1` is character device 244:2. The earlier downstream
100-ubi-mount-by-volume-name patch already resolves the real sysfs
volume to its canonical mount source. The stronger runtime regression
now exercises actual fstools volume discovery, initialization, mount
lookup and cleanup: fixture sysfs and procfs are redirected at OS
boundaries, not by replacing volume_find or find_mount_point. The
original ten cases pass against the actual patched code and the real
Wave7 mount table.

The former mountinfo parser assumed no optional fields and read fixed
256-byte lines. Real target tests reproduced refusal of a valid
propagated mount and erroneous acceptance of a mounted subtree or
hidden stacked mount. The shared parser now reads whole lines, finds
the separator after optional fields, decodes kernel path escapes, and
requires an exact, unambiguous full-root mount for destructive reset.
The named reset searches the actual /overlay mountpoint, not an
unrelated earlier alias. The root mount itself must also be unique
and complete. Ordinary non-reset discovery still accepts mounted
subtrees. No volume layout or boot arguments changed.

All seventeen expanded actual ARM64 runtime cases pass, including
propagation fields, long records, escaped paths, earlier aliases,
subtree refusal and stacked overlay/root refusal. The actual
physical stock mount and named UBI identity were inspected under a
read-only scheduler lease; no flash or configuration changes.
