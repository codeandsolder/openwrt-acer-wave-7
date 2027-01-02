#!/usr/bin/env bash
# Incremental, normal-board validation on a managed sccache build host.
# Never select the exhaustive OpenWrt package or kernel module matrices here.
set -euo pipefail
if (( $# < 2 || $# > 3 )); then
    echo "usage: $0 BASE NEW_EVIDENCE_DIRECTORY [JOBS]" >&2
    exit 2
fi
root=$(git rev-parse --show-toplevel)
cd "$root"
base=$(git rev-parse --verify "$1^{commit}")
output=$(realpath -m "$2")
jobs=${3:-5}
[[ "$jobs" =~ ^[1-9][0-9]*$ ]]
[[ -z $(git status --porcelain --untracked-files=normal) ]] || {
    echo 'Use a clean dedicated source worktree' >&2
    exit 2
}
[[ ! -e "$output" && ! -L "$output" ]]
case "$output/" in "$root/"*) echo 'Keep evidence outside the source tree' >&2; exit 2;; esac
command -v sccache >/dev/null
mkdir "$output"
exec > >(tee "$output/build.log") 2>&1
recipe="$root/.github/workflows/scripts"
bash "$recipe/wave7-ci-plan.sh" "$root" push '' "$base" "$output/plan"
mode=$(sed -n 's/^mode=//p' "$output/plan")
scope=$(sed -n 's/^packages=//p' "$output/plan")
[[ "$scope" != all ]]
if [[ "$mode" == none ]]; then
    echo 'HOST_FIXTURES_ONLY (no board source change)'
    exit 0
fi
source "$recipe/wave7-ci-build.sh"
validate_package_scope "$mode" "$scope"
build() {
    make -j"$jobs" BUILD_LOG=1 "$@"
}
if [[ ! -f .config ]]; then
    cp scripts/wave7/acer-wave7.config .config
    printf '%s\n' CONFIG_EXTERNAL_SCCACHE=y >> .config
fi
check_config() {
    grep -Fxq CONFIG_EXTERNAL_SCCACHE=y .config
    grep -Fxq CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7=y .config
    grep -Fxq CONFIG_KERNEL_WERROR=y .config
    if grep -Eq '^CONFIG_ALL(_KMODS)?=y$' .config; then
        echo 'Exhaustive package or module selection is unsupported' >&2
        return 1
    fi
}
check_config
make defconfig
check_config
cp .config "$output/config"
build tools/install
build toolchain/install
build target/linux/prepare PATCH="patch --fuzz=0"
build target/compile PATCH="patch --fuzz=0"
build package/linux/compile
build package/kernel/mac80211/compile PATCH="patch --fuzz=0"
if [[ "$mode" == board ]]; then build package/compile; fi
if [[ -n "$scope" ]]; then
    # DEVELOPER=1 propagates to every dependency, forcing even x86-only
    # libquadmath on the Acer target. Use the same profile rules as CI.
    echo 'Scoped compile targets honor .config. Unselected variants may be skipped.'
    compile_packages "$scope"
fi
check_config
[[ -z $(git status --porcelain --untracked-files=normal) ]]
printf 'WAVE7_LOCAL_BUILD_PASS sha=%s mode=%s packages=%s\n' "$(git rev-parse HEAD)" "$mode" "$scope"
