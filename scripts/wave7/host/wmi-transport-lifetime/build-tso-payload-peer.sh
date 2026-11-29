#!/usr/bin/env bash
# Build a portable lab peer using the managed compiler cache and musl ABI.
set -Eeuo pipefail
[[ $# == 1 ]] || { echo "usage: $0 OUTPUT_DIR" >&2; exit 2; }
src=$(dirname "$(realpath "$0")")
mkdir -p "$1"
out=$(realpath -e "$1")
cache=$(command -v sccache)
tmp=$(mktemp -d "$out/.peer-build.XXXXXXXX")
trap 'rm -f "$tmp/peer.o" "$tmp/tso-payload-peer"; rmdir "$tmp"' EXIT
# Pass the sysroot headers explicitly: compiler wrappers and GCC specs files
# are not currently supported as remote compilation dependencies.
gccinc=$(/usr/bin/gcc -print-file-name=include)
"$cache" /usr/bin/gcc -nostdinc -isystem /usr/lib/musl/include -isystem "$gccinc" \
    -std=c11 -O2 -Wall -Wextra -Werror -march=x86-64 -mtune=generic \
    -c "$src/tso-payload-peer.c" -o "$tmp/peer.o"
/usr/bin/x86_64-linux-musl-gcc -static -march=x86-64 -mtune=generic \
    "$tmp/peer.o" -o "$tmp/tso-payload-peer"
headers=$(readelf -l "$tmp/tso-payload-peer")
notes=$(readelf -n "$tmp/tso-payload-peer")
[[ $headers != *INTERP* && $notes != *x86-64-v[234]* ]] || exit 1
uv run --offline --no-project python -B "$src/tso-payload-witness.py" selftest "$tmp/tso-payload-peer"
mv "$tmp/tso-payload-peer" "$out/tso-payload-peer"
(cd "$out" && sha256sum tso-payload-peer > tso-payload-peer-x86_64.sha256)
