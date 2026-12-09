# Native Wave7 boot payload and RF inputs

The stock image still selects the C wireless stack and its 5 GHz
external-radio firmware. The common verification tools also support the
future separately selected native driver. This change does not install
or select a native production package.

## RF inputs

The original vendor firmware pins are authoritative for 45 private
files, plus the separately versioned diagnostic file. The 6 GHz
manifest overrides exactly the two external QCN6432 board/calibration
files, leaving the other 44 files unchanged. Keep both vendor and donor
files outside Git. The same manifests are used by the stock radio-trial
tools, native build staging and native image guard.

```sh
scripts/wave7/stage-firmware.sh manifest 5g
scripts/wave7/stage-firmware.sh manifest 6g
scripts/wave7/stage-firmware.sh selected-band .config
scripts/wave7/stage-firmware.sh stage "$VENDOR_TREE"
scripts/wave7/stage-firmware.sh verify-root "$ROOT" 5g
```

Once the separate native profile defines and resolves its 6 GHz choice,
use `stage "$VENDOR_TREE" "$EXTERNAL_6G_DONOR"` with the exact two-file
donor tree, and verify-root ROOT 6g. The build recipe checks the resolved
configuration against the requested firmware path. An invalid donor
does not overwrite a valid staged tree. The DT verification helper
checks board ID and physical RF switch GPIO hogs in both actual DTBs;
it does not infer a radio band from QMI BDF identity.

## Boot selection and payload

The immutable native marker, when present, selects the one production
module. In native mode the 05 watchdog latches selection before root
pivot. The 81 native payload hook runs after the complete 80 mount_root
and config restore, before normal configuration and autoload. RAM
boots execute the same hook in the actual initramfs hook list.

The early gate compares the live current-release module inventory and
bytes to the original NAND lower root, checks the exact regulatory
database/signature and no higher-priority raw firmware override, and
rejects competing wireless autoload. This stage does not require
remoteproc registration. The delayed native worker waits for the
volatile receipt, repeats payload verification, and checks original
offline platform/UserPD identities and selected RF firmware before
the sole module insertion. Both root validation and boot success use
the effective last root= argument. Failed native mount or a missing
lower marker cannot fall back to stock LAN acceptance. The independent
hard recovery deadline remains armed.

The image assembly guard also checks the exact four source boot owners
(helper, 05 watchdog, 81 payload hook, late failsafe), module inventory
and selected policy manifests before creating either FIT. RAM images
have no separate lower root; exact artifact attestation and local
payload-shape verification apply.

## Qualification

The actual target BusyBox NAND predicate passed on the restored stock
Wave7 on 2026-12-08: effective root /dev/ubiblock0_2, /rom SquashFS
254:0, /overlay ubi1:openwrt_data UBIFS. All 78 live current-release
module files matched /rom in 0.52 s in an earlier read-only lease.
The old stock regulatory pair correctly fails because the detached
signature is absent. No hardware writes or native boot claim.

The required host harness exercises the exact preinit hook registration
and both NAND/RAM boot-order paths, stale module, autoload, regulatory
file and boot-script rejection, physical registration deferred until
insertion, and stock/native owner separation. The real private
firmware staging regression can be run separately:

```sh
scripts/wave7/host/tests/test-wave7-firmware-stage.sh \
    "$VENDOR_TREE" "$EXTERNAL_6G_DONOR" "$SCRATCH"
```

It exercises both actual 46-file trees, explicit RF selection, corrupted
or extra donor files, symlinks, missing donor and cross-band rejection,
and unchanged valid staging on input failure. It never writes to the
router or publishes any vendor firmware.

For installation state that must survive configuration resets, see
[persistent installation state](persistent-installation-state.md).
