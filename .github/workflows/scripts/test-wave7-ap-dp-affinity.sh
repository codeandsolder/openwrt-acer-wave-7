#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Exercise only synthetic sysfs/procfs paths. The write stub models GICv2
# selecting the first available CPU in the configured mask.
set -eu
repo=$(cd "${0%/*}/../../.." && pwd)
# shellcheck source=../../../package/kernel/wireless-redox/files/wave7-native-ap.sh
. "$repo/package/kernel/wireless-redox/files/wave7-native-ap.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sys="$work/sys"
proc="$work/proc"
fixture_cpu="$sys/devices/system/cpu"
etc="$work/etc"
setting="$etc/wave7/native-ap-dp-affinity"
fixture_tx="$proc/irq/93"
fixture_rx="$proc/irq/17"
tx_role=wireless-redox-dp-ipq5332-tx0
rx_role=wireless-redox-dp-ipq5332-rx0

make_irq() {
    mkdir -p "$sys/kernel/irq/$1" "$proc/irq/$1"
    printf '%s\n' "$2" > "$sys/kernel/irq/$1/actions"
    printf 'edge\n' > "$sys/kernel/irq/$1/type"
    printf '00000000\n' > "$proc/irq/$1/affinity_hint"
    irq_state "$proc/irq/$1" 0-3 0
}

irq_state() {
    printf '%s\n' "$2" > "$1/smp_affinity_list"
    printf '%s\n' "$3" > "$1/effective_affinity_list"
}

fixture() {
    rm -rf "$sys" "$proc" "$etc"
    mkdir -p "$fixture_cpu" "$proc/self" "$etc/wave7" "$etc/init.d"
    for mask in possible present online; do printf '0-3\n' > "$fixture_cpu/$mask"; done
    printf '\n' > "$fixture_cpu/isolated"
    printf 'root=/dev/ram0 wave7.coldboot=1\n' > "$proc/cmdline"
    printf '21 20 0:4 / /sys ro - sysfs sysfs ro\n' > "$proc/self/mountinfo"
    make_irq 93 "$tx_role"
    make_irq 17 "$rx_role"
    make_irq 57 wireless-redox-dp-ipq5332-rx1
    printf '0000000f\n' > "$proc/irq/default_smp_affinity"
    cp "$repo/package/kernel/wireless-redox/files/native-ap-dp-affinity" "$setting"
    : > "$work/writes"
    mode=regular
    irqbalance=inactive
}

pidof() {
    [ "$1" = irqbalance ] && [ "$irqbalance" = active ]
}

# Exercise the installed writer before replacing it with the GIC model.
fixture
for target in 1 2 0-3; do
    wave7_native_ap_dp_write "$fixture_tx" "$target"
    printf '%s\n' "$target" | cmp - "$fixture_tx/smp_affinity_list"
done
if wave7_native_ap_dp_write "$fixture_tx" 3; then exit 1; fi
printf '0-3\n' | cmp - "$fixture_tx/smp_affinity_list"

wave7_native_ap_dp_write() {
    printf '%s %s\n' "${1##*/}" "$2" >> "$work/writes"
    case "$mode:${1##*/}:$2" in
        fail-first:93:1|fail-second:17:2) return 1 ;;
        bad-effective:17:2) irq_state "$1" 2 0; return 0 ;;
        admin-change:17:2) irq_state "$fixture_tx" 3 3 ;;
        policy-change:93:1) printf '0-2\n' > "$fixture_cpu/online" ;;
        hint-change:93:1) printf '2\n' > "$fixture_rx/affinity_hint" ;;
        reject-restore:17:2) return 1 ;;
        reject-restore:93:0-3) return 1 ;;
    esac
    irq_state "$1" "$2" "${2%[-]*}"
}

apply() {
    wave7_native_ap_dp_affinity "$sys" "$proc" "$setting" > "$work/result"
    [ "$(wave7_native_ap_dp_state "$proc/irq/57")" = 0-3:0 ]
}

no_writes() {
    apply
    [ ! -s "$work/writes" ]
}

old_affinity() {
    [ "$(wave7_native_ap_dp_state "$fixture_tx")" = 0-3:0 ]
    [ "$(wave7_native_ap_dp_state "$fixture_rx")" = 0-3:0 ]
}

for opt_in in absent disabled truncated symlink extra; do
    fixture
    case "$opt_in" in
        absent) rm "$setting" ;;
        disabled) printf '0\n' > "$setting" ;;
        truncated) printf '1' > "$setting" ;;
        symlink) mv "$setting" "$work/setting"; ln -s "$work/setting" "$setting" ;;
        extra) printf '1\n0\n' > "$setting" ;;
    esac
    no_writes
    [ ! -s "$work/result" ]
done

cgroup_v2() {
    mkdir -p "$sys/fs/cgroup"
    printf '22 21 0:5 / /sys/fs/cgroup rw - cgroup2 cgroup rw\n' >> "$proc/self/mountinfo"
    printf '\n' > "$sys/fs/cgroup/cpuset.cpus.isolated"
}

for unavailable in online isolated tick cgroup alias boot-policy default-mask installed active affinity effective \
    hint absent shared duplicate controller; do
    fixture
    case "$unavailable" in
        online) printf '0-2\n' > "$fixture_cpu/online" ;;
        isolated) printf '1\n' > "$fixture_cpu/isolated" ;;
        tick) printf '2\n' > "$fixture_cpu/nohz_full" ;;
        cgroup) cgroup_v2; printf '2\n' > "$sys/fs/cgroup/cpuset.cpus.isolated" ;;
        alias) printf '22 21 0:5 / /cgroup rw - cgroup2 cgroup rw\n' >> "$proc/self/mountinfo" ;;
        boot-policy) printf 'root=/dev/ram0 isolcpus=managed_irq,1-2\n' > "$proc/cmdline" ;;
        default-mask) printf '3\n' > "$proc/irq/default_smp_affinity" ;;
        installed) touch "$etc/init.d/irqbalance" ;;
        active) irqbalance=active ;;
        affinity) irq_state "$fixture_rx" 0-2 0 ;;
        effective) irq_state "$fixture_tx" 0-3 3 ;;
        hint) printf '2\n' > "$fixture_rx/affinity_hint" ;;
        absent) printf 'wireless-redox-dp\n' > "$sys/kernel/irq/93/actions" ;;
        shared) printf '%s,unrelated\n' "$rx_role" > "$sys/kernel/irq/17/actions" ;;
        duplicate) make_irq 22 "$rx_role" ;;
        controller) printf 'level\n' > "$sys/kernel/irq/93/type" ;;
    esac
    no_writes
    grep -q '^Wave7 AP IRQ affinity skipped:' "$work/result"
done

fixture
cgroup_v2
apply
printf '93 1\n17 2\n' | cmp -s - "$work/writes"
grep -Fxq 'Wave7 AP IRQ affinity applied: tx0 CPU1, rx0 CPU2' "$work/result"
[ "$(wave7_native_ap_dp_state "$fixture_tx")" = 1:1 ]
[ "$(wave7_native_ap_dp_state "$fixture_rx")" = 2:2 ]

for failure in fail-first fail-second bad-effective policy-change hint-change; do
    fixture
    mode=$failure
    apply
    old_affinity
    grep -Fxq 'Wave7 AP IRQ affinity failed: rollback ok' "$work/result"
    case "$failure" in
        fail-first) printf '93 1\n' ;;
        fail-second) printf '93 1\n17 2\n93 0-3\n' ;;
        bad-effective) printf '93 1\n17 2\n17 0-3\n93 0-3\n' ;;
        policy-change|hint-change) printf '93 1\n93 0-3\n' ;;
    esac | cmp -s - "$work/writes"
done

fixture
mode=admin-change
apply
grep -Fxq 'Wave7 AP IRQ affinity failed: rollback unconfirmed' "$work/result"
printf '93 1\n17 2\n17 0-3\n' | cmp -s - "$work/writes"
[ "$(wave7_native_ap_dp_state "$fixture_tx")" = 3:3 ]
[ "$(wave7_native_ap_dp_state "$fixture_rx")" = 0-3:0 ]

fixture
mode=reject-restore
apply
grep -Fxq 'Wave7 AP IRQ affinity failed: rollback unconfirmed' "$work/result"
[ "$(wave7_native_ap_dp_state "$fixture_tx")" = 1:1 ]
[ "$(wave7_native_ap_dp_state "$fixture_rx")" = 0-3:0 ]
echo 'WAVE7_AP_DP_AFFINITY_PASS'
