# Shared configuration and build primitives for the Wave 7 validation paths.
set -euo pipefail
shopt -s nullglob
cache=.wave7-toolchain-cache
recipe=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
build() {
    make -j"$(nproc)" BUILD_LOG=1 "$@" ||
        ret=$? "$recipe/show_build_failures.sh"
}
configure() {
    # Use the same board/toolchain selection as the normal source build.
    # Exhaustive package selection is explicitly opt-in.
    cat scripts/wave7/acer-wave7.config > .config
    cat >> .config <<'CONFIG'
CONFIG_AUTOREMOVE=y
CONFIG_CCACHE=y
CONFIG
    if [[ "${2:-}" == all ]]; then printf '%s\n' CONFIG_ALL=y CONFIG_ALL_KMODS=y >> .config; fi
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
