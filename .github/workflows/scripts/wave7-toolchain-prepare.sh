#!/usr/bin/env bash
# Build or restore only the source-matched compiler archive.
source "$(dirname "${BASH_SOURCE[0]}")/wave7-ci-common.sh"
verify_cache() {
    local expected=$1 file
    [[ -d "$cache" && ! -L "$cache" ]] || return 1
    for file in inputs SHA256SUMS host-tools.tar.zst toolchain.tar.zst; do
        [[ -f "$cache/$file" && ! -L "$cache/$file" ]] || return 1
    done
    [[ $(cat "$cache/inputs") == "$expected" ]] || return 1
    # Require exactly the two expected archives, not an arbitrary
    # subset of paths accepted by sha256sum -c.
    local -a sums
    mapfile -t sums < "$cache/SHA256SUMS"
    (( ${#sums[@]} == 2 )) || return 1
    [[ "${sums[0]}" =~ ^[0-9a-f]{64}[[:blank:]][[:blank:]]host-tools[.]tar[.]zst$ ]] || return 1
    [[ "${sums[1]}" =~ ^[0-9a-f]{64}[[:blank:]][[:blank:]]toolchain[.]tar[.]zst$ ]] || return 1
    (cd "$cache" && sha256sum --strict -c SHA256SUMS)
}
case "${1:-}" in
    identity)
        # Fixed toolchain configuration, independent of kernel/package mode.
        configure kernel
        key=$(bash "$recipe/wave7-toolchain-key.sh" "$PWD" "$PWD/.config")
        printf 'key=%s\n' "$key" >> "$2"
        ;;
    prepare)
        key=$2
        [[ "$key" =~ ^[0-9a-f]{64}$ ]]
        if [[ "${3:-}" == true ]]; then
            verify_cache "$key"
            ./scripts/ext-tools.sh --tools "$cache/host-tools.tar.zst"
            echo "Restored source-matched Wave 7 host tools and compiler"
        else
            mkdir -p "$cache"
            build tools/install
            build toolchain/install
            build target/toolchain/compile
            archives=(bin/targets/qualcommbe/ipq53xx/openwrt-toolchain*.tar.*)
            (( ${#archives[@]} == 1 ))
            mv -- "${archives[0]}" "$cache/toolchain.tar.zst"
            tar -I 'zstd -T0 -3' -cf "$cache/host-tools.tar.zst" staging_dir/host build_dir/host
            printf '%s\n' "$key" > "$cache/inputs"
            (cd "$cache" && sha256sum host-tools.tar.zst toolchain.tar.zst > SHA256SUMS)
        fi
        ;;
    *) echo "usage: $0 identity|prepare ..." >&2; exit 2 ;;
esac
