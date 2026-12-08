#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Test the real signed APK from the pinned release in an isolated apk root.
set -euo pipefail
[[ $# == 6 ]] || { echo "usage: $0 OPENWRT KERNEL REGDB_APK LIBC_APK LIBGCC_APK SCRATCH" >&2; exit 2; }
tree=$(realpath -e "$1")
kernel=$(realpath -e "$2")
package=$(realpath -e "$3")
libc=$(realpath -e "$4")
libgcc=$(realpath -e "$5")
scratch=$(realpath -e "$6")
apk="$tree/staging_dir/host/bin/apk"
verify="$tree/scripts/wave7/host/verify-wave7-regdb.sh"
work=$(mktemp -d "$scratch/native-regdb-test.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
root="$work/root"
mkdir -p "$root/etc/apk/keys" "$work/kernel/net/wireless/certs"
cp "$tree/public-key.pem" "$root/etc/apk/keys/"
cp "$kernel/net/wireless/certs/"{sforshee,wens}.hex "$work/kernel/net/wireless/certs/"
arch=$(sed -n 's/^CONFIG_TARGET_ARCH_PACKAGES="\(.*\)"$/\1/p' "$tree/.config")
test -n "$arch"
# The two ABI support packages are real artifacts from an earlier build;
# only the regdb APK is required to match this build's signing key.
"$apk" --root "$root" --arch "$arch" --network=no --logfile=no \
    --repositories-file /dev/null --allow-untrusted --usermode \
    add --initdb --no-scripts "$libc" "$libgcc" "$package"
check() { "$verify" "$tree" "$work/kernel" "$package" "$root" "$work"; }
reject() {
    local reason=$1
    shift
    if "$@" > "$work/rejected" 2>&1; then
        echo "Unexpected acceptance: $reason" >&2
        exit 1
    fi
    if ! grep -Fq "$reason" "$work/rejected"; then
        cat "$work/rejected" >&2
        exit 1
    fi
}
check
# Both derived APKs retain the actual payload and metadata; only their
# signature blocks differ. Prove the foreign package is genuinely signed.
mkdir "$work/foreign-keys"
(umask 077; openssl ecparam -name prime256v1 -genkey -noout -out "$work/foreign-private.pem")
openssl ec -in "$work/foreign-private.pem" -pubout > "$work/foreign-keys/public-key.pem"
cp "$package" "$work/foreign.apk"
cp "$package" "$work/unsigned.apk"
"$apk" --allow-untrusted adbsign --reset-signatures --sign-key "$work/foreign-private.pem" "$work/foreign.apk"
"$apk" --keys-dir "$work/foreign-keys" verify "$work/foreign.apk"
"$apk" --allow-untrusted adbsign --reset-signatures "$work/unsigned.apk"
"$apk" --allow-untrusted verify "$work/unsigned.apk"
rm -- "$work/foreign-private.pem"
signatures="$tree/scripts/wave7/host/verify-wave7-apk-signatures.sh"
reject 'UNTRUSTED signature' "$signatures" "$tree" "$root" "$work" "$work/foreign.apk"
reject 'UNTRUSTED signature' "$signatures" "$tree" "$root" "$work" "$work/unsigned.apk"
# A multi-APK verification must not hide a failure in an earlier input.
reject 'UNTRUSTED signature' "$signatures" "$tree" "$root" "$work" "$work/foreign.apk" "$package"
file="$root/lib/firmware/regulatory.db"
cp "$file" "$work/original"
printf x >> "$file"
reject 'release regulatory.db differs' check
mv "$work/original" "$file"
file="$root/lib/firmware/regulatory.db.p7s"
mv "$file" "$work/original"
reject 'missing regular regulatory.db.p7s' check
ln -s "$work/original" "$file"
reject 'missing regular regulatory.db.p7s' check
rm "$file"
mv "$work/original" "$file"
# A symlinked parent can otherwise refer outside the emitted image.
for dir in "$root/etc/apk/keys" "$root/lib/firmware"; do
    mv "$dir" "$work/moved"
    ln -s "$work/moved" "$dir"
    case "$dir" in
        */keys) reject 'nonregular image APK trust directory' check ;;
        *) reject 'nonregular image firmware directory' check ;;
    esac
    rm "$dir"
    mv "$work/moved" "$dir"
done
file="$root/etc/apk/keys/public-key.pem"
cp "$file" "$work/original"
printf x >> "$file"
reject 'image build public key mismatch' check
mv "$work/original" "$file"
# A different kernel regulatory signer cannot authenticate this release.
cp "$work/kernel/net/wireless/certs/wens.hex" "$work/original"
cp "$work/kernel/net/wireless/certs/sforshee.hex" "$work/kernel/net/wireless/certs/wens.hex"
reject 'release signature does not match target kernel regulatory anchors' check
mv "$work/original" "$work/kernel/net/wireless/certs/wens.hex"
check
echo WAVE7_REAL_SIGNED_REGDB_APK_REGRESSION_PASS
