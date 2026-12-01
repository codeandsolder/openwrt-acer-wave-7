# MT7925 5 GHz peer-width control (lab-only)

Apply the patch to the exact `upstream-prefix22-authorize-single-link-trace`
source at `mt7925-single-channel-split/exact-upstream-prefix22-authorize-single-link-trace/drivers/net/wireless/mediatek/mt76`.
This changes the advertised 5 GHz width only; it does not change the AP
channel, regulatory state, MLO policy, firmware or management TX behaviour.
VHT160 and SGI160 are removed from initial capability setup. The VHT extended
NSS feature stays enabled (the bandwidth extension field is zero). Each HE/EHT
regeneration removes the wider-channel fields and rate maps. HE PPE repacking
retains each supported RU's original six bits for each stream, rather than
truncating the bitstream across NSS boundaries. The station and AP iftype
capabilities remain coherent for the restricted band.

Build using `build-mt7925-trace-closure.sh` against the original client kernel
headers and Module.symvers. #580 may require the temporary empty regular-file
probe substitution in a private copy of those headers; do not override the
probe results. No production patches are installed by this specification.

The short association observer now seals a raw `iw phy` dump captured after
client activation and checks that the same client boot remains active. Run
`check-client-width.py --control CONTROL/client-phy.txt --candidate CANDIDATE/client-phy.txt`
against two sealed diagnostic captures. It compares raw HE/EHT capability
records and MCS maps for both iftypes on all three bands and the 5 GHz VHT
capability word, with independent PPE repacking. Require all expected width
changes and no unrelated differences in these fields. It is not a substitute
for proving the AP's actual high-band peer mode.

Use the existing same-image 5g160 WMI diagnostic AP and compare the ordinary
single-link variant (mode28 EHT160) with the restricted one (mode26 EHT80),
then the ordinary variant again, under one lab lock. Require matching AP
boot and channel geometry, DFS readiness, exact module identities and verified
client restoration for every case. The expected 160 MHz failure is a valid
control result, not a harness error; an absent or differently configured peer
is inconclusive. Keep the existing guarded AP restore sequence. If bandwidth
restriction changes association, investigate the peer programming/firmware
interaction, not a regulatory bypass.

## Exact built module and guarded sequence

The full diagnostic closure compiled with managed Clang 23.1.5, BTF, and an
identical Module.symvers. Only replace `mt7925-common.ko`; retain the four
original module pins. Replacement SHA256
`425c51da6cc9c89845ecfd8ae7fb43a441f3073300b22112e9143b0485d550e2`,
srcversion `BB3145467E6C1497CFBD9D1`, build ID
`5b62ea16be706621e4663ff7bbac4cfa0630ec65`. The exact guarded registry
name is `upstream-prefix22-authorize-single-link-5g80-trace`.

Use `run-peer-wmi-contrast.sh CONTROL_6G WITNESS_6G WITNESS_5G PREDECESSOR
OUTPUT --client-width`. It performs the successful six GHz control, then
three association-only cases on the same 5g160 AP boot, and restores the
original image through the intermediate witness6. An incomplete observer or
nonmatching actual peer mode is inconclusive, and restoration is mandatory.
