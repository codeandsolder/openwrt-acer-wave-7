#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# The signed upstream release is authoritative. Check the actual package
# and installed files against the pinned archive and target-kernel anchors.
set -euo pipefail
[[ $# == 5 ]] || { echo "usage: $0 OPENWRT KERNEL REGDB_APK IMAGE_ROOT SCRATCH" >&2; exit 2; }
tree=$(realpath -e "$1")
kernel=$(realpath -e "$2")
package=$(realpath -e "$3")
root=$(realpath -e "$4")
scratch=$(realpath -e "$5")
fail() { printf 'Wave7 signed regdb: %s\n' "$*" >&2; exit 1; }
recipe="$tree/package/firmware/wireless-regdb/Makefile"
apk="$tree/staging_dir/host/bin/apk"
version=$(sed -n 's/^PKG_VERSION:=//p' "$recipe")
release=$(sed -n 's/^PKG_RELEASE:=//p' "$recipe")
hash=$(sed -n 's/^PKG_HASH:=//p' "$recipe")
[[ "$version" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ && "$release" =~ ^[0-9]+$ && "$hash" =~ ^[0-9a-f]{64}$ ]] ||
    fail 'invalid source recipe'
archive="$tree/dl/wireless-regdb-$version.tar.xz"
printf '%s  %s\n' "$hash" "$archive" | sha256sum -c --status - || fail 'source archive hash'
work=$(mktemp -d "$scratch/native-regdb-apk.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$work/files"
"$tree/scripts/wave7/host/verify-wave7-apk-signatures.sh" "$tree" "$root" "$work" "$package"
"$apk" adbdump "$package" > "$work/metadata"
awk -v want="$version-r$release" '
    /^info:$/ {info=1; next}
    /^[^[:space:]]/ {info=0}
    info && /^  name: / {name++; if ($2!="wireless-regdb") bad=1}
    info && /^  version: / {ver++; if ($2!=want) bad=1}
    info && /^  arch: / {arch++; if ($2!="noarch") bad=1}
    END {exit (bad || name!=1 || ver!=1 || arch!=1)}
' "$work/metadata" || fail 'APK metadata'
"$apk" --allow-untrusted extract --destination "$work/files" --no-chown "$package"
test -z "$(find "$work/files" ! -type d ! -type f -print -quit)" || fail 'nonregular APK entry'
test "$(find "$work/files" -type f -printf '%P\n' | LC_ALL=C sort)" = $'lib/apk/packages/wireless-regdb.list\nlib/firmware/regulatory.db\nlib/firmware/regulatory.db.p7s' ||
    fail 'APK file inventory'
printf '%s\n' /lib/firmware/regulatory.db /lib/firmware/regulatory.db.p7s |
    cmp -s - "$work/files/lib/apk/packages/wireless-regdb.list" || fail 'APK ownership list'
for dir in "$root/lib" "$root/lib/firmware"; do
    test -d "$dir" && test ! -L "$dir" || fail 'nonregular image firmware directory'
done
for name in regulatory.db regulatory.db.p7s; do
    tar xOf "$archive" "wireless-regdb-$version/$name" > "$work/$name"
    test -s "$work/$name" || fail "empty release $name"
    for dir in "$work/files" "$root"; do
        file="$dir/lib/firmware/$name"
        test -f "$file" && test ! -L "$file" || fail "missing regular $name in $dir"
        cmp -s "$work/$name" "$file" || fail "release $name differs in $dir"
    done
done
# No general-purpose system CA trust, and no new private signing key.
# Use the same two public anchors the native module includes from Kbuild.
for key in sforshee wens; do
    sed 's/0x//g; s/[,[:space:]]//g' "$kernel/net/wireless/certs/$key.hex" |
        xxd -r -p > "$work/$key.der"
    openssl x509 -inform DER -in "$work/$key.der" -out "$work/$key.pem"
    openssl x509 -in "$work/$key.pem" -noout -subject -fingerprint -sha256
done
cat "$work/sforshee.pem" "$work/wens.pem" > "$work/trust.pem"
openssl cms -verify -binary -inform DER -in "$work/regulatory.db.p7s" \
    -content "$work/regulatory.db" -CAfile "$work/trust.pem" -no-CApath -no-CAstore \
    -purpose any -out /dev/null || fail 'release signature does not match target kernel regulatory anchors'
# Enforce the selected package version in the real image database.
"$apk" --root "$root" --no-cache --network=no --logfile=no --repositories-file /dev/null \
    info -e "wireless-regdb=$version-r$release" >/dev/null || fail 'installed package version mismatch'
sha256sum "$archive" "$package" "$root/lib/firmware/regulatory.db" "$root/lib/firmware/regulatory.db.p7s"
echo 'WAVE7_SIGNED_REGDB_APK_PASS'
