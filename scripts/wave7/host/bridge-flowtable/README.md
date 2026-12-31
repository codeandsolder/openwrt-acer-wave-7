# Bridge-family flowtable functional gate

This is an isolated functional regression suite for the experimental
[6.18 lab-only patch](../wmi-transport-lifetime/specs/bridge-port-flowtable-lab-only.patch).
It is not a throughput test. No production host or router rules are modified.

Build the dependency-free echo peer in a private build directory using managed
sccache and the installed static musl Rust target:

```sh
sccache rustc --edition=2024 --crate-name wave7_bridge_echo_peer -D warnings \
    --target=x86_64-unknown-linux-musl -C link-self-contained=yes \
    -C target-feature=+crt-static -C linker=rust-lld -O echo-peer.rs \
    -o /path/to/build/echo-peer
```

Run the ordinary-bridge baseline in a disposable guest or an isolated
user/mount/network namespace. Use absolute paths; the test does not require
host root when unprivileged user namespaces are enabled:

```sh
unshare --user --map-root-user --mount --net --propagation private \
    bash -c 'set -eu; mount -t tmpfs -o mode=755 tmpfs /run; bash "$1" baseline "$2"' \
    sh /absolute/path/test-netns.sh /absolute/path/echo-peer
```

On the patched guest (native bridge conntrack, no br_netfilter), run
`bash test-netns.sh accelerated /absolute/path/echo-peer`. This mode **must**
create a real bridge-family flowtable and prove both direction shortcut
traffic using forward counters and the conntrack OFFLOAD flag. A stock kernel
without that feature must fail, not skip or silently run the baseline.
The optional third argument selects one case, e.g. `4-udp-pvid-vlan-change`.

The case matrix (listed by `bash test-netns.sh --list-cases`) verifies exact 512-byte serialized request/reply payloads over
IPv4/IPv6 TCP/UDP with TTL/hop limit 1, plain ports, PVID untagged ports,
VLAN uppers and tagged frames circulating in the bridge (normal-path
fallback). Two additional VLAN topologies send tagged frames via tc egress
and receive them untagged, proving the admission code cannot infer ingress
VLAN identity from the stripped egress header. One uses the PVID, the other
uses VID23 with the same MAC pair present in PVID17. Both must remain on
the normal path. Live changes after 64 verified exchanges test isolation, port
disable, FDB redirection, FDB deletion/unknown-unicast recovery, ruleset
replacement, locked port with missing source FDB, detaching a port and
removing a VLAN. Additional live cases lower egress MTU below the UDP
packet size, switch both ports to another valid PVID without changing the
endpoints, and enable bridge promiscuous mode. FDB deletion and PVID migration
must return the old flow to normal forwarding; promiscuous mode must deliver
both directions to the local bridge input as well as the actual destination.
The blocking cases require no additional packets at the destination, not
merely a missing reply.

`build-guest-kernel.sh` builds an isolated minimal x86_64 guest from a clean
patched source tree using managed sccache, with required config attested.
The actual Wave 7 target still needs a complete ARM kernel/module closure.
Record the path/type/symlink inventory on the original clean, patched source
**before** copying it to the guest build host. Copy the complete tree (excluding
only repository metadata), and the manifest separately. The build rejects
missing or unexpected files and changed link targets, including real linker
script sources named `vmlinux.lds.S`. This gate checks transfer completeness,
not source contents; retain the exact patch and source provenance separately.

```sh
uv run --offline --no-project python -B check-source-inventory.py record \
    /path/to/clean-patched-source /path/to/source-inventory.json
bash build-guest-kernel.sh /path/to/copied-source /path/to/source-inventory.json \
    /path/to/new-kernel-output gcc 6
```

### First functional qualification

The 2026-12-01 20:33 CET managed-GCC 6.18.64 guest completed all 32
baseline and 32 accelerated cases. Eligible UDP flows traversed the ordinary
forwarding chain once per direction during 64 exchanges, and tagged/stripped
tag traffic stayed on the ordinary path. The input hashes and full serial log
are retained on Asus under
`/home/jan/build/wave7/bridge-flowtable-vm-20261201/temporary-580/guest-result`.
This first guest enumerated only one CPU despite QEMU requesting two.
For subsequent runs, ACPI and file locking are required, both guest CPUs must
be online, and endpoint processes are pinned to separate CPUs. Passing these
tests is functional evidence, not a throughput or comprehensive race proof.

### Boot the isolated guest

On the x86_64 build host, with the managed-sccache-built static echo peer:

```sh
bash build-guest-initramfs.sh /path/to/echo-peer /path/to/new-initramfs-dir
bash run-guest-tests.sh /path/to/kernel-output/arch/x86/boot/bzImage \
    /path/to/new-initramfs-dir/initramfs.cpio.gz /path/to/new-result-dir
```

The archive packages the installed native test tools and their ELF loader
closure, without installing anything on the host. The VM has no disk, NIC,
monitor, or shared host filesystem; the kernel must provide the tested
networking features built in. Both baseline and accelerated suites must
complete on serial console, with exactly the case names from the current host
matrix (not just a matching case count). A failed test or a guest panic is a failure even
if QEMU exits successfully. The stock host kernel (modular networking, no
patched bridge flowtable) is a negative boot control, not a qualification
kernel. Archive staging and an isolated chroot VLAN test have been verified;
full patched guest execution remains dependent on the kernel build.
