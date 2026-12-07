#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Verify the actual OpenWrt APK against the normal target kernel build.
set -euo pipefail
source "$(dirname "$(realpath "$0")")/require-no-match.sh"
if (( $# != 5 )); then
    echo "usage: $0 OPENWRT_CONFIG KERNEL_DIR APK APK_TOOL SCRATCH_DIR" >&2
    exit 2
fi
config=$(realpath "$1")
kernel=$(realpath "$2")
package=$(realpath "$3")
apk=$(realpath "$4")
scratch=$(realpath "$5")
work=$(mktemp -d "$scratch/native-wireless-apk.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
grep -Fxq 'CONFIG_KERNEL_RUST=y' "$config"
grep -Fxq 'CONFIG_PACKAGE_kmod-wireless-redox-qualification=m' "$config"
for legacy in ath12k ath mac80211 cfg80211; do
    require_no_match -Eq "^CONFIG_PACKAGE_kmod-$legacy=[ym]$" "$config"
done
grep -Fxq 'CONFIG_RUST=y' "$kernel/.config"
require_no_match -Eq '^CONFIG_CFG80211=[ym]$' "$kernel/.config"
abi=$(cat "$kernel/.vermagic")
[[ "$abi" =~ ^[0-9a-f]{32}$ ]]
test -s "$kernel/Module.symvers"
arch=$(sed -n 's/^CONFIG_TARGET_ARCH_PACKAGES="\(.*\)"$/\1/p' "$config")
[[ -n "$arch" ]]
"$apk" adbdump "$package" > "$work/metadata"
grep -Fxq '  name: kmod-wireless-redox-qualification' "$work/metadata"
grep -Fxq "  arch: $arch" "$work/metadata"
# The package owns only its own name, never the legacy C ABI. A negative
# dependency covers an ABI-suffixed package through its base-name provide.
awk '
  /^  depends:/ { deps=1; next }
  /^  [^ ]/ { deps=0 }
  deps && /^    - / { sub(/^    - /,""); gsub(/\047/,""); print }
' "$work/metadata" > "$work/deps"
grep -Fxq '!kmod-cfg80211' "$work/deps"
grep -Fxq '!kmod-mac80211' "$work/deps"
[[ $(wc -l < "$work/deps") == 3 ]]
awk '
  /^  provides:/ { provides=1; next }
  /^  [^ ]/ { provides=0 }
  provides && /kmod-(cfg80211|mac80211)/ { found=1 }
  END { exit !!found }
' "$work/metadata"
mkdir "$work/files"
"$apk" --allow-untrusted extract --destination "$work/files" --no-chown "$package"
mapfile -t modules < <(find "$work/files/lib/modules" -type f -name '*.ko')
(( ${#modules[@]} == 1 ))
module=${modules[0]}
[[ "${module##*/}" == wireless_production_test.ko ]]
[[ ! -e "$work/files/etc/modules.d" && ! -e "$work/files/etc/modules-boot.d" ]]
[[ ! -e "$work/files/etc/wave7/native-radio-policy" &&
   ! -L "$work/files/etc/wave7/native-radio-policy" ]]
[[ $(modinfo -F name "$module") == wireless_production_test ]]
[[ -z $(modinfo -F depends "$module") ]]
vermagic=$(modinfo -F vermagic "$module")
release=${vermagic%% *}
[[ "$release" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ " $vermagic " == *" aarch64 "* ]]
[[ "$module" == "$work/files/lib/modules/$release/wireless_production_test.ko" ]]
grep -Eq "^kernel=$release~$abi-r[0-9]+$" "$work/deps"
llvm-readelf -h "$module" > "$work/elf"
grep -Eq 'Machine:[[:space:]]+AArch64' "$work/elf"
llvm-nm --undefined-only "$module" > "$work/undefined"
require_no_match -Eq ' U (cfg80211_|ieee80211_|wiphy_|__[us]?(div|mod)(ti3|modti4)|__multi3|__muloti4)' "$work/undefined"
# Use an actual in-tree module, not the package itself, as the exact
# vermagic witness. modules.order names objects before final linking.
IFS= read -r witness < "$kernel/modules.order"
[[ "$witness" == *.o && "$witness" != /* && "$witness" != *..* ]]
witness="$kernel/${witness%.o}.ko"
test -f "$witness"
[[ $(cat "$kernel/include/config/kernel.release") == "$release" ]]
audit=$(dirname "$(realpath "$0")")/wmi-transport-lifetime/audit-kernel-module-closure.py
uv run --offline --no-project python -B "$audit" \
    --candidate "$work/files/lib/modules/$release" --kernel-symvers "$kernel/Module.symvers" \
    --nm llvm-nm --kernel "$release" --vermagic "$(modinfo -F vermagic "$witness")" \
    --require-module wireless_production_test.ko \
    --forbid-module cfg80211.ko --forbid-module mac80211.ko \
    --forbid-module ath.ko --forbid-module ath12k.ko --forbid-module ath12k_wifi7.ko \
    > "$work/closure.json"
cat "$work/closure.json"
cat "$work/metadata" "$work/elf"
modinfo "$module"
llvm-size "$module"
stat -c '%s bytes %n' "$package" "$module"
sha256sum "$config" "$kernel/.config" "$kernel/Module.symvers" "$package" "$module"
echo 'WAVE7_NATIVE_WIRELESS_APK_PASS'
