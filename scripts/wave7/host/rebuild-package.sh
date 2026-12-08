#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Rebuild an actual package twice after the ordinary OpenWrt build has
# prepared its toolchain/dependencies. Preserve the existing image's APK
# and require both independent clean builds to reproduce it exactly.
set -euo pipefail
[[ $# == 5 ]] || { echo "usage: $0 OPENWRT PACKAGE_DIR IMAGE_APK NEW_RECEIPT_DIR JOBS" >&2; exit 2; }
tree=$(realpath -e "$1")
package_dir=$(realpath -e "$2")
apk=$(realpath -e "$3")
receipt=$(realpath -m "$4")
jobs=$5
fail() { printf 'Wave7 package rebuild: %s\n' "$*" >&2; exit 1; }
[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || fail 'invalid job count'
[[ "$package_dir" == "$tree/package/"* && -f "$package_dir/Makefile" ]] ||
    fail 'actual OpenWrt package directory required'
[[ "$apk" == "$tree/bin/"*.apk && -f "$apk" && ! -L "$apk" ]] ||
    fail 'actual image-build APK required'
[[ ! -e "$receipt" && ! -L "$receipt" ]] || fail 'receipt directory must be new'
[[ "$receipt" != "$tree/"* ]] || fail 'receipt must be outside the OpenWrt source tree'
git -C "$tree" ls-files --error-unmatch "${package_dir#"$tree/"}"/Makefile >/dev/null
test -z "$(git -C "$tree" status --porcelain=v1 --untracked-files=all)" ||
    fail 'source tree differs from recorded revision'
grep -Fxq CONFIG_EXTERNAL_SCCACHE=y "$tree/.config" ||
    fail 'managed external cache not configured'
grep -Fxq 'CONFIG_EXTERNAL_SCCACHE_COMMAND="/usr/local/libexec/sccache-client"' "$tree/.config" ||
    fail 'wrong managed compiler client'
test -x /usr/local/libexec/sccache-client
mkdir "$receipt"
revision=$(git -C "$tree" rev-parse HEAD)
cp "$apk" "$receipt/image.apk"
printf '%s\n' "$revision" > "$receipt/openwrt-revision"
sha256sum "$tree/.config" "$package_dir/Makefile" > "$receipt/source-inputs.sha256"
# Dependencies and host tools are from the ordinary complete image build.
# Use the actual package Makefile, not a reconstruction of its commands.
for round in first second; do
    command=(make -C "$package_dir" "TOPDIR=$tree" "-j$jobs" V=s)
    {
        printf '%q ' "${command[@]}" clean
        printf '\n'
        "${command[@]}" clean
    } > "$receipt/$round.clean.log" 2>&1 || { cat "$receipt/$round.clean.log" >&2; exit 1; }
    [[ ! -e "$apk" && ! -L "$apk" ]] || fail "clean retained $round APK"
    {
        printf '%q ' "${command[@]}" compile
        printf '\n'
        "${command[@]}" compile
    } > "$receipt/$round.compile.log" 2>&1 || { tail -100 "$receipt/$round.compile.log" >&2; exit 1; }
    test -s "$apk" && test ! -L "$apk" || fail "missing rebuilt $round APK"
    cp "$apk" "$receipt/$round.apk"
    cmp -s "$receipt/image.apk" "$receipt/$round.apk" ||
        fail "$round clean build differs from image-build APK"
    sha256sum -c "$receipt/source-inputs.sha256"
    test "$(git -C "$tree" rev-parse HEAD)" = "$revision"
    test -z "$(git -C "$tree" status --porcelain=v1 --untracked-files=all)" ||
        fail 'source tree changed during rebuild'
done
(cd "$receipt"; sha256sum image.apk first.apk second.apk > apk.sha256)
cat "$receipt/apk.sha256"
echo "WAVE7_CLEAN_PACKAGE_REBUILDS_PASS $receipt"
