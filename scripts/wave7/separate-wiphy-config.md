# Prepare a separate-wiphy Wave7 lab configuration

The stock grouped driver exposes both physical radios under
`platform/soc@0/c000000.wifi`, selected by radio indices 0 and 1.
The initial native driver exposes the original IPQ5332 and QCN6432
as two wiphys, with independent AP interfaces.

Convert a retained stock grouped wireless UCI config offline, using
the same RF band selected for the native image:

```sh
scripts/wave7/host/prepare-separate-wiphy-config.sh \
    "$UCODE_EXECUTABLE" "$STOCK_WIRELESS" 6g "$NEW_WIRELESS"
```

The runner is a host ucode executable with its real UCI module, or a
wrapper for the actual target executable and library closure. The
output must not exist. The tool uses real libuci in a private staging
directory and produces a mode-0600 file; it never edits the input,
loads a module, accesses netlink, or applies changes to a router.

- Keep both radio section names; remove the grouped radio indices.
  Map 2g to platform/soc@0/c000000.wifi and the selected 5g/6g radio to
  platform/soc@0/soc@0:wifi, independently of PHY enumeration.
- Split each two-radio MLO AP into its original named AP on 2g and
  an additional named AP on the external radio. Drop MLO controls,
  preserve the original credentials, security settings, network,
  channel, width, country, disabled defaults and other UCI options.
  Expand station/VLAN iface references to both independent APs.
- Mixed/legacy MLO authentication can have different effective AKMs
  from its standalone configuration; choose an explicit policy before
  converting those modes. Do not silently downgrade authentication.
  Fixed interface/MAC identities, non-AP MLO and cross-band conversion
  also require explicit configuration decisions. This is not a
  general migration of other board or network configuration files.

For a deliberately derived native lab image, stage the converted file
as the private files/etc/config/wireless input before image assembly.
Do not place it in a public Git commit. The live independent UBIFS
overlay must not shadow it with the old grouped configuration.
The existing stock secondary-AP role and external attestation scripts
explicitly require ap-mld0 and two MLO links, so they cannot qualify
the separate-wiphy candidate unchanged. Use the actual native
physical qualification and recovery owner rather than repurposing
the stock role or automatically changing the running router.

## Qualification

The regression accepts actual extracted stock 5 GHz and 6 GHz wireless
configs, tests the conversion with the real UCI parser, checks every
unrelated option and input digest, preserves private file mode, and
exercises station/VLAN references, list values and quoted credentials:

```sh
scripts/wave7/host/tests/test-wave7-separate-wiphy-config.sh \
    "$UCODE_EXECUTABLE" "$STOCK_5G_CONFIG" "$STOCK_6G_CONFIG" "$SCRATCH"
```

Both archived lab profiles passed using the actual AArch64 ucode
2026.10.28~dfc64d41 and libuci 2025.12.02~66127cd7 APKs under QEMU.
The known stock 5 GHz configuration uses channel 36/EHT80, the 6 GHz
configuration channel 5/EHT160, both use channel 1/EHT20 on 2.4 GHz
and country PL. SAE and required PMF are preserved, without logging
the original SSID or key. Actual association, data traffic and native
driver recovery still require hardware qualification.
