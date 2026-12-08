#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Exercise the real package build and receipt verifier, not a mock make.
set -euo pipefail
[[ $# == 5 ]] || { echo "usage: $0 OPENWRT PACKAGE_DIR APK SCRATCH JOBS" >&2; exit 2; }
tree=$(realpath -e "$1")
package=$(realpath -e "$2")
apk=$(realpath -e "$3")
scratch=$(realpath -e "$4")
jobs=$5
helper="$tree/scripts/wave7/host/rebuild-package.sh"
work=$(mktemp -d "$scratch/native-rebuild-test.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
receipt="$work/receipt"
"$helper" build "$tree" "$package" "$apk" "$receipt" "$jobs"
check() { "$helper" verify "$tree" "$package" "$apk" "$receipt"; }
reject() {
    local reason=$1
    if check > "$work/rejected" 2>&1; then
        echo "Unexpected acceptance: $reason" >&2
        exit 1
    fi
    if ! rg -Fq "$reason" "$work/rejected"; then
        cat "$work/rejected" >&2
        exit 1
    fi
}
check
mv "$receipt/second.compile.log" "$work/saved"
reject 'missing regular receipt file'
mv "$work/saved" "$receipt/second.compile.log"
cp "$receipt/source-inputs.sha256" "$work/saved"
printf 'wrong\n' > "$receipt/source-inputs.sha256"
reject 'rebuild source inputs differ'
mv "$work/saved" "$receipt/source-inputs.sha256"
mv "$receipt/second.apk" "$work/saved"
ln "$receipt/first.apk" "$receipt/second.apk"
reject 'receipt APK paths are hard links'
rm "$receipt/second.apk"
mv "$work/saved" "$receipt/second.apk"
cp "$receipt/second.apk" "$work/saved"
printf x >> "$receipt/second.apk"
reject 'rebuild APK differs'
mv "$work/saved" "$receipt/second.apk"
check
echo WAVE7_REAL_PACKAGE_REBUILD_REGRESSION_PASS
