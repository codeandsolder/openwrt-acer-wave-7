#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
set -eu
repo=$(git rev-parse --show-toplevel)
base="$repo/target/linux/qualcommbe/ipq53xx/base-files"
. "$base/lib/functions/wave7-native-radio.sh"
[ "$(wave7_native_radio_marker_for_cmdline 'root=/dev/ram0 root=/dev/ubiblock0_2')" = /rom/etc/wave7/native-radio-policy ]
[ "$(wave7_native_radio_marker_for_cmdline 'root=mtd:ubi_rootfs root=/dev/ram0')" = /etc/wave7/native-radio-policy ]
[ "$(wave7_native_radio_marker_for_cmdline 'console=ttyMSM0')" = /rom/etc/wave7/native-radio-policy ]
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
sys="$work/sys"
etc="$work/etc"
marker="$work/rom/etc/wave7/native-radio-policy"
mkdir -p "$(dirname "$marker")"
module=wireless_ath12k_fixture_native
fixture_module=$module
mkdir -p "$sys/bus/platform/devices" "$sys/class/remoteproc" "$sys/module" "$sys/devices" "$sys/firmware/devicetree/base/soc@0" "$etc/modules.d" "$etc/modules-boot.d"
dt="$sys/firmware/devicetree/base/soc@0"
root="$dt/remoteproc@d100000"
mkdir -p "$root/remoteproc-pd1" "$root/remoteproc-pd2"
pd1="$root/remoteproc-pd1"
pd2="$root/remoteproc-pd2"
printf 'qcom,ipq5332-q6-mpd\000' > "$root/compatible"
printf 'qcom,ipq5332-wcss-ahb-mpd\000' > "$pd1/compatible"
printf 'qcom,ipq5332-wcss-pcie-mpd\000' > "$pd2/compatible"
printf '\000\000\000\044' > "$pd1/phandle"
printf '\000\000\001\044' > "$pd2/phandle"
for name in ipq qcn; do
    mkdir -p "$dt/$name" "$sys/devices/$name"
    ln -s "$dt/$name" "$sys/devices/$name/of_node"
    ln -s "$sys/devices/$name" "$sys/bus/platform/devices/$name"
done
printf 'qcom,ipq5332-wifi\000' > "$dt/ipq/compatible"
printf 'qcom,qcn6432-wifi\000' > "$dt/qcn/compatible"
printf '\000\000\000\123' > "$dt/qcn/qcom,board_id"
mkdir -p "$sys/module/firmware_class/parameters" "$work/lib/firmware/ath12k/QCN6432/hw1.0"
: > "$sys/module/firmware_class/parameters/path"
firmware="$work/lib/firmware"
bdf=QCN6432/hw1.0/board.bin
printf '5 GHz fixture' > "$firmware/ath12k/$bdf"
(cd "$firmware/ath12k" && sha256sum "$bdf") > "${marker%/*}/native-radio-firmware-5g.sha256"
printf '6 GHz fixture' > "$firmware/ath12k/$bdf"
(cd "$firmware/ath12k" && sha256sum "$bdf") > "${marker%/*}/native-radio-firmware-6g.sha256"
printf '5 GHz fixture' > "$firmware/ath12k/$bdf"
release=$(uname -r)
mkdir -p "$work/rom/lib/modules/$release" "$work/lib/modules/$release" "$work/rom/lib/firmware"
printf 'native module fixture' > "$work/rom/lib/modules/$release/$module.ko"
printf 'transport fixture' > "$work/rom/lib/modules/$release/qrtr.ko"
printf 'builtin fixture' > "$work/rom/lib/modules/$release/modules.builtin"
cp "$work/rom/lib/modules/$release/"* "$work/lib/modules/$release/"
printf 'regulatory fixture' > "$work/rom/lib/firmware/regulatory.db"
printf 'signature fixture' > "$work/rom/lib/firmware/regulatory.db.p7s"
cp "$work/rom/lib/firmware/regulatory.db"* "$firmware/"
cp "$pd1/phandle" "$dt/ipq/qcom,rproc"
cp "$pd2/phandle" "$dt/qcn/qcom,rproc"
# Deliberately nonconsecutive, reordered numbers, and unrelated processor.
make_proc() {
    local id="$1" node="$2"
    mkdir -p "$sys/devices/rproc-$id/remoteproc$id"
    ln -s "$node" "$sys/devices/rproc-$id/of_node"
    ln -s "$sys/devices/rproc-$id" "$sys/devices/rproc-$id/remoteproc$id/device"
    ln -s "$sys/devices/rproc-$id/remoteproc$id" "$sys/class/remoteproc/remoteproc$id"
    printf 'offline\n' > "$sys/class/remoteproc/remoteproc$id/state"
}
make_proc 11 "$pd1"
make_proc 3 "$pd2"
make_proc 17 "$root"

# Late diagnostic policy with real offline platform/remoteproc identities.
# Only the network and mount syscalls are replaced; never touch host sysfs.
(
    diagnostic="$work/coldboot-policy"
    mkdir "$diagnostic"
    cold_marker="$diagnostic/native-radio-policy"
    cmdline='root=/dev/ram0 rdinit=/init panic=0 wave7.coldboot=1 ubi.no_autoattach=1'
    printf '%s\n' 'wireless_ath12k_coldboot_native separate' > "$cold_marker"
    printf '3\n' > "$diagnostic/panic"
    touch "$diagnostic/ready"
    rw_mount='12 1 0:4 / /sys rw,nosuid,nodev - sysfs sysfs rw'
    ro_mount='12 1 0:4 / /sys ro,nosuid,nodev,noexec - sysfs sysfs ro'
    printf '%s\n' "$rw_mount" > "$diagnostic/mountinfo"
    address=''
    mount_result=success
    ip() { printf '%s' "$address"; }
    mount() {
        case "$mount_result" in
            failure) return 1 ;;
            ineffective) return 0 ;;
            success) printf '%s\n' "$ro_mount" > "$diagnostic/mountinfo" ;;
            *) return 1 ;;
        esac
    }
    seal() {
        wave7_native_coldboot_seal "$cold_marker" "$cmdline" "$sys" "$diagnostic/panic" \
            "$diagnostic/ready" "$diagnostic/hard-pid" "$diagnostic/mountinfo" "$diagnostic/attempt"
    }
    deny() { if seal; then echo 'unexpected diagnostic seal' >&2; exit 1; fi; }
    # Wired devices and an assigned address must exist before any write.
    deny
    mkdir -p "$sys/class/net/lan" "$sys/class/net/br-lan"
    deny
    [ "$(cat "$diagnostic/panic")" = 3 ]
    [ "$(cat "$diagnostic/mountinfo")" = "$rw_mount" ]
    address='7: br-lan inet 192.0.2.1/24 scope global br-lan'

    # Refuse the exact original provider until all three processors are sealed.
    driver="$sys/bus/platform/drivers/qcom-q6-mpd"
    deny
    mkdir -p "$driver"
    for id in 3 11 17; do
        proc="$sys/class/remoteproc/remoteproc$id"
        printf 'disabled\n' > "$proc/recovery"
        printf 'enabled\n' > "$proc/coredump"
        printf 'fixture.mdt\n' > "$proc/firmware"
        chmod 0444 "$proc/recovery" "$proc/coredump" "$proc/firmware" "$proc/state"
    done
    proc="$sys/class/remoteproc/remoteproc3"
    for control in bind unbind; do
        touch "$driver/$control"
        deny
        rm "$driver/$control"
    done
    touch "$proc/dev"
    deny
    rm "$proc/dev"
    for attr in recovery coredump firmware state; do
        chmod 0644 "$proc/$attr"
        deny
        chmod 0444 "$proc/$attr"
    done
    chmod 0644 "$proc/recovery"
    printf 'enabled\n' > "$proc/recovery"
    chmod 0444 "$proc/recovery"
    deny
    chmod 0644 "$proc/recovery"
    printf 'disabled\n' > "$proc/recovery"
    chmod 0444 "$proc/recovery"
    [ "$(cat "$diagnostic/panic")" = 3 ]
    [ "$(cat "$diagnostic/mountinfo")" = "$rw_mount" ]

    # Never prepare an image with an exposed radio or an active watchdog.
    chmod 0644 "$proc/state"
    printf 'running\n' > "$proc/state"
    chmod 0444 "$proc/state"
    deny
    chmod 0644 "$proc/state"
    printf 'offline\n' > "$proc/state"
    chmod 0444 "$proc/state"
    touch "$diagnostic/hard-pid"
    deny
    rm "$diagnostic/hard-pid"
    [ "$(cat "$diagnostic/panic")" = 3 ]
    mount_result=failure
    deny
    mount_result=ineffective
    deny
    [ "$(cat "$diagnostic/panic")" = 0 ]
    [ "$(cat "$diagnostic/mountinfo")" = "$rw_mount" ]
    # A successful seal does not reserve the independently supervised attempt.
    mount_result=success
    seal
    [ "$(cat "$diagnostic/mountinfo")" = "$ro_mount" ]
    [ ! -e "$diagnostic/attempt" ]
    # A second service invocation after exposure must not alter runtime policy.
    mkdir "$diagnostic/attempt"
    printf '3\n' > "$diagnostic/panic"
    deny
    [ "$(cat "$diagnostic/panic")" = 3 ]
    for id in 3 11 17; do
        chmod 0644 "$sys/class/remoteproc/remoteproc$id/state"
    done
)
mkdir -p "$dt/unrelated"
printf 'unrelated,processor\000' > "$dt/unrelated/compatible"
make_proc 1 "$dt/unrelated"
printf 'running\n' > "$sys/class/remoteproc/remoteproc1/state"
printf '%s separate\n' "$module" > "$marker"
reject() {
    if "$@"; then
        printf 'Unexpected acceptance: %s\n' "$*" >&2
        exit 1
    fi
}
guard() { wave7_native_radio_guard "$marker" "$sys" "$etc" "$1"; }
guard offline
reject guard running
for bad in ath12k_wifi7 wireless_production_test wireless_genl_probe wireless_native_netdev_test wireless_redox_probe wireless_mt7925_probe wireless_unknown 'wireless_bad name' 'wireless_/path' wireless_; do
    printf '%s separate\n' "$bad" > "$marker"
    reject guard offline
done
printf '%s separate\nextra' "$module" > "$marker"
reject guard offline
printf '%s separate' "$module" > "$marker"
reject guard offline
printf '%s separate\n' "$module" > "$marker"
mv "$marker" "$work/real-marker"
ln -s "$work/real-marker" "$marker"
wave7_native_radio_selected "$marker"
reject guard offline
rm "$marker"
mv "$work/real-marker" "$marker"
printf 'qrtr\n# %s\n' "$module" > "$etc/modules.d/10-transport"
guard offline
printf '%s debug=1\n' "$module" > "$etc/modules-boot.d/20-radio"
reject guard offline
for competing in ath12k-wifi7 wireless-redox-probe wireless-mt7925-probe wireless-future-native; do
    printf '%s\n' "$competing" > "$etc/modules-boot.d/20-radio"
    reject guard offline
done
rm "$etc/modules-boot.d/20-radio"
mkdir "$sys/module/cfg80211"
reject guard offline
rmdir "$sys/module/cfg80211"
for competing in wireless_redox_probe wireless_mt7925_probe wireless_future_native; do
    mkdir "$sys/module/$competing"
    reject guard offline
    rmdir "$sys/module/$competing"
done
mkdir "$sys/module/$module"
reject guard offline
rmdir "$sys/module/$module"
mkdir "$sys/class/ieee80211"
reject guard offline
rmdir "$sys/class/ieee80211"
printf 'running\n' > "$sys/class/remoteproc/remoteproc17/state"
reject guard offline
printf 'offline\n' > "$sys/class/remoteproc/remoteproc17/state"
cp "$pd2/phandle" "$dt/ipq/qcom,rproc"
reject guard offline
cp "$pd1/phandle" "$dt/ipq/qcom,rproc"
make_proc 25 "$pd1"
reject guard offline
rm "$sys/class/remoteproc/remoteproc25"
guard offline

# Only real module ownership and a PHY under each original radio may
# satisfy the native policy. A fake successful modprobe is insufficient.
iw() { cat "$work/iw-report"; }
sleep() { :; }
modprobe() {
    printf '%s\n' "$1" >> "$work/modprobe"
    [ "$1" = "$fixture_module" ] || return 1
    [ -e "$work/probe-succeeds" ] || return 1
    [ -e "$work/probe-registers" ] || return 0
    mkdir -p "$sys/module/$module" "$sys/devices/driver" "$sys/class/ieee80211"
    ln -s "$sys/module/$module" "$sys/devices/driver/module"
    for name in ipq qcn; do
        ln -s "$sys/devices/driver" "$sys/devices/$name/driver"
        mkdir -p "$sys/devices/$name/ieee80211/phy-$name"
        phy="$sys/devices/$name/ieee80211/phy-$name"
        ln -s "$sys/devices/$name" "$phy/device"
        printf 'phy-%s\n' "$name" > "$phy/name"
        ln -s "$phy" "$sys/class/ieee80211/phy-$name"
    done
    for id in 11 3 17; do printf 'running\n' > "$sys/class/remoteproc/remoteproc$id/state"; done
    printf 'Wiphy phy-ipq\n\tBands:\nWiphy phy-qcn\n' > "$work/iw-report"
}
# Invalid policy must not claim to have attempted loading the module.
printf 'wireless_production_test separate\n' > "$marker"
reject wave7_native_radio_start "$marker" "$sys" "$etc" "$work/load.log" "$work/attempted"
[ ! -e "$work/attempted" ] && [ ! -e "$work/modprobe" ]
printf '%s separate\n' "$module" > "$marker"
# A matching release and policy do not authorize a shadowed module,
# dependency, or regulatory pair. Every rejection precedes modprobe.
payload() { wave7_native_radio_payload_guard "$marker" "$etc" "$release" "$module"; }
payload
for file in "$module.ko" qrtr.ko modules.builtin; do
    printf changed >> "$work/lib/modules/$release/$file"
    reject payload
    reject wave7_native_radio_start "$marker" "$sys" "$etc" "$work/load.log" "$work/attempted"
    cp "$work/rom/lib/modules/$release/$file" "$work/lib/modules/$release/$file"
done
printf extra > "$work/lib/modules/$release/extra.ko"
reject payload
rm "$work/lib/modules/$release/extra.ko"
rm "$work/lib/modules/$release/qrtr.ko"
reject payload
ln -s "$work/rom/lib/modules/$release/qrtr.ko" "$work/lib/modules/$release/qrtr.ko"
reject payload
rm "$work/lib/modules/$release/qrtr.ko"
cp "$work/rom/lib/modules/$release/qrtr.ko" "$work/lib/modules/$release/"
for name in regulatory.db regulatory.db.p7s; do
    printf changed >> "$firmware/$name"
    reject payload
    reject wave7_native_radio_start "$marker" "$sys" "$etc" "$work/load.log" "$work/attempted"
    cp "$work/rom/lib/firmware/$name" "$firmware/$name"
    for dir in "updates/$release" updates "$release"; do
        mkdir -p "$firmware/$dir"
        cp "$firmware/$name" "$firmware/$dir/$name"
        reject payload
        rm "$firmware/$dir/$name"
    done
done
payload
[ ! -e "$work/attempted" ] && [ ! -e "$work/modprobe" ]
# The RAM image compares against its own root, not /rom.
mkdir -p "$etc/wave7"
cp "$marker" "$etc/wave7/native-radio-policy"
wave7_native_radio_payload_guard "$etc/wave7/native-radio-policy" "$etc" "$release" "$module"
# Exercise the exact post-mount preinit gate against the same physical
# identity and payload fixtures. Readiness is published only on success.
watch="$base/lib/preinit/05_wave7_firstboot_watchdog"
eval "$(sed -n '/^wave7_firstboot_nand_root_ready() {/,/^}/p' "$watch")"
# Feed mount evidence through the real NAND predicate without root access.
mkdir -p "$sys/class/block/ubiblock0_2"
printf '254:2\n' > "$sys/class/block/ubiblock0_2/dev"
printf 'root=/dev/ram0 root=/dev/ubiblock0_2\n' > "$work/cmdline"
cat > "$work/mountinfo" <<'MOUNTS'
27 24 254:2 / /rom ro,relatime - squashfs /dev/root ro
28 24 0:19 / /overlay rw,relatime - ubifs ubi1:openwrt_data rw
MOUNTS
wave7_native_boot_selected=1
wave7_firstboot_nand_root_ready "$work/cmdline" "$sys" "$work/mountinfo"
printf 'root=/dev/ubiblock0_2 root=/dev/ram0\n' > "$work/ram-cmdline"
wave7_firstboot_nand_root_ready "$work/ram-cmdline" "$sys" "$work/no-mountinfo"
printf 'root=/unexpected\n' > "$work/invalid-cmdline"
reject wave7_firstboot_nand_root_ready "$work/invalid-cmdline" "$sys" "$work/mountinfo"
sed 's/254:2/254:3/' "$work/mountinfo" > "$work/wrong-root"
reject wave7_firstboot_nand_root_ready "$work/cmdline" "$sys" "$work/wrong-root"
sed 's/ubi1:openwrt_data/ubi1:rootfs_data/' "$work/mountinfo" > "$work/wrong-root"
reject wave7_firstboot_nand_root_ready "$work/cmdline" "$sys" "$work/wrong-root"
# Retain the actual predicate while binding the test's read-only paths.
eval "$(sed -n '/^wave7_firstboot_nand_root_ready() {/,/^}/p' "$watch" | sed '1s/wave7_firstboot_nand_root_ready/fixture_nand_root_ready/')"
wave7_firstboot_nand_root_ready() { fixture_nand_root_ready "$work/cmdline" "$sys" "$work/mountinfo"; }
boot_hook_add() { :; }
. "$base/lib/preinit/81_wave7_native_payload"
preinit_receipt="$work/native-preflight-ready"
preinit_gate() { wave7_firstboot_native_payload_gate "$marker" "$etc" "$release" "$preinit_receipt"; }
# A not-yet-registered physical provider cannot block early services.
mv "$sys/class/remoteproc" "$work/saved-remoteproc"
preinit_gate
[ -f "$preinit_receipt" ]
reject wave7_native_radio_preflight "$marker" "$sys" "$etc" "$release"
[ ! -e "$work/modprobe" ]
mv "$work/saved-remoteproc" "$sys/class/remoteproc"
rm "$preinit_receipt"
printf '%s\n' "$module" > "$etc/modules.d/90-stale"
reject preinit_gate
[ ! -e "$preinit_receipt" ]
rm "$etc/modules.d/90-stale"
printf changed >> "$work/lib/modules/$release/qrtr.ko"
reject preinit_gate
[ ! -e "$preinit_receipt" ]
cp "$work/rom/lib/modules/$release/qrtr.ko" "$work/lib/modules/$release/"
mv "$work/mountinfo" "$work/saved-mountinfo"
reject preinit_gate
[ ! -e "$preinit_receipt" ]
mv "$work/saved-mountinfo" "$work/mountinfo"
mv "$marker" "$work/saved-marker"
reject preinit_gate
[ ! -e "$preinit_receipt" ]
# Stock path never invokes the native gate or creates a native receipt.
wave7_native_boot_selected=0
preinit_gate
[ ! -e "$preinit_receipt" ]
wave7_native_boot_selected=1
mv "$work/saved-marker" "$marker"
preinit_gate
[ -f "$preinit_receipt" ]
eval "$(sed -n '/^wave7_firstboot_wait_native_preflight() {/,/^}/p' "$watch")"
wave7_firstboot_wait_native_preflight "$preinit_receipt"
rm "$preinit_receipt"
reject wave7_firstboot_wait_native_preflight "$preinit_receipt"
ln -s "$marker" "$preinit_receipt"
reject wave7_firstboot_wait_native_preflight "$preinit_receipt"
rm "$preinit_receipt"
wave7_native_boot_selected=0
# Reject stale live calibration before the sole explicit module load.
printf '\000\000\000\221' > "$dt/qcn/qcom,board_id"
reject wave7_native_radio_start "$marker" "$sys" "$etc" "$work/load.log" "$work/attempted"
[ ! -e "$work/attempted" ] && [ ! -e "$work/modprobe" ]
printf '6 GHz fixture' > "$firmware/ath12k/$bdf"
wave7_native_radio_firmware_guard "$marker" "$sys" "$firmware" "$(uname -r)"
printf '\000\000\000\123' > "$dt/qcn/qcom,board_id"
printf '5 GHz fixture' > "$firmware/ath12k/$bdf"
for override in "updates/$(uname -r)" updates "$(uname -r)"; do
    mkdir -p "$firmware/$override/ath12k"
    reject wave7_native_radio_start "$marker" "$sys" "$etc" "$work/load.log" "$work/attempted"
    rmdir "$firmware/$override/ath12k"
done
printf '/other\n' > "$sys/module/firmware_class/parameters/path"
reject wave7_native_radio_start "$marker" "$sys" "$etc" "$work/load.log" "$work/attempted"
: > "$sys/module/firmware_class/parameters/path"
ln -s "$bdf" "$firmware/ath12k/extra"
reject wave7_native_radio_start "$marker" "$sys" "$etc" "$work/load.log" "$work/attempted"
rm "$firmware/ath12k/extra"
[ ! -e "$work/attempted" ] && [ ! -e "$work/modprobe" ]
reject wave7_native_radio_start "$marker" "$sys" "$etc" "$work/load.log" "$work/attempted"
[ -e "$work/attempted" ]
[ "$(wc -l < "$work/modprobe")" -eq 1 ]
touch "$work/probe-succeeds"
reject wave7_native_radio_start "$marker" "$sys" "$etc" "$work/load.log" "$work/attempted"
[ "$(wc -l < "$work/modprobe")" -eq 2 ]
touch "$work/probe-registers"
wave7_native_radio_start "$marker" "$sys" "$etc" "$work/load.log" "$work/attempted"
[ "$(wc -l < "$work/modprobe")" -eq 3 ]
guard running
reject guard offline
reject wave7_native_radio_start "$marker" "$sys" "$etc" "$work/load.log" "$work/attempted"
[ "$(wc -l < "$work/modprobe")" -eq 3 ]
# PHY count is not proof of two physical owners.
phy="$sys/class/ieee80211/phy-qcn"
rm "$phy/device"
ln -s "$sys/devices/ipq" "$phy/device"
reject guard running
rm "$phy/device"
ln -s "$sys/devices/qcn" "$phy/device"
printf 'Wiphy phy-ipq\nWiphy phy-other\n' > "$work/iw-report"
reject guard running
printf 'Wiphy phy-ipq\nWiphy phy-qcn\nWiphy phy-other\n' > "$work/iw-report"
reject guard running
printf 'Wiphy phy-ipq\nWiphy phy-qcn\n' > "$work/iw-report"
guard running
# Every projected PHY must belong to exactly one physical radio, and
# neither radio may publish an extra PHY during this separate layout.
extra="$sys/devices/ipq/ieee80211/phy-duplicate"
mkdir "$extra"
ln -s "$sys/devices/ipq" "$extra/device"
printf 'phy-duplicate\n' > "$extra/name"
ln -s "$extra" "$sys/class/ieee80211/phy-duplicate"
printf 'Wiphy phy-ipq\nWiphy phy-qcn\nWiphy phy-duplicate\n' > "$work/iw-report"
reject guard running
rm "$sys/class/ieee80211/phy-duplicate"
printf 'Wiphy phy-ipq\nWiphy phy-qcn\n' > "$work/iw-report"
mkdir "$sys/module/wireless_future_native"
reject guard running
rmdir "$sys/module/wireless_future_native"
guard running
printf 'crashed\n' > "$sys/class/remoteproc/remoteproc3/state"
reject guard running
printf 'running\n' > "$sys/class/remoteproc/remoteproc3/state"
rm "$sys/devices/driver/module"
mkdir "$sys/module/other"
ln -s "$sys/module/other" "$sys/devices/driver/module"
reject guard running
rm "$sys/devices/driver/module"
ln -s "$sys/module/$module" "$sys/devices/driver/module"
guard running

# A group is not an implicit fallback for a missing separate PHY. Only
# the explicit image policy and two distinct qualified radio records allow
# the one-wiphy layout; original physical bindings and UserPDs remain live.
rm "$sys/class/ieee80211/phy-qcn"
printf 'Wiphy phy-ipq\n\tSupported wiphy radios:\n\t\t* Idx 0:\n\t\t\tFrequency Range: 2400 MHz - 2500 MHz\n\t\t* Idx 1:\n\t\t\tFrequency Range: 5925 MHz - 7125 MHz\n' > "$work/group-report"
cp "$work/group-report" "$work/iw-report"
reject guard running
printf '%s group\n' "$module" > "$marker"
guard running
sed 's/Idx 1:/Idx 0:/' "$work/group-report" > "$work/iw-report"
reject guard running
sed '/5925 MHz/d' "$work/group-report" > "$work/iw-report"
reject guard running
sed 's/5925 MHz - 7125 MHz/7125 MHz - 5925 MHz/' "$work/group-report" > "$work/iw-report"
reject guard running
sed 's/5925 MHz - 7125 MHz/<failed to parse>/' "$work/group-report" > "$work/iw-report"
reject guard running
cp "$work/group-report" "$work/iw-report"
printf 'offline\n' > "$sys/class/remoteproc/remoteproc3/state"
reject guard running
printf 'running\n' > "$sys/class/remoteproc/remoteproc3/state"
guard running
printf '%s unknown\n' "$module" > "$marker"
reject guard running
printf '%s group extra\n' "$module" > "$marker"
reject guard running
printf '%s group\n' "$module" > "$marker"

# The independent late-init fallback must refuse LAN-only native boot
# acceptance, even if the primary preinit watchdog was not armed.
fallback=$(sed -n '/^wave7_firstboot_link_ready() {/,/^}/p' "$base/etc/init.d/wave7-firstboot-failsafe")
eval "$fallback"
fixture_marker=$marker
wave7_native_radio_marker() { printf '%s\n' "$fixture_marker"; }
ip() { touch "$work/unexpected-ip"; return 0; }
ping() { touch "$work/unexpected-ping"; return 0; }
reject wave7_firstboot_link_ready
[ ! -e "$work/unexpected-ip" ] && [ ! -e "$work/unexpected-ping" ]
watch="$base/lib/preinit/05_wave7_firstboot_watchdog"
# Exercise the exact hard-watchdog acceptance dispatch. Native selection
# must return without even calling the potentially blocking acceptance.
eval "$(sed -n '/^wave7_firstboot_stock_accept_link() {/,/^}/p' "$watch")"
# shellcheck disable=SC2329 # called by the extracted watchdog function
wave7_firstboot_accept_link() { touch "$work/accepted"; return 0; }
reject wave7_firstboot_stock_accept_link
[ ! -e "$work/accepted" ]
mv "$fixture_marker" "$work/saved-policy"
wave7_native_boot_selected=1
reject wave7_firstboot_stock_accept_link
[ ! -e "$work/accepted" ]
wave7_native_boot_selected=0
wave7_firstboot_stock_accept_link
[ -e "$work/accepted" ]
mv "$work/saved-policy" "$fixture_marker"
# One native acceptance owner retries a transient link failure, then
# returns promptly on the first successful complete acceptance.
eval "$(sed -n '/^wave7_firstboot_native_accept_loop() {/,/^}/p' "$watch")"
attempts=0
# shellcheck disable=SC2329 # called by the extracted acceptance loop
wave7_firstboot_accept_link() {
    attempts=$((attempts + 1))
    [ "$attempts" -ge 3 ]
}
wave7_firstboot_native_accept_loop
[ "$attempts" -eq 3 ]
attempts=0
# shellcheck disable=SC2329 # called by the extracted acceptance loop
wave7_firstboot_accept_link() {
    attempts=$((attempts + 1))
    return 1
}
reject wave7_firstboot_native_accept_loop
[ "$attempts" -eq 45 ]
sh -n "$base/lib/preinit/05_wave7_firstboot_watchdog"
sh -n "$base/lib/preinit/81_wave7_native_payload"
sh -n "$base/etc/init.d/wave7-firstboot-failsafe"
# Image-assembly guard: structural fixtures, not a radio or ELF test.
(
    umask 022
    root="$work/service"
    guard="$repo/scripts/wave7/verify-service-root.sh"
    mkdir -p "$root/bin" "$root/sbin" "$root/lib" "$root/usr/lib" "$root/etc"
    touch "$root/etc/passwd" "$root/etc/group" "$root/bin/ubus" "$root/sbin/ubusd"
    chmod 0755 "$root/bin/ubus" "$root/sbin/ubusd"
    "$guard" "$root"
    # A root-only binary directory prevents exec after the uid change.
    chmod 0700 "$root/sbin"
    reject "$guard" "$root"
    chmod 0755 "$root/sbin"
    # A daemon can open its socket and still reject procd's connection.
    for path in passwd group; do
        chmod 0600 "$root/etc/$path"
        reject "$guard" "$root"
        chmod 0644 "$root/etc/$path"
    done
    "$guard" "$root"
)
image="$work/image"
guard_image="$repo/scripts/wave7/verify-native-radio-image.sh"
mkdir -p "$image/etc/wave7" "$image/etc/modules.d" "$image/etc/modules-boot.d" "$image/lib/modules/6.18.64"
printf '%s\n' 'wireless_ath12k_native separate' > "$image/etc/wave7/native-radio-policy"
# Use the actual target boot owners in the otherwise structural image.
for path in lib/functions/wave7-native-radio.sh \
    lib/preinit/05_wave7_firstboot_watchdog \
    lib/preinit/81_wave7_native_payload etc/init.d/wave7-firstboot-failsafe; do
    mkdir -p "$image/$(dirname "$path")"
    cp "$base/$path" "$image/$path"
done
moddir="$image/lib/modules/6.18.64"
reject "$guard_image" "$image"
printf 'fixture' > "$moddir/wireless_ath12k_native.ko"
reject "$guard_image" "$image"
for band in 5g 6g; do
    "$repo/scripts/wave7/stage-firmware.sh" manifest "$band" > "$image/etc/wave7/native-radio-firmware-$band.sha256"
done
reject "$guard_image" "$image"
mkdir -p "$image/lib/firmware"
cp "$work/rom/lib/firmware/regulatory.db"* "$image/lib/firmware/"
"$guard_image" "$image"
# The image builder must reject precisely the payload shapes which the
# actual boot guard cannot use, even before producing either FIT.
for path in lib/functions/wave7-native-radio.sh \
    lib/preinit/05_wave7_firstboot_watchdog \
    lib/preinit/81_wave7_native_payload etc/init.d/wave7-firstboot-failsafe; do
    mv "$image/$path" "$work/saved-owner"
    reject "$guard_image" "$image"
    ln -s "$work/saved-owner" "$image/$path"
    reject "$guard_image" "$image"
    rm "$image/$path"
    cp "$work/saved-owner" "$image/$path"
    printf changed >> "$image/$path"
    reject "$guard_image" "$image"
    mv "$work/saved-owner" "$image/$path"
done
mv "$image/lib/firmware/regulatory.db.p7s" "$work/signature"
reject "$guard_image" "$image"
mv "$work/signature" "$image/lib/firmware/regulatory.db.p7s"
ln -s wireless_ath12k_native.ko "$moddir/qrtr.ko"
reject "$guard_image" "$image"
rm "$moddir/qrtr.ko"
mkdir "$image/lib/firmware/updates"
cp "$image/lib/firmware/regulatory.db" "$image/lib/firmware/updates/"
reject "$guard_image" "$image"
rm "$image/lib/firmware/updates/regulatory.db"
printf 'changed\n' >> "$image/etc/wave7/native-radio-firmware-6g.sha256"
reject "$guard_image" "$image"
"$repo/scripts/wave7/stage-firmware.sh" manifest 6g > "$image/etc/wave7/native-radio-firmware-6g.sha256"
for bad in ath12k cfg80211 mac80211 wireless_production_test wireless_genl_probe wireless_redox_probe wireless_mt7925_probe wireless_future_native; do
    printf fixture > "$moddir/$bad.ko"
    reject "$guard_image" "$image"
    rm "$moddir/$bad.ko"
done
mkdir "$moddir/nested"
for bad in wireless-future-native ath12k-wifi7 wireless_ath12k_native; do
    printf fixture > "$moddir/nested/$bad.ko"
    reject "$guard_image" "$image"
    rm "$moddir/nested/$bad.ko"
done
printf 'fixture' > "$moddir/wireless_ath12k_native.ko.zst"
reject "$guard_image" "$image"
rm "$moddir/wireless_ath12k_native.ko.zst"
mv "$moddir/wireless_ath12k_native.ko" "$moddir/wireless_ath12k_native.ko.zst"
reject "$guard_image" "$image"
mv "$moddir/wireless_ath12k_native.ko.zst" "$moddir/wireless_ath12k_native.ko"
for dir in modules.d modules-boot.d; do
    printf 'wireless-ath12k-native\n' > "$image/etc/$dir/90-bad"
    reject "$guard_image" "$image"
    rm "$image/etc/$dir/90-bad"
done
printf '%s\n' 'wireless_ath12k_native group' > "$image/etc/wave7/native-radio-policy"
reject "$guard_image" "$image"
printf '%s\n' 'wireless_ath12k_native separate' > "$image/etc/wave7/native-radio-policy"
"$guard_image" "$image"
echo 'WAVE7_NATIVE_RADIO_BOOT_POLICY_PASS'
