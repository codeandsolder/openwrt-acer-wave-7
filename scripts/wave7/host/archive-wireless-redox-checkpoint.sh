#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Generate the two immutable source inputs for a scratch OpenWrt driver pin.
set -euo pipefail
umask 077

if [[ $# != 4 ]]; then
    echo "usage: $0 DRIVER_CHECKOUT DRIVER_COMMIT PACKAGE_VERSION NEW_OUTPUT_DIRECTORY" >&2
    exit 2
fi
driver=$(realpath -e -- "$1")
revision=$(git -C "$driver" rev-parse --verify --end-of-options "$2^{commit}")
version=$3
out=$(realpath -m -- "$4")
[[ $version =~ ^[[:alnum:]][[:alnum:].+_~-]*$ ]] || {
    echo 'Wave7 driver archive: invalid package version' >&2
    exit 2
}
repo=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
rustc=${RUSTC:-$repo/staging_dir/host/bin/rustc}
[[ $rustc == /* && -x $rustc ]] || {
    echo 'Wave7 driver archive: set RUSTC to a local Rust compiler' >&2
    exit 2
}
mkdir -- "$out"
source=wireless-redox-$revision.tar.gz
vendor=wireless-dfs-store-$version-vendor.tar.zst
git -C "$driver" archive --format=tar --prefix="wireless-redox-$revision/" "$revision" |
    gzip -n > "$out/$source"
bwrap --die-with-parent --unshare-net --ro-bind / / --bind "$repo" "$repo" --bind "$out" "$out" \
    --tmpfs /run --tmpfs /tmp --dev /dev --proc /proc --chdir "$repo" \
    --setenv RUSTC "$rustc" --setenv RUSTC_WRAPPER '' -- \
    "$repo/scripts/gen-cargo-vendor-tarball.sh" archive wireless-dfs-store "$version" \
    --cached-source "$out/$source" --subdir scripts/dfs-store --output "$out/$vendor" --quiet
printf '%s\n' "$revision" > "$out/driver-revision"
(cd -- "$out" && sha256sum "$source" "$vendor") > "$out/archives.sha256"
cat "$out/archives.sha256"
