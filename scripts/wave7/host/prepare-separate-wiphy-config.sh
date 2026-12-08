#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Produce a new private wireless config; do not modify the source or router.
set -euo pipefail
umask 077
[[ $# == 4 ]] || { echo "usage: $0 UCODE_EXECUTABLE STOCK_WIRELESS 5g|6g NEW_WIRELESS" >&2; exit 2; }
runner=$1
source_config=$(realpath -e "$2")
band=$3
output=$(realpath -m "$4")
[[ -f "$source_config" && ! -L "$2" && ! -e "$output" && ! -L "$4" ]] ||
    { echo 'source must be regular and output new' >&2; exit 1; }
[[ "$band" == 5g || "$band" == 6g ]] || { echo 'unknown RF band' >&2; exit 2; }
parent=$(dirname "$output")
work=$(mktemp -d "$parent/.wave7-wireless.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$work/delta" "$work/override"
# Unique package name avoids the default libuci delta namespace.
pkg="wave7_native_${work##*.}"
[[ ! -e "/tmp/.uci/$pkg" && ! -L "/tmp/.uci/$pkg" ]] || { echo "unexpected pending UCI delta" >&2; exit 1; }
cp -- "$source_config" "$work/$pkg"
chmod 0600 "$work/$pkg"
"$runner" "$(dirname "$(realpath "$0")")/separate-wiphy-config.uc" "$work" "$pkg" "$band"
# Publish only a fully committed output; never overwrite another file.
ln -T -- "$work/$pkg" "$output"
