#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$(realpath "$0")")"
source <(sed -n '/^boot_wmi_arm(){/,/^upload(){/{ /^upload(){/d; p; }' ../secondary-ap/trial-native-image.sh)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
boot=12345678-1234-1234-1234-123456789abc
other=abcdef01-2345-6789-abcd-ef0123456789
out=$tmp
log(){ printf '%s\n' "$*" >> "$tmp/observer"; }
boot_wmi_remote(){
    printf '%s %s\n' "$1" "$2" >> "$tmp/calls"
    [[ $1 != "$reject" ]]
}
reset(){
    reject=''; boot_wmi_attempted=''; boot_wmi_armed=''
    : > "$tmp/calls"; : > "$tmp/observer"
}
reset
boot_wmi_arm invalid
boot_wmi_arm "$boot"
boot_wmi_arm "$boot"
boot_wmi_collect "$other"
boot_wmi_collect "$boot"
boot_wmi_cleanup
[[ $(cat "$tmp/calls") == "$(printf 'arm %s\ncollect %s' "$boot" "$boot")" ]]
[[ -s $tmp/boot-wmi-$boot.sha256 && -z $boot_wmi_armed ]]
(cd "$tmp"; sha256sum --strict -c "boot-wmi-$boot.sha256")
reset
reject=arm
boot_wmi_arm "$boot"
boot_wmi_arm "$boot"
boot_wmi_cleanup
[[ $(cat "$tmp/calls") == "arm $boot" && -z $boot_wmi_armed ]]
rg -qx BOOT_WMI_ARM_FAILED "$tmp/observer"
reset
boot_wmi_arm "$boot"
reject=collect
boot_wmi_collect "$boot"
boot_wmi_cleanup
[[ $(cat "$tmp/calls") == "$(printf 'arm %s\ncollect %s\ndiscard %s' "$boot" "$boot" "$boot")" ]]
rg -qx BOOT_WMI_COLLECT_FAILED "$tmp/observer"
reset
boot_wmi_arm "$boot"
boot_wmi_arm "$other"
boot_wmi_collect "$other"
[[ $boot_wmi_attempted == "$other" && -z $boot_wmi_armed ]]
echo BOOT_WMI_OBSERVER_SEQUENCE_PASS
