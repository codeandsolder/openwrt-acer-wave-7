#!/usr/bin/env bash
# Exercise the real warm restore transaction without building a compiler.
set -euo pipefail
scripts=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
cache=.wave7-toolchain-cache
mkdir "$cache" scripts
printf 'host archive\n' > "$cache/host-tools.tar.zst"
printf 'compiler archive\n' > "$cache/toolchain.tar.zst"
key=$(printf 'fixture' | sha256sum | cut -d' ' -f1)
printf '%s\n' "$key" > "$cache/inputs"
(cd "$cache" && sha256sum host-tools.tar.zst toolchain.tar.zst > SHA256SUMS)
cp "$cache/SHA256SUMS" manifest
cat > scripts/ext-tools.sh <<'MOCK'
#!/bin/sh
set -eu
[ "$#" = 2 ]
[ "$1" = --tools ]
[ "$2" = .wave7-toolchain-cache/host-tools.tar.zst ]
printf 'restored\n' > restored
MOCK
chmod +x scripts/ext-tools.sh
run(){ bash "$scripts/wave7-toolchain-prepare.sh" prepare "$1" true; }
reject(){
    rm -f restored
    if run "${1:-$key}"; then echo 'invalid cache accepted' >&2; exit 1; fi
    test ! -e restored
}
run "$key"
test -f restored
reject "$(printf 'wrong' | sha256sum | cut -d' ' -f1)"
head -n1 manifest > "$cache/SHA256SUMS"
reject
head -n1 manifest >> "$cache/SHA256SUMS"
reject
cp manifest "$cache/SHA256SUMS"
printf 'corrupt\n' >> "$cache/toolchain.tar.zst"
reject
printf 'compiler archive\n' > "$cache/toolchain.tar.zst"
mv "$cache/toolchain.tar.zst" compiler
reject
ln -s ../compiler "$cache/toolchain.tar.zst"
reject
rm "$cache/toolchain.tar.zst"
mv compiler "$cache/toolchain.tar.zst"
run "$key"
test -f restored
echo WAVE7_TOOLCHAIN_CACHE_PASS
