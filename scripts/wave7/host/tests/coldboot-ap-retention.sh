#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Exercise the exact packaged ucode owners with the retained target runtime.
# Never starts a radio, connects to a host bus, or writes the admitted root.
set -euo pipefail
umask 077
here=$(cd -- "$(dirname -- "$0")" && pwd)
repo=$(git -C "$here" rev-parse --show-toplevel)
[[ $# == 2 ]] || { echo "usage: $0 VERIFIED_RAM_ROOT NEW_RECEIPT" >&2; exit 2; }
root=$(realpath -e "$1")
[[ -d $root && $root != / ]] || exit 2
mkdir -- "$2"
out=$(realpath -e "$2")
printf 'incomplete\n' >"$out/status"
tmp=$(mktemp -d "$out/fixture.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
source_path=package/network/config/wifi-scripts/files/lib/netifd
source_dir="$repo/$source_path"
baseline=0742d38ae2bb2d795ed2d9e7d0e1ffe818f5a277
owner_files=(wireless.uc wireless-device.uc wireless-macaddr.uc)
printf '%s\n' "$baseline" > "$out/original-revision"
for version in candidate original; do
    mkdir -p "$tmp/$version/wireless"
    for file in "${owner_files[@]}"; do
        if [[ $version == original ]]; then
            git -C "$repo" show "$baseline:$source_path/$file" > "$tmp/$version/$file"
        else
            cmp "$source_dir/$file" "$root/lib/netifd/$file"
            cp "$root/lib/netifd/$file" "$tmp/$version/"
        fi
    done
    cp "$root/lib/netifd/utils.uc" "$tmp/$version/"
    cp "$here/coldboot-ap-retention.uc" "$here/coldboot-ap-manager.uc" "$here/coldboot-ap-bus.uc" "$tmp/$version/"
done
(cd "$tmp/original"; sha256sum "${owner_files[@]}") > "$out/original-files.sha256"
touch "$tmp/dt-boolean"
sha256sum "${owner_files[@]/#/$source_dir/}" \
    "${owner_files[@]/#/$root/lib/netifd/}" \
    "$root/lib/netifd/utils.uc" \
    "$root/usr/bin/ucode" "$root/sbin/ubusd" "$root/bin/ubus" \
    "$root/lib/ld-musl-aarch64.so.1" "$root/usr/lib/ucode"/*.so \
    "$here/coldboot-ap-retention.uc" "$here/coldboot-ap-manager.uc" \
    "$here/coldboot-ap-bus.uc" "$here/coldboot-ap-retention.sh" >"$out/inputs.sha256"

sandbox=(bwrap --unshare-all --uid 0 --gid 0 --die-with-parent --new-session
    --ro-bind / / --tmpfs /tmp --tmpfs /run --dir /run/ubus --tmpfs /sys
    --dir /sys/firmware --dir /sys/firmware/devicetree
    --dir /sys/firmware/devicetree/base --dir /sys/firmware/devicetree/base/chosen
    --proc /proc --dev /dev)
dt=(--ro-bind "$tmp/dt-boolean" "/sys/firmware/devicetree/base/chosen/wireless-redox,coldboot-diagnostic")
uc=(qemu-aarch64 "$root/lib/ld-musl-aarch64.so.1" --library-path "$root/lib:$root/usr/lib"
    "$root/usr/bin/ucode" -L "$root/usr/lib/ucode" -L "$root/usr/share/ucode")
for scenario in empty-disabled failure reported-failure second-radio success config-change stop destroy process-death timeout; do
    timeout --kill-after=3s 45s "${sandbox[@]}" "${dt[@]}" -- "${uc[@]}" \
        "$tmp/candidate/coldboot-ap-retention.uc" "$scenario" >"$out/$scenario.log" 2>&1
    rg -Fxq "PASS $scenario" "$out/$scenario.log"
    printf 'PASS %s\n' "$scenario"
done
timeout --kill-after=3s 15s "${sandbox[@]}" "${dt[@]}" -- /bin/bash -c \
    '"$@" failure && "$@" restart-blocked' fixture "${uc[@]}" \
    "$tmp/candidate/coldboot-ap-retention.uc" >"$out/restart.log" 2>&1
rg -Fxq 'PASS restart-blocked' "$out/restart.log"
printf 'PASS restart-blocked\n'

# Compare actual operation order, link calls and complete status with the
# original unmodified package in the absence of the diagnostic DT marker.
for version in original candidate; do
    timeout --kill-after=3s 15s "${sandbox[@]}" -- "${uc[@]}" \
        "$tmp/$version/coldboot-ap-retention.uc" production >"$out/production-$version.log" 2>&1
done
cmp -s "$out/production-original.log" "$out/production-candidate.log"
printf 'PASS exact production lifecycle trace\n'

# Exercise the actual global manager via a private target ubusd and
# original target ubus CLI. Fake services record real bus calls.
cat >"$tmp/manager-run.sh" <<'MANAGER'
#!/usr/bin/env bash
set -euo pipefail
root=$1
fixture=$2
mode=$3
run() {
    qemu-aarch64 "$root/lib/ld-musl-aarch64.so.1" --library-path "$root/lib:$root/usr/lib" "$@"
}
run "$root/sbin/ubusd" -s /var/run/ubus/ubus.sock &
bus=$!
services=
manager=
cleanup() {
    for pid in "$manager" "$services" "$bus"; do
        [[ -z $pid ]] || kill "$pid" 2>/dev/null || true
    done
    wait 2>/dev/null || true
}
trap cleanup EXIT
for _ in {1..50}; do
    [[ ! -S /run/ubus/ubus.sock ]] || break
    kill -0 "$bus"
    sleep .1
done
[[ -S /run/ubus/ubus.sock ]]
run "$root/usr/bin/ucode" -L "$root/usr/lib/ucode" -L "$root/usr/share/ucode" \
    "$fixture/coldboot-ap-bus.uc" &
services=$!
for _ in {1..50}; do
    [[ ! -f /tmp/services-ready ]] || break
    kill -0 "$services"
    sleep .1
done
[[ -f /tmp/services-ready ]]
run "$root/usr/bin/ucode" -L "$root/usr/lib/ucode" -L "$root/usr/share/ucode" \
    "$fixture/coldboot-ap-manager.uc" "$fixture" "$mode" &
manager=$!
if [[ $mode == ordinary ]]; then
    wait "$manager"
    manager=
    sort /tmp/wpad-requests
    cmp -s <(sort /tmp/wpad-requests) <(printf '%s\n' hostapd:config_reset wpa_supplicant:config_reset)
    exit
fi
for _ in {1..50}; do
    [[ ! -f /tmp/manager-ready ]] || break
    kill -0 "$manager"
    sleep .1
done
[[ -f /tmp/manager-ready ]]
run "$root/bin/ubus" list | rg -Fxq network.wireless
for method in up retry down reconf; do
    rc=0
    run "$root/bin/ubus" call network.wireless "$method" '{"device":"radio0"}' \
        >"/tmp/$method.out" 2>"/tmp/$method.err" || rc=$?
    [[ $rc == 250 ]] # The target ubus CLI returns -UBUS_STATUS_PERMISSION_DENIED.
    rg -Fq '(Permission denied)' "/tmp/$method.err"
    printf 'PASS real UBus %s refused\n' "$method"
done
run "$root/bin/ubus" call network.wireless status '{"device":"radio0"}' |
    jq -e '.radio0 | .up == false and .pending == false and .retry_setup_failed == true and
           .coldboot_held_reason == "coldboot attempt already reserved or unavailable"'
touch /tmp/manager-done
wait "$manager"
manager=
[[ ! -e /tmp/wpad-requests ]] # No original service reset, MLD set, or MLD start.
MANAGER
for version in original candidate; do
    timeout --kill-after=3s 20s "${sandbox[@]}" -- /bin/bash "$tmp/manager-run.sh" \
        "$root" "$tmp/$version" ordinary >"$out/manager-ordinary-$version.log" 2>&1
    rg -Fxq 'PASS ordinary manager reset' "$out/manager-ordinary-$version.log"
done
timeout --kill-after=3s 20s "${sandbox[@]}" "${dt[@]}" -- /bin/bash "$tmp/manager-run.sh" \
    "$root" "$tmp/candidate" retained >"$out/manager-retained.log" 2>&1
rg -q '^PASS retained manager:' "$out/manager-retained.log"
printf 'PASS original manager reset and retained restart/UBus denial\n'
sha256sum -c --status "$out/inputs.sha256"
(cd "$tmp/original"; sha256sum -c --status "$out/original-files.sha256")
(cd "$out"; sha256sum inputs.sha256 original-revision original-files.sha256 ./*.log) >"$out/evidence.sha256"
printf 'coldboot-ap-lifecycle-verified\n' >"$out/status"
printf 'WAVE7 COLD-BOOT AP USERSPACE RETENTION PASS (offline, not physical DMA proof)\n'
