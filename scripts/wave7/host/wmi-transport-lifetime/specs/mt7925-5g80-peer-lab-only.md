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
