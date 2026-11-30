#!/usr/bin/env bash
# Verify file-based host compiler invocation, standalone staging resolution
# and cleanup without invoking a real unmanaged compiler.
set -euo pipefail
root=$(git rev-parse --show-toplevel)
probe="$root/config/check-hostcxx.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
for host in staging_dir/host alternate; do
    mkdir -p "$host/bin"
    cat > "$host/bin/g++" <<'MOCK'
#!/bin/sh
set -eu
[ "$#" = 4 ]
[ "$1" = -c ]
[ "$3" = -o ]
[ -f "$2" ] && [ ! -e "$4" ]
[ "${2%/*}" = "${4%/*}" ]
rg -Fq '#if __clang__' "$2"
rg -Fq '__GNUC_MINOR__ < 2' "$2"
if rg -Fq '__GNUC__ < 999' "$2"; then exit 1; fi
rg -Fq '__GNUC__ < 10' "$2"
printf 'object' > "$4"
MOCK
    chmod +x "$host/bin/g++"
done
test "$(STAGING_DIR_HOST= sh "$probe" 10 2 12)" = y
test "$(STAGING_DIR_HOST="$tmp/alternate" sh "$probe" 10 2 12)" = y
test "$(STAGING_DIR_HOST="$tmp/alternate" sh "$probe" 999 2 12)" = n
test "$(STAGING_DIR_HOST="$tmp/missing" sh "$probe" 10 2 12)" = n
test -z "$(find staging_dir/host alternate -maxdepth 1 -name '.hostcxx.*' -print)"
echo WAVE7_HOSTCXX_PROBE_PASS
