#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Test the actual common APK metadata formatter. With an explicit apk-tools
# executable, also qualify the real resolver in a disposable user database.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cat > "$tmp/format.mk" <<'MAKE'
empty:=
space:=$(empty) $(empty)
comma:=,
paren_left:=(
paren_right:=)
DUMP:=1
include include/package-pack.mk
deps:=kernel (=6.18.64~deadbeef-r1), libexample2
all:
	@printf '%s\n' '$(call FormatApkDependencies,$(deps),kmod-mac80211 kmod-cfg80211 kmod-cfg80211)'
	@printf '%s\n' '$(call FormatApkDependencies,$(deps),)'
	@printf '%s\n' '$(call FormatApkDependencies,,kmod-mac80211 kmod-cfg80211)'
	@printf '%s\n' '$(call FormatApkDependencies,,)'
MAKE
make --no-print-directory -f "$tmp/format.mk" all > "$tmp/actual"
cat > "$tmp/expected" <<'EXPECTED'
kernel=6.18.64~deadbeef-r1 libexample2 !kmod-cfg80211 !kmod-mac80211
kernel=6.18.64~deadbeef-r1 libexample2
!kmod-cfg80211 !kmod-mac80211

EXPECTED
cmp "$tmp/expected" "$tmp/actual"
if (( $# == 1 )); then
    apk=$(realpath "$1")
    mkdir "$tmp/empty" "$tmp/root"
    "$apk" mkpkg --info name:native --info version:1-r1 --info arch:noarch \
        --info "depends:$(sed -n '3p' "$tmp/actual")" \
        --files "$tmp/empty" --output "$tmp/native.apk"
    "$apk" --allow-untrusted --network=no --root "$tmp/root" \
        add --usermode --initdb --no-scripts
    solve() {
        "$apk" --allow-untrusted --network=no --root "$tmp/root" add --usermode --simulate "$@"
    }
    solve "$tmp/native.apk"
    for legacy in kmod-cfg80211 kmod-mac80211; do
        # The old ABI version may have a suffixed real package name and
        # only an unversioned provider visible to the native package.
        "$apk" mkpkg --info "name:$legacy-7.2-14" --info version:1-r1 \
            --info arch:noarch --info "provides:$legacy=1-r1" \
            --files "$tmp/empty" --output "$tmp/legacy.apk"
        solve "$tmp/legacy.apk"
        if solve "$tmp/native.apk" "$tmp/legacy.apk" > "$tmp/rejected" 2>&1; then
            echo "APK solver admitted conflicting $legacy" >&2
            exit 1
        fi
        grep -F "[!$legacy]" "$tmp/rejected"
        rm "$tmp/legacy.apk"
    done
    # OpenWrt alternatives may declare both PROVIDES and CONFLICTS for
    # the original name. APK permits the alternative itself, but not a
    # second provider. Exercise this case before applying the common fix
    # to every package.
    "$apk" mkpkg --info name:alternative --info version:1-r1 --info arch:noarch \
        --info provides:original=1-r1 --info 'depends:!original' \
        --files "$tmp/empty" --output "$tmp/alternative.apk"
    "$apk" mkpkg --info name:original --info version:1-r1 --info arch:noarch \
        --files "$tmp/empty" --output "$tmp/original.apk"
    solve "$tmp/alternative.apk"
    solve "$tmp/original.apk"
    if solve "$tmp/alternative.apk" "$tmp/original.apk" > "$tmp/rejected" 2>&1; then
        echo 'APK solver admitted alternative and original' >&2
        exit 1
    fi
    grep -F '[!original]' "$tmp/rejected"
elif (( $# != 0 )); then
    echo "usage: $0 [apk-tools executable]" >&2
    exit 2
fi
echo 'Wave 7 APK dependency fixtures passed'
