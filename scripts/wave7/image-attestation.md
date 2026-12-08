# Attest actual Wave7 NAND and RAM images

The stock profile uses the canonical physical upgrade identity
`acer_wave7` and exactly one supported device, `acer,wave7`.
The vendor upgrade path and the OpenWrt target-side tar check share
this identity; a profile name is not a board name.

Run the host tools on the actual emitted artifacts before deployment.
Keep the independently built normal and initramfs kernel outputs,
DTBs, and the initramfs debug ELF until the checks finish:

```sh
scripts/wave7/host/extract-wave7-sysupgrade.sh \
    "$NAND_SYSUPGRADE" "$HOST_TOOLS" "$NORMAL_KERNEL" "$NORMAL_DTB" "$NEW_EXTRACT_DIR"
scripts/wave7/host/verify-wave7-ram-fit.sh \
    "$RAM_FIT" "$RAM_KERNEL" "$RAM_DEBUG_ELF" "$RAM_DTB" "$NEW_EXTRACT_DIR/root" "$SCRATCH"
```

The NAND verifier uses the actual router archive parser, validates the
physical UBI size envelope, canonical metadata, FIT format and hashes,
normal kernel bytes, DTB and boot arguments, SquashFS inode ownership,
device node inventory and root revision. The RAM verifier checks its
own DTB and exact kernel bytes, FIT padding, the independently linked
ELF and embedded initramfs symbol boundaries. It compares all ordinary
files, modes and symlinks to the extracted NAND filesystem. Only the
generic initramfs init script and declared device nodes may differ.
The tools do not write to the router.

The real-artifact regressions exercise retained historical stock images:

```sh
scripts/wave7/host/tests/test-wave7-sysupgrade-extraction.sh \
    "$KNOWN_STOCK_SYSUPGRADE" "$HOST_TOOLS" "$SCRATCH"
scripts/wave7/host/tests/test-wave7-ram-fit.sh \
    "$KNOWN_PAIRED_NAND" "$KNOWN_PAIRED_RAM" "$HOST_TOOLS" \
    0xeceb64 12464784 "$SCRATCH"
```

The latter offsets apply only to the 2026-11-19 prod-integrated
0fbc2cc77b RAM artifact with SHA-256
baea1a6ad2d8fe23639e30c768c3f9ad127f905038a3728462bacd1203110b6e.
The historical debug ELF was removed; the regression constructs a
symbol fixture for the actual archived binary and observed bounds.
It does not replace the real independent linked ELF in release checks.
Historical stock metadata is repacked canonically only in scratch for
these regressions, without changing either FIT or SquashFS payload.
The host checks require normal OpenWrt fwtool and unsquashfs4, dtc/fdtget,
GNU coreutils, LLVM binutils, jq, xz, and uv.
