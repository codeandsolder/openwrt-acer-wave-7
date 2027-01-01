# shellcheck shell=bash
# SPDX-License-Identifier: GPL-2.0-only
# Shared input checks and private fixture workspace for the two ARM64 replays.
umask 077
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(git -C "$here" rev-parse --show-toplevel)
export repo
[[ $# == 2 ]] || { echo "usage: $0 VERIFIED_RAM_ROOT NEW_RECEIPT" >&2; exit 2; }
root=$(realpath -e "$1")
[[ -d $root && $root != / ]] || exit 2
mkdir -- "$2"
out=$(realpath -e "$2")
printf 'incomplete\n' >"$out/status"
tmp=$(mktemp -d "$out/fixture.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
