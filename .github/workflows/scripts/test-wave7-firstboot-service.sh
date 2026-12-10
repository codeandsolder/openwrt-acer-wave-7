#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Exercise offline registration using OpenWrt's actual rc.common.
# Never invoke the watchdog's runtime start/stop on the build host.
set -euo pipefail
repo=$(git rev-parse --show-toplevel)
generic="$repo/package/base-files/files"
service="$repo/target/linux/qualcommbe/ipq53xx/base-files/etc/init.d/wave7-firstboot-failsafe"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
root="$work/root"
mkdir -p "$root/lib/functions" "$root/etc/rc.d" "$root/etc/init.d"
cp "$generic/lib/functions.sh" "$root/lib/"
cp "$generic/lib/functions/service.sh" "$root/lib/functions/"
cp "$generic/etc/rc.common" "$root/etc/"
cp "$service" "$root/etc/init.d/"
# Runtime-only helpers intentionally do not exist in this isolated root.
# Offline registration must not try to source target or host runtime files.
rc() {
    IPKG_INSTROOT="$root" bash "$root/etc/rc.common" \
        "$root/etc/init.d/wave7-firstboot-failsafe" "$1"
}
rc enable > "$work/enable.log" 2>&1
if test -s "$work/enable.log"; then
    cat "$work/enable.log" >&2
    exit 1
fi
test "$(readlink "$root/etc/rc.d/S99wave7-firstboot-failsafe")" = ../init.d/wave7-firstboot-failsafe
test "$(readlink "$root/etc/rc.d/K01wave7-firstboot-failsafe")" = ../init.d/wave7-firstboot-failsafe
rc enabled
rc disable
test -z "$(find "$root/etc/rc.d" -mindepth 1 -maxdepth 1 -print -quit)"
if rc enabled; then
    echo 'Service remains enabled after disable' >&2
    exit 1
fi
rc enable
rc enabled
echo WAVE7_FIRSTBOOT_OFFLINE_SERVICE_PASS
