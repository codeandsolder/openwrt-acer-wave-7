#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Verify actual APKs against the image's pinned OpenWrt build public key.
set -eu
[ "$#" -ge 4 ] || { echo "usage: $0 OPENWRT IMAGE_ROOT SCRATCH APK..." >&2; exit 2; }
tree=$(realpath "$1")
root=$(realpath "$2")
scratch=$(realpath "$3")
shift 3
key="$tree/public-key.pem"
installed="$root/etc/apk/keys/public-key.pem"
for directory in "$root/etc" "$root/etc/apk" "$root/etc/apk/keys"; do
    [ -d "$directory" ] && [ ! -L "$directory" ] ||
        { echo 'nonregular image APK trust directory' >&2; exit 1; }
done
[ -f "$key" ] && [ ! -L "$key" ] && [ -f "$installed" ] && [ ! -L "$installed" ] ||
    { echo 'missing exact OpenWrt build public key' >&2; exit 1; }
cmp -s "$key" "$installed" || { echo 'image build public key mismatch' >&2; exit 1; }
work=$(mktemp -d "$scratch/native-apk-trust.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
cp "$key" "$work/public-key.pem"
"$tree/staging_dir/host/bin/apk" --keys-dir "$work" --network=no \
    --logfile=no verify "$@"
