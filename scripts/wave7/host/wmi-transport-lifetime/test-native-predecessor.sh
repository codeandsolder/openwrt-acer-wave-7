#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$(realpath "$0")")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
base=$work/target
parent=$work/rollback
rollback_rev=rev rollback_kernel=6.18.64 rollback_builder=builder
value(){ sed -n "s/^$2=//p" <<< "$1" | head -1; }
systemctl(){ [[ ${upstream_ok:-1} == 1 ]]; }
source <(sed -n '/^readiness_failures(){/,/^# Non-login/p' ../secondary-ap/trial-native-image.sh | sed '$d')
for dir in "$base" "$parent" "$work/unrelated"; do
    run=$dir/runs/native-test
    mkdir -p "$run"
    printf 'boot=test\nrev=rev\nmerged_rev=rev\nkernel=6.18.64\nbuilder=builder\n' > "$run/last-state.txt"
    printf 'host test\n' > "$run/known_hosts"
    printf 'date ROLLBACK_IDENTITY_VERIFIED\ndate ROLLED_BACK\n' > "$run/observer.log"
    for status in SOAK_PASS ROLLED_BACK ABORTED_PRE_FLASH; do
        printf '%s\n' "$status" > "$run/status"
        if predecessor_ok "$run"; then
            [[ ( $dir == "$parent" && $status == SOAK_PASS ) ||
               ( $status == ROLLED_BACK ) ]]
        else
            [[ ! ( $dir == "$parent" && $status == SOAK_PASS ) &&
               ! ( $status == ROLLED_BACK ) ]]
        fi
    done
done
run=$base/runs/native-test
printf 'ROLLED_BACK\n' > "$run/status"
printf 'date ROLLED_BACK\n' > "$run/observer.log"
! predecessor_ok "$run"
run=$work/unrelated/runs/native-test
printf 'ROLLED_BACK\n' > "$run/status"
predecessor_ok "$run"
sed -i 's/^builder=.*/builder=wrong/' "$run/last-state.txt"
! predecessor_ok "$run"
good=$'rev=rev\nmerged_rev=rev\nkernel=6.18.64\nbuilder=builder\nbootfail=0\nkeep=1\ntoken=1\nq6=3\nap=2\nnoc=0\nlan=1\nlan_speed=2500\nlan1=1\nlan1_speed=1000\nlocal_ready=1\nping=1\naddress=192.168.76.1/24'
ready "$good" rev 6.18.64 builder
while IFS= read -r line; do
    field=${line%%=*}
    bad=$(sed "s|^$field=.*|$field=invalid|" <<< "$good")
    ! ready "$bad" rev 6.18.64 builder
    [[ $(readiness_failures "$bad" rev 6.18.64 builder) == "$field expected=${line#*=} actual=invalid" ]]
done <<< "$good"
upstream_ok=0
! ready "$good" rev 6.18.64 builder
[[ $(readiness_failures "$good" rev 6.18.64 builder) == 'upstream_service expected=active actual=inactive' ]]
echo NATIVE_PREDECESSOR_AND_READINESS_PASS
