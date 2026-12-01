#!/usr/bin/env bash
set -euo pipefail
scripts=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
repo=$tmp/repo
git init -q "$repo"
git -C "$repo" config user.name CI
git -C "$repo" config user.email ci@example.invalid
cd "$repo"
mkdir -p target/linux/qualcommbe/ipq53xx package/example toolchain
touch target/linux/qualcommbe/ipq53xx/target.mk package/example/Makefile
echo initial > toolchain/Makefile
git add .
git commit -qm initial
base=$(git rev-parse HEAD)
echo CONFIG_TARGET_qualcommbe_ipq53xx=y > "$tmp/config"
key=$(bash "$scripts/wave7-toolchain-key.sh" "$repo" "$tmp/config")
# Validation-only recipe edits must not invalidate compiler provenance.
# Actual preparation, common configuration, key policy and build helper
# changes must invalidate it. Test the real key script, not a mock.
mkdir "$tmp/recipe"
cp "$scripts/"{wave7-ci-build,wave7-ci-common,wave7-toolchain-prepare,wave7-toolchain-key,show_build_failures}.sh "$tmp/recipe/"
recipe_key(){ bash "$tmp/recipe/wave7-toolchain-key.sh" "$repo" "$tmp/config"; }
test "$key" = "$(recipe_key)"
printf '\n# validation-only change\n' >> "$tmp/recipe/wave7-ci-build.sh"
test "$key" = "$(recipe_key)"
for input in wave7-ci-common wave7-toolchain-prepare wave7-toolchain-key show_build_failures; do
    printf '\n# preparation change\n' >> "$tmp/recipe/$input.sh"
    test "$key" != "$(recipe_key)"
    cp "$scripts/$input.sh" "$tmp/recipe/"
    test "$key" = "$(recipe_key)"
done

echo patch > target/linux/qualcommbe/ipq53xx/test.patch
git add .
git commit -qm kernel
bash "$scripts/wave7-ci-plan.sh" "$repo" push '' "$base" "$tmp/plan"
grep -Fxq mode=kernel "$tmp/plan"
test "$key" = "$(bash "$scripts/wave7-toolchain-key.sh" "$repo" "$tmp/config")"
harness_base=$(git rev-parse HEAD)
mkdir -p scripts/wave7/host
echo fixture > scripts/wave7/host/test.py
git add .
git commit -qm harness
: > "$tmp/plan"
bash "$scripts/wave7-ci-plan.sh" "$repo" push '' "$harness_base" "$tmp/plan"
grep -Fxq mode=none "$tmp/plan"
test "$key" = "$(bash "$scripts/wave7-toolchain-key.sh" "$repo" "$tmp/config")"
firmware_base=$(git rev-parse HEAD)
echo fixture > scripts/wave7/stage-firmware.sh
git add .
git commit -qm firmware
: > "$tmp/plan"
bash "$scripts/wave7-ci-plan.sh" "$repo" push '' "$firmware_base" "$tmp/plan"
grep -Fxq mode=board "$tmp/plan"
package_base=$(git rev-parse HEAD)
mkdir -p package/libs/duplicate/src package/utils/duplicate
echo fixture > package/libs/duplicate/Makefile
echo source > package/libs/duplicate/src/Makefile
echo fixture > package/utils/duplicate/Makefile
echo change > package/example/Makefile
git add .
git commit -qm package
: > "$tmp/plan"
bash "$scripts/wave7-ci-plan.sh" "$repo" push '' "$package_base" "$tmp/plan"
grep -Fxq mode=packages "$tmp/plan"
grep -Fxq 'packages=example libs/duplicate utils/duplicate' "$tmp/plan"
: > "$tmp/plan"
bash "$scripts/wave7-ci-plan.sh" "$repo" push '' "$base" "$tmp/plan"
grep -Fxq mode=board "$tmp/plan"
grep -Fxq 'packages=example libs/duplicate utils/duplicate' "$tmp/plan"
# A synthetic pull-request merge must use its first parent and obtain
# exactly the same scope as the subsequent main push.
current_branch=$(git symbolic-ref --short HEAD)
git switch -qc fixture-pr "$package_base"
echo PR > package/example/Makefile
git commit -qam 'PR package'
git switch -q "$current_branch"
pr_base=$(git rev-parse HEAD)
# Avoid a fixture-only conflict in the same file.
git merge --no-ff -s ours --no-commit fixture-pr >/dev/null
git show fixture-pr:package/example/Makefile > package/example/Makefile
git add package/example/Makefile
git commit -qm 'PR synthetic merge'
: > "$tmp/pr-plan"
: > "$tmp/push-plan"
bash "$scripts/wave7-ci-plan.sh" "$repo" pull_request '' '' "$tmp/pr-plan"
bash "$scripts/wave7-ci-plan.sh" "$repo" push '' "$pr_base" "$tmp/push-plan"
cmp "$tmp/pr-plan" "$tmp/push-plan"
grep -Fxq packages=example "$tmp/pr-plan"
delete_base=$(git rev-parse HEAD)
git rm -qr package/utils/duplicate
git commit -qm removed-package
: > "$tmp/plan"
bash "$scripts/wave7-ci-plan.sh" "$repo" push '' "$delete_base" "$tmp/plan"
grep -Fxq mode=board "$tmp/plan"
grep -Fxq packages= "$tmp/plan"

for input in wave7-ci-common wave7-toolchain-prepare wave7-toolchain-key show_build_failures; do
    recipe_base=$(git rev-parse HEAD)
    mkdir -p .github/workflows/scripts
    echo fixture > ".github/workflows/scripts/$input.sh"
    git add .
    git commit -qm "change $input"
    : > "$tmp/plan"
    bash "$scripts/wave7-ci-plan.sh" "$repo" push '' "$recipe_base" "$tmp/plan"
    grep -Fxq mode=kernel "$tmp/plan"
done

for mode in kernel board packages prebuild; do
    : > "$tmp/plan"
    bash "$scripts/wave7-ci-plan.sh" "$repo" workflow_dispatch "$mode" '' "$tmp/plan"
    grep -Fxq "mode=$mode" "$tmp/plan"
    if [[ "$mode" == packages ]]; then grep -Fxq packages=all "$tmp/plan"
    else grep -Fxq packages= "$tmp/plan"; fi
done
: > "$tmp/plan"
bash "$scripts/wave7-ci-plan.sh" "$repo" push '' '' "$tmp/plan"
grep -Fxq mode=board "$tmp/plan"
grep -Fxq packages= "$tmp/plan"

echo changed > toolchain/Makefile
git add .
git commit -qm toolchain
test "$key" != "$(bash "$scripts/wave7-toolchain-key.sh" "$repo" "$tmp/config")"
git rm -q target/linux/qualcommbe/ipq53xx/target.mk
git commit -qm missing
for event in push pull_request workflow_dispatch; do
    if bash "$scripts/wave7-ci-plan.sh" "$repo" "$event" kernel "$base" "$tmp/plan"; then
        echo "Missing target was accepted for $event" >&2
        exit 1
    fi
done
echo 'Wave 7 CI scope and toolchain provenance tests passed'

bash "$scripts/test-wave7-package-scope.sh"

bash "$scripts/test-wave7-toolchain-cache.sh"
