#!/usr/bin/env bash
# Identity of the actual toolchain inputs, resolved canonical configuration,
# immutable buildworker image and the build recipe. Board/kernel patches
# outside these build-system inputs do not invalidate the compiler.
set -euo pipefail
if (( $# != 2 )); then
    echo "usage: $0 SOURCE RESOLVED_CONFIG" >&2
    exit 2
fi
source=$1
config=$2
recipe=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
{
    printf '%s\n' 'wave7-toolchain-v3' 'sha256:3d9edeb63c9bee5151b314f9620d9565657abba6e1450b2959e66bdeade286fe'
    git -C "$source" ls-tree -r -z --full-tree HEAD -- \
        Makefile rules.mk Config.in feeds.conf.default \
        include tools toolchain config scripts \
        package/Makefile package/libs/toolchain \
        target/Makefile target/toolchain \
        target/linux/qualcommbe/Makefile \
        target/linux/qualcommbe/ipq53xx/target.mk |
        while IFS= read -r -d '' entry; do
            case "${entry#*$'\t'}" in
                scripts/wave7/*) ;; # Board lab tools are not compiler inputs.
                *) printf '%s\0' "$entry" ;;
            esac
        done
    sha256sum "$config" \
        "$recipe/wave7-ci-common.sh" \
        "$recipe/wave7-toolchain-prepare.sh" \
        "$recipe/wave7-toolchain-key.sh" \
        "$recipe/show_build_failures.sh" | cut -d' ' -f1
} | sha256sum | cut -d' ' -f1
