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

### Same-slot sysupgrade semantics

The Wave7 upgrader previously updated only UBI0 and silently retained
the complete UBI1 configuration upperdir, even with `sysupgrade -n`.
That is incompatible with ordinary OpenWrt upgrades and can allow an
old module, APK database, or grouped wireless configuration to shadow
the new immutable image.

The corrected stage2 implementation checks the actual named UBI1
volume and requires it to be detached from the old root before mounting
it once in the upgrade ramfs. It stores the ordinary `UPGRADE_BACKUP`
archive (or removes a stale archive for `-n`), syncs it, commits the
fstools pending-state marker, and syncs before deleting upper/work.
It then synchronizes and unmounts the volume before writing UBI0.
The existing pending-reset recovery discards other stale overlay state,
preserves the backup and reserved persistent directory, and fstools
moves the archive into the new upperdir for normal preinit restoration.
The named local volume cannot be superseded by extroot; in particular
old upperdir executables and kernel modules cannot run through extroot
before pending cleanup. Unnamed overlay extroot behavior is unchanged.

This restores the standard distinction between a normal configuration
backup, `-f` (explicit config archive), and `-n` (fresh configuration).
Do not include the live /overlay mount in a configuration archive;
the upgrade path rejects such members. Insufficient space, invalid
backup, ambiguous/wrong/read-only mount or failed synchronization
aborts before UBI0 is written. A power loss after the pending marker
can cause configuration reset/restore even if the image write has
not completed; that is the explicit point of no return. Installation
history remains outside this transaction. Neither the vendor UBI
volume nor the UBI volume table is erased.

The currently deployed older stock upgrader does not implement this
contract. Before relying on it for stock-to-native transition, boot
a corrected stock release first or have the physical qualification
owner explicitly prepare the old overlay with a qualified procedure.
A new image alone cannot alter the old running stage2. For the
initial separate-wiphy lab image, use the converted private wireless
configuration and either -n or an explicitly converted backup.
Do not carry grouped MLO configuration into the separate-wiphy image
by ordinary keep-config. Existing lab approval records are image
specific, and a fresh image must undergo its own approval.

Qualification: the real platform shell ran all 14 upgrade preparation
cases against private filesystem fixtures (host bash and actual
AArch64 BusyBox 1.38.0 ash/applets extracted from a retained stock
NAND image). The real fstools r5 ARM64 binaries passed the expanded
reset/recovery suite, including named pending and ready extroot
exclusion, unchanged unnamed extroot execution, and real backup/no
backup preparation followed by mount_root recovery and fopivot
archive handoff. Mount/pivot and injected I/O failure boundaries
were substituted; no physical flash operation. The actual Wave7
read-only inspection confirmed the expected UBI1 root and 4164 KiB
available in the 4472 KiB filesystem. No private config was logged.
