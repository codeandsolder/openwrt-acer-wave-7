# Acer Wave 7 supervised boot-test harness

These scripts are the source-controlled canonical copies of the small
supervised vendor sysupgrade/observation harness deployed on Asus under
/home/jan/scripts/wave7/. The Asus copies have been updated to match.

- wave7-openwrt-watch.sh TRIAL_TAG EXPECT_KERNEL EXPECT_REV: read-only
  observer. Requires the exact Linux version and ten-character git revision;
  collects boot/driver/network logs and reports radio-ready only if all three
  remote processors are running, both MLO links are visible, the wired peer
  is reachable, and the router's current-boot keep marker exists.
  It also records the actual MTD/UBI inventory. The companion
  verify-factory-mtd.sh validates all 27 recorded factory NAND partitions
  by name, size and erase geometry against factory-mtd.tsv, extracted
  from the intact 2026-10-28 full NAND backup, ignoring additional
  kernel-created UBI-volume MTD entries. It prints NAND_SMEMPART_READY=1
  only when the complete physical NAND layout matches; discrepancies
  are included in the capture. NAND discovery remains independent of
  the separate radio-ready decision.
- wave7-fallback-watch.sh TRIAL_TAG: independently observes recovery to
  the stock vendor kernel and preserves pstore/raw ramoops evidence.
- wave7-trial-flash.sh TRIAL_TAG WRAPPED_IMAGE EXPECT_KERNEL EXPECT_REV:
  NAND-writing guarded updater. Refuses unless the router is running the
  original vendor kernel 5.4.213 with bootfail=0, verifies the local and
  on-router image SHA, validates the OTA wrapper, starts both managed watchers,
  arms bootfail=4, then invokes sysupgrade.

The flash entry point is NOT the RAM-only boot mechanism; it will write
the NAND rootfs UBI volume. Do not run it as a diagnostic/preflight and do
not reboot a known-working OpenWrt initramfs just to satisfy its vendor
precondition. It does not provide a working U-Boot serial/TFTP recovery route.

The **historical 2026-11-09 proven OpenWrt 6.18.60 RAM-boot lab image was d72fd34a45**
(BCH-8/512). Seven supervised vendor OTA trials culminated in a
successful NAND ECC-corrected initramfs router at 2026-11-09 16:35 CET:
all 27 factory SMEM MTD partitions and ART calibration pages 2/3/4/16
match the 2026-10-28 backup byte-for-byte, with 0 ECC failures and 5
corrected bits. Three Q6 processors and both MLO links were running,
LAN and the wired peer were reachable, and the live keep-boot marker
was set before the failsafe deadline. This validates NAND reads and
the AP, **not persistent rootfs or future power-cycle behavior**.

The tested **BCH-8 RAM-boot FIT** on Asus is
/home/jan/firmware/wave7/trials/wave7-d72fd34a45-bch8.itb
(SHA-256 01c6a24ba77d05f0c032003bb6319bbdead918e864aa1ce86cb2de5e777e0d2e).
The audited NAND-writing OTA, already used in successful trial seven, is
/home/jan/firmware/wave7/trials/wave7-current-61860-d72fd34a45-bch8.bin
(SHA-256 2581fc54b4c6b281dc02def9bfdad85d90a3201f2ee8861a879d08c550b220d8).

The previous working **BCH-4 image** cfb425bcad remains stored
separately on Asus at
/home/jan/firmware/wave7/trials/wave7-cfb425bcad-known-good.itb
(SHA-256 9b3a4a2b7fa5d7a59e7004eedca6ca89039ca1619c22fbb58c4dc016617a7353).
Its radio worked, but its NAND ECC setting demonstrably read factory
ART data incorrectly; preserve it as historical recovery only.

Successful seventh-trial observer snapshot, ART validator logs, update
log and recovery watcher are preserved on both Asus and Acer in
/home/jan/firmware/wave7/logs/bch8-trial-20261109/.

For the separate, read-only QPIC ECC investigation, see nand-ecc.md.
For the controlled UART/U-Boot RAM boot plan, see ram-boot.md.
For persistent NAND root and vendor-preserving overlay design, see storage-boot-plan.md.

The distinct experimental production `wave7-nand-squashfs` branch builds
a 22.55MB vendor OTA containing the **normal OpenWrt FIT and SquashFS**,
not the vendor SquashFS. It passed full offline UBI byte/CRC verification
and passed its first native NAND-root hardware boot on 2026-11-09. See storage-boot-plan.md for SHA256s
and staged hardware-verified artifact; the previous working `d72fd34a45` BCH-8 initramfs
remains the proven recovery baseline.

## Current native lab image (2026-11-15)

Installed and accepted NAND-native OpenWrt6.18.60 is
r0+38249-3b1851eda6, packed sysupgrade SHA256
a952779383ba6d6c0847951354af2d59a96e46b9422fba4fb0cda6e92a9877da.
After proving experimental FIFO link-change suppression ineffective, we
reinstalled this accepted image with guarded OTA; bootfail0, keepboot,
Q6 processors 3/3, MLO AP links 2/2 and wired peer all passed.
Primary source branch remains wave7-q6-phy-path-integration. The
authoritative evolving status is the Notion page:
https://app.notion.com/p/400f74be902081c0a3bef13c819b8320

## Q6 SSR validation (2026-11-15)

The native integrated firmware `r0+38244-b5e17c3979` was accepted on
real hardware; boot success alone does not prove in-place root-Q6 recovery.
`observe-q6-ssr.sh --check` and `--capture` run **on Asus** via the already
configured Wave 7 root SSH identity, without changing hardware state. Captures
are SHA-manifested in `/home/jan/firmware/wave7/trials/20261115-q6-phy-integration/q6-ssr`.

`q6-recovery-guard.sh --check` is the read-only on-device preflight of a
boot-ID-bound and per-trial-token guarded recovery timer. Its crash-recovery
branch is **not validated** and must not be armed until the control-plane
recovery experiment has independent observers and a genuinely associated MLO
station. The separate Nov 15 Notion implementation checkpoint records the
hardware status and acceptance gates; source-side instructions live here.

The MT7925 test station is Dell Wyse wifi7-lab.home. Its independent
Ethernet management interface eno1 is 10.1.0.221/16, and Wi-Fi interface
wlp2s0 is normally 192.168.76.145/24. As of 2026-11-15, Acer connects
to Wyse directly over Ethernet: use SSH host alias wyse-eth, configured
under /home/jan/.ssh/config on Acer, user jan, with the already-existing
Acer identity ~/.ssh/cold-storage-wrangler (Ed25519 public-key SHA256:
ZdGRoup5Sy7Jy37osT1wTMi66B8+XlUU5mjH93T3IMU). Its public key was
added idempotently to Wyse authorized_keys, preserving the existing key.
The separate cold-storage SentinelX key was not copied. The former
temporary Acer Tailscale TCP port 22221 SSH relay is no longer needed
and was stopped and verified inactive after enrollment.

The Wyse Wi-Fi profile Wave7-MLO-Lab intentionally has
connection.autoconnect=no; to re-associate without touching independent
wired management, run on Acer:

    ssh wyse-eth 'sudo -n nmcli connection up Wave7-MLO-Lab ifname wlp2s0'

After the Nov15 rollback, router-to-Wyse ICMP initially failed despite
association, but recovered without changes to the AP: 2/2 router-to-Wyse
and 5/5 Wyse-to-router ping succeeded later. Avoid treating just-associated
STA ARP/ping transients as persistent WLAN failure.

Wyse's clock had been stuck on 2026-10-20 (RTC near Jan 2012) with NTP
disabled. On Nov15, normal systemd-timesyncd was enabled via
sudo timedatectl set-ntp true. It is now enabled, active and
NTPSynchronized=yes (pool.ntp.org stratum 2), enabling correct alignment
of timestamps across Wave7, Redmi and Wyse.

The extra q6-ssr-observer.sh captures root/child state and AP/STA/peer
health at bounded intervals to an Asus trial directory; it does not
trigger any crash. Root-Q6 in-place SSR remains UNTESTED.

With an MLO STA active, the guard also accepts an optional fourth argument:
the station IPv4 address. At expiry it verifies that a station is associated
and the AP can ping that address, in addition to root/child `running`,
positive transmit power on two AP links, and wired peer reachability.
**This is still an unvalidated recovery primitive**, not an established
crash-recovery acceptance test. Never start it without an independent
management observer and a real client; always remove the matching arm token
when aborting an experiment.

## Qualifying a linked modular provider ABI

Before using a newly built OpenWrt kernel as a provider for native
wireless modules, verify the completed normal Kbuild directory:

```sh
uv run --offline --no-project python -B \
  scripts/wave7/host/wmi-transport-lifetime/verify-kbuild-provider.py \
  "$KERNEL_DIR" drivers/net/ethernet/qualcomm/ppe/qcom-ppe \
  --require-gpl qcom_ppe_ds_vp_prepare
```

Supply every required unnamespaced GPL-only export using repeated
`--require-gpl` options. The command compares the actual linked
kernel's ARM64 export records with Module.symvers and flat boot
image, the selected module's complete export policy with its
exact Kbuild owner, and its vermagic with the actual linked common
module object. The JSON receipt includes their SHA-256 identities.
This is the kernel/provider admission step, not an installed-package
closure or hardware acceptance test.

## PPE Linux endpoint identity

The direct-switch provider owns the physical-port and external VP
namespace. With RTNL and the original WLAN group/VIF serialization
held, bind each reserved VP to the registered netdevice using
`qcom_ppe_ds_vp_bind_netdev()`. Its explicit netdevice-owner lease
must belong to the same original provider and group, and its consumer
must be the netdevice's parent. Partner links of an MLD can bind to
the same netdevice through that original owner.

`qcom_ppe_ds_resolve_netdev()` enumerates all matching original
endpoints, including physical ports, rather than choosing an arbitrary
link. Its generation, node, VDEV, incarnation and VP serial identify
the original allocation; the snapshot is not a forwarding permission
or a reference that remains valid after unlocking. An undersized
output buffer is left untouched. Unregister withdraws the software
binding, not the DMA or hardware ownership, and an old VP token cannot
be rebound. The original owner cannot release its group while another
node retains a binding to it.

Exercise the actual provider implementation against the host fixture:

```sh
uv run --offline --no-project python -B \
  scripts/wave7/host/edma-feature-init/test-ds-provider.py \
  "$KERNEL_DIR/drivers/net/ethernet/qualcomm/ppe" "$TEST_OUTPUT"
```

This includes cross-node MLD ownership, enumeration and capacity,
unregister, stale tokens, retained partner references and abandonment.
For linked provider ABI admission, also require the unnamespaced
GPL-only exports `qcom_ppe_ds_vp_bind_netdev` and
`qcom_ppe_ds_resolve_netdev` when a native consumer uses them.

For a Linux flowtable direction, `qcom_ppe_ds_resolve_flow_endpoints()`
takes the original FLOW_CLS_REPLACE rule and flow block network
namespace. It resolves the exact ingress ifindex using a tracked
netdevice reference and the rule-owned egress redirect, with one
provider lock for both endpoint sets. Both outputs remain untouched on
failure, including when either capacity is too small. Count-only
queries are supported independently on either side. The API does
not acquire RTNL: doing so inside the flow block callback would
invert the block lock against bind/unbind. It retains all MLD link
candidates, does not interpret packet transformations, and does not
grant forwarding authority. The caller must revalidate original
identities and policy before any later hardware publication.

The provider fixture also exercises namespace collisions, original
redirect selection, both MLD directions, all-or-nothing capacity and
reference lifetimes without RTNL. Require the GPL-only
`qcom_ppe_ds_resolve_flow_endpoints` export when using this API.

Endpoint binding does not activate a forwarding rule, change
ordinary Ethernet traffic, select a wireless link or establish a
hardware producer fence. Flow policy and CPU fallback must still be
qualified independently before forwarding through a WLAN VP.

## MPPE indirect flow command ownership

Patch 0521 implements the IPQ5332 indirect table command engine, using the
stock Wave7 SSDK command and result banks. The lookup payload at 0x2006b0
is distinct from the key staging bank at 0x200614. IPv4 3/5-tuple rows are
five/six words, and both IPv6 forms are nine words. Protocol field zero
selects a 3-tuple; nonzero selects a 5-tuple.

The provider mutex serializes both banks. Insertion accepts only inactive
rows. A live provider-bound software ticket identifies every possibly
published command, independently of the wrapping four-bit hardware tag.
Recover with the original request and ticket, never by resubmitting a
possibly executed command. A consumed completion is journaled before
reading the lookup payload. A foreign or multiple completion quarantines
the engine. The caller must retain policy and dependency ownership while
the outcome is unresolved, including on a definite hardware rejection.

No probe-time register operation, valid-bit enable, bulk flush or exported
raw command interface is introduced. This engine is a building block for
the policy owner, not a Linux flowtable or CPU-fallback implementation.

Run the actual applied-source command and fault-injection fixture:

```sh
uv run --offline --no-project python -B \
  scripts/wave7/host/edma-feature-init/test-flow-engine.py \
  "$KERNEL/drivers/net/ethernet/qualcomm/ppe" "$OUTPUT/ppe-flow-engine"
```

The fixture is also included in the default source regressions.

Patch 0522 adds the typed inactive-row encoder. Addresses are explicit
host-order words, most significant first. The encoder validates tuple
shape, resource index widths, protocol and mode-specific fields before
writing the result. It covers the stock bridge, route, NAT, pass, drop
and CPU-redirect encodings without assigning any host or next-hop
resource or enabling a row. The golden fixture words were independently
generated from APPE+MPPE reference bitfield unions and checked against
the stock Wave7 packing routines, not generated by the encoder under test.

Patch 0523 shares the original transaction owner between flow and host
command pairs. Host commands use a separate staging/result address and
a 13-bit entry index with result count starting at bit 18. The typed host
encoder covers IPv4/IPv6 unicast and multicast, including source, group
and VSI fields. The independent register model exercises the extra index
bit without asserting physical table capacity. No second hardware command
owner is introduced; pending publication in either table excludes all new
commands until the original result is joined. Host dependencies still
require an exact retained-resource owner, not simply a successful insert.

Patch 0524 adds the original host dependency owner. The stock MPPE
capacity is 768 base host slots, with widths/alignment 1, 2, 2 and 4 for
IPv4, IPv6, IPv4 multicast and IPv6 multicast respectively. The owner
verifies the direct table is empty before its first allocation after
the provider reset; it neither flushes nor adopts foreign rows. One
exact host key can be shared only if all documented row fields agree,
and every new reference is verified by an indexed hardware readback.
Original reference serials and reset generations prevent stale reuse.
A rejected insertion is followed by a read-only scan of possible key
positions; absence releases the provisional reservation, while possible
unexpected publication preserves the original reference. Final release
verifies and deletes the original row, with the original transaction
journal used for delayed results and interrupted readbacks. Raw host
commands are private to this owner.

Host references must be retained by the future flow policy owner until
the corresponding flow and producer effects have retired. These patches
do not enable forwarding or establish a physical DMA fence.

Patch 0526 extends the same indexed resource owner to the paired ingress
and egress L3 interface tables and the eight MyMAC entries. Both halves
use one interface index and one original masked transaction journal.
Existing port and VSI attachments reserve their original interface and
MAC slots; foreign valid MAC matches are not adopted or duplicated.
MyMAC publication writes its address before setting valid and clears
valid before restoration. Interface MAC bitmaps are derived from exact
retained references, independent of input order or duplicate references.
Next-hop acquisition requires an original L3 reference instead of a
caller-supplied interface index. All dependent rows are revalidated
through the bounded original dependency DAG before index projection.
The owner does not create port/VSI attachments or activate any flow.

Patch 0527 owns inactive flow rows and pins the exact original host,
source L3 and next-hop dependencies. It derives table indices from live
references, checks tuple/VPN identity and aligned MPPE slot spans, and
verifies the original inactive row before projection or deletion.
A rejected insertion is followed by a read-only candidate-key scan,
including inactive entries. The original command journal retains uncertain
publication and retirement; no raw command wrappers remain. Producer and
endpoint policy ownership, auxiliary metadata and flow activation are
separate integration work.

Patch 0528 shares the masked register journal between indexed dependencies
and inactive flow metadata. The original returned flow index owns the
tree/cookie and WiFi QoS fields; stale flow-policer enable/ID bits are
cleared for explicitly unpoliced flows. Capture, installation, verification
and restoration retain the original flow and its pins until definitive
retirement. Unowned bits are preserved; foreign owned bits quarantine the
transaction. Policed flows require an original meter owner, not a numeric ID.
