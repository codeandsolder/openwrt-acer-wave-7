#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Rebuild an actual package twice after the ordinary OpenWrt build has
# prepared its toolchain/dependencies. Preserve the existing image's APK
# and require both independent clean builds to reproduce it exactly.
set -euo pipefail
usage() {
    echo "usage: $0 build OPENWRT PACKAGE_DIR IMAGE_APK NEW_RECEIPT_DIR JOBS" >&2
    echo "       $0 verify OPENWRT PACKAGE_DIR IMAGE_APK RECEIPT_DIR" >&2
    exit 2
}
mode=${1:-}
case "$mode:$#" in build:6|verify:5) ;; *) usage ;; esac
shift
tree=$(realpath -e "$1")
package_dir=$(realpath -e "$2")
apk=$(realpath -e "$3")
receipt=$(realpath -m "$4")
fail() { printf 'Wave7 package rebuild: %s\n' "$*" >&2; exit 1; }
[[ "$package_dir" == "$tree/package/"* && -f "$package_dir/Makefile" ]] ||
    fail 'actual OpenWrt package directory required'
[[ "$apk" == "$tree/bin/"*.apk && -f "$apk" && ! -L "$apk" ]] ||
    fail 'actual image-build APK required'
[[ "$receipt" != "$tree/"* ]] || fail 'receipt must be outside the OpenWrt source tree'
git -C "$tree" ls-files --error-unmatch "${package_dir#"$tree/"}"/Makefile >/dev/null
test -z "$(git -C "$tree" status --porcelain=v1 --untracked-files=all)" ||
    fail 'source tree differs from recorded revision'
grep -Fxq CONFIG_EXTERNAL_SCCACHE=y "$tree/.config" ||
    fail 'managed external cache not configured'
grep -Fxq 'CONFIG_EXTERNAL_SCCACHE_COMMAND="/usr/local/libexec/sccache-client"' "$tree/.config" ||
    fail 'wrong managed compiler client'
test -x /usr/local/libexec/sccache-client
revision=$(git -C "$tree" rev-parse HEAD)
verify_receipt() {
    local f
    for f in openwrt-revision source-inputs.sha256 apk.sha256 image.apk first.apk second.apk \
        first.clean.log first.compile.log second.clean.log second.compile.log; do
        [[ -s "$receipt/$f" && ! -L "$receipt/$f" && -f "$receipt/$f" ]] ||
            fail "missing regular receipt file: $f"
    done
    printf '%s\n' "$revision" | cmp -s - "$receipt/openwrt-revision" ||
        fail 'rebuild receipt belongs to a different OpenWrt revision'
    sha256sum "$tree/.config" "$package_dir/Makefile" |
        cmp -s - "$receipt/source-inputs.sha256" || fail 'rebuild source inputs differ'
    for f in image.apk first.apk second.apk; do
        [[ ! "$apk" -ef "$receipt/$f" ]] || fail 'receipt must preserve independent APK files'
        cmp -s "$apk" "$receipt/$f" || fail "rebuild APK differs: $f"
    done
    [[ ! "$receipt/image.apk" -ef "$receipt/first.apk" &&
       ! "$receipt/image.apk" -ef "$receipt/second.apk" &&
       ! "$receipt/first.apk" -ef "$receipt/second.apk" ]] ||
        fail 'receipt APK paths are hard links'
    (cd "$receipt"; sha256sum image.apk first.apk second.apk) |
        cmp -s - "$receipt/apk.sha256" || fail 'receipt APK digests differ'
    echo "WAVE7_CLEAN_PACKAGE_RECEIPT_PASS $receipt"
}
if [[ "$mode" == verify ]]; then
    verify_receipt
    exit
fi
jobs=$5
[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || fail 'invalid job count'
[[ ! -e "$receipt" && ! -L "$receipt" ]] || fail 'receipt directory must be new'
mkdir "$receipt"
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
verify_receipt
cat "$receipt/apk.sha256"
echo "WAVE7_CLEAN_PACKAGE_REBUILDS_PASS $receipt"
