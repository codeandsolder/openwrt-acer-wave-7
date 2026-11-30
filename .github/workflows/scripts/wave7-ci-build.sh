#!/usr/bin/env bash
# Run inside the pinned OpenWrt buildworker as buildbot, in the source root.
set -euo pipefail
shopt -s nullglob
cache=.wave7-toolchain-cache
recipe=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
build() {
    make -j"$(nproc)" BUILD_LOG=1 "$@" ||
        ret=$? .github/workflows/scripts/show_build_failures.sh
}
configure() {
    # Use the same board/toolchain selection as the normal source build.
    # Hosted validation deliberately selects more packages than the image.
    cat scripts/wave7/acer-wave7.config > .config
    cat >> .config <<'CONFIG'
CONFIG_AUTOREMOVE=y
CONFIG_CCACHE=y
CONFIG_ALL_KMODS=y
CONFIG
    if [[ "$1" == packages ]]; then printf '%s\n' CONFIG_ALL=y >> .config; fi
    make defconfig
    grep -Fxq CONFIG_TARGET_qualcommbe=y .config
    grep -Fxq CONFIG_TARGET_qualcommbe_ipq53xx=y .config || {
        echo "Kconfig did not select the Wave 7 subtarget" >&2
        exit 1
    }
    grep -Fxq CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7=y .config
    grep -Fxq CONFIG_GCC_USE_VERSION_14=y .config
    grep -Fxq CONFIG_CCACHE=y .config
}
check_tree() {
    local destination=$1
    if git diff --exit-code; then return; fi
    mkdir -p "$destination"
    while IFS= read -r -d '' file; do
        if [[ -f "$file" ]]; then cp --parents -- "$file" "$destination/"; fi
    done < <(git diff --name-only -z)
    echo "Source fixups are required; see the uploaded artifacts" >&2
    return 1
}
# Reject malformed/ambiguous plans before modifying the build tree. Scope
# entries are complete paths below package/, not OpenWrt basename aliases.
validate_package_scope() {
    local mode=$1 scope=$2 package
    [[ "$mode" == kernel || "$mode" == packages ]] || return 1
    if [[ "$mode" == kernel ]]; then
        [[ -z "$scope" ]]
        return
    fi
    [[ -n "$scope" ]] || return 1
    [[ "$scope" != all ]] || return 0
    [[ "$scope" =~ ^[-A-Za-z0-9_./+[:blank:]]+$ ]] || return 1
    local -a packages
    read -r -a packages <<< "$scope"
    (( ${#packages[@]} > 0 )) || return 1
    for package in "${packages[@]}"; do
        [[ "$package" =~ ^[A-Za-z0-9_+-][A-Za-z0-9_.+-]*(/[A-Za-z0-9_+-][A-Za-z0-9_.+-]*)*$ ]] || return 1
        [[ "$package" != all ]] || return 1
        [[ $(git cat-file -t "HEAD:package/$package/Makefile" 2>/dev/null) == blob ]] || return 1
    done
}
check_package_sources() {
    local scope=$1 package
    if [[ "$scope" == all ]]; then
        build package/download package/check FIXUP=1 || return
    else
        local -a packages
        read -r -a packages <<< "$scope"
        for package in "${packages[@]}"; do
            build "package/$package/download" "package/$package/check" FIXUP=1 || return
        done
    fi
    check_tree packages-fixed
}
compile_packages() {
    local scope=$1 package
    if [[ "$scope" == all ]]; then
        build package/compile
    else
        # The top-level package targets include OpenWrt's generated
        # dependency closure. Keep all-package selection available so
        # changed package variants are not silently omitted.
        local -a packages
        read -r -a packages <<< "$scope"
        for package in "${packages[@]}"; do
            build "package/$package/compile" || return
        done
    fi
}
main() {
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
            test "$(cat "$cache/inputs")" = "$key"
            (cd "$cache" && sha256sum -c SHA256SUMS)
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
    validate)
        mode=$2
        packages=$3
        validate_package_scope "$mode" "$packages" || { echo "Invalid package scope" >&2; exit 2; }
        configure "$mode"
        native_gcc=$(sed -n 's/^CONFIG_GCC_VERSION="\(.*\)"$/\1/p' .config)
        [[ "$native_gcc" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
        # Both cold and warm validation use the exact same external compiler.
        # Remove the now-exported native toolchain build directories to keep
        # enough runner disk space for the actual kernel/packages.
        find build_dir staging_dir -mindepth 1 -maxdepth 1 -type d -name 'toolchain-*' -exec rm -rf -- {} +
        mkdir -p .wave7-external
        tar -xf "$cache/toolchain.tar.zst" -C .wave7-external
        toolchains=(.wave7-external/openwrt-toolchain*/toolchain-*)
        (( ${#toolchains[@]} == 1 ))
        ./scripts/ext-toolchain.sh --toolchain "$PWD/${toolchains[0]}" --overwrite-config --config qualcommbe/ipq53xx
        grep -Fxq CONFIG_TARGET_qualcommbe_ipq53xx=y .config
        grep -Fxq CONFIG_EXTERNAL_TOOLCHAIN=y .config
        grep -Fxq "CONFIG_EXTERNAL_GCC_VERSION=\"$native_gcc\"" .config
        grep -Fxq "CONFIG_GCC_VERSION=\"$native_gcc\"" .config
        grep -Fxq CONFIG_EXTERNAL_TOOLCHAIN_LIBC_USE_MUSL=y .config
        grep -Fxq CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7=y .config
        grep -Fxq CONFIG_CCACHE=y .config
        grep -Fxq CONFIG_KERNEL_WERROR=y .config
        grep -Fxq CONFIG_ALL_KMODS=y .config
        if [[ "$mode" == packages ]]; then grep -Fxq CONFIG_ALL=y .config; fi
        # Use the archive's actual digest, not a mutable version label.
        compiler=$(sha256sum "$cache/toolchain.tar.zst" | cut -d' ' -f1)
        mkdir -p staging_dir/host/etc .ccache
        cat > staging_dir/host/etc/ccache.conf <<CONFIG
compiler_type=gcc
compiler_check=string:$compiler
max_size=2G
depend_mode=true
CONFIG
        export CCACHE_DIR="$PWD/.ccache"
        export CCACHE_CONFIGPATH2="$PWD/staging_dir/host/etc/ccache.conf"
        export MAKEFLAGS="CC_VERSION_TEXT=$compiler"
        ./scripts/diffconfig.sh
        build tools/install
        build toolchain/install
        if [[ "$mode" == packages ]]; then check_package_sources "$packages"; fi
        # Test the actual ordered patch stack on pristine sources. Reject
        # fuzzy hunks without making unrelated offset-only refreshes fail CI.
        # Apply the same strict policy to the backports stack, including
        # kernel-only changes which can affect its exported interfaces.
        build target/linux/prepare PATCH="patch --fuzz=0"
        build target/compile PATCH="patch --fuzz=0"
        build package/linux/compile
        build package/kernel/mac80211/prepare PATCH="patch --fuzz=0"
        build package/kernel/mac80211/compile PATCH="patch --fuzz=0"
        if TOPDIR="$PWD" make -C target/linux dtb -q >/dev/null 2>&1; then
            build target/linux/dtb
        else
            result=$?
            if (( result == 1 )); then build target/linux/dtb; fi
        fi
        # Public CI lacks the intentionally private vendor radio payload.
        # Compile selected packages, but never weaken the image recipe's
        # firmware verification to synthesize a distributable image.
        if [[ "$mode" == packages ]]; then compile_packages "$packages"; fi
        staging_dir/host/bin/ccache -vv --show-stats
        ;;
    *) echo "usage: $0 identity|prepare|validate ..." >&2; exit 2 ;;
esac
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
