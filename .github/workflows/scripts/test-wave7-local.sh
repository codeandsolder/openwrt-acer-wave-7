#!/usr/bin/env bash
# Test build selection using mock commands, never a real unmanaged compiler.
set -euo pipefail
root=$(git rev-parse --show-toplevel)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/repo"
mkdir "$repo" "$tmp/bin"
cd "$repo"
git init -q
git config user.name CI
git config user.email ci@example.invalid
mkdir -p scripts/wave7/host .github/workflows/scripts target/linux/qualcommbe/ipq53xx package/example include
cp "$root/scripts/wave7/host/validate-local.sh" scripts/wave7/host/
cp "$root/scripts/wave7/acer-wave7.config" scripts/wave7/
cp "$root/.github/workflows/scripts/"{wave7-ci-plan,wave7-ci-build,wave7-ci-common}.sh .github/workflows/scripts/
touch target/linux/qualcommbe/ipq53xx/target.mk package/example/Makefile
printf '.config\n' > .gitignore
git add .
git commit -qm fixture
base=$(git rev-parse HEAD)
cat > "$tmp/bin/make" <<'MOCK'
#!/bin/bash
set -eu
printf '%s\n' "$*" >> "$MOCK_LOG"
for arg in "$@"; do
    if [[ "$arg" == DEVELOPER=1 ]]; then exit 1; fi
done
if grep -Eq '^CONFIG_ALL(_KMODS)?=y$' .config; then exit 1; fi
MOCK
printf '#!/bin/sh\nexit 99\n' > "$tmp/bin/sccache"
chmod +x "$tmp/bin/"*
run(){
    PATH="$tmp/bin:$PATH" MOCK_LOG="$tmp/commands" bash scripts/wave7/host/validate-local.sh "$1" "$tmp/$2" 3
}
# The fake sccache must only be discovered, never invoked by these mocks.
echo change > package/example/Makefile
git commit -qam package
run "$base" scoped
grep -Fxq 'mode=packages' "$tmp/scoped/plan"
grep -Fxq -- '-j3 BUILD_LOG=1 package/example/compile' "$tmp/commands"
if grep -Fxq -- '-j3 BUILD_LOG=1 package/compile' "$tmp/commands"; then exit 1; fi
grep -Fxq CONFIG_EXTERNAL_SCCACHE=y "$tmp/scoped/config"
shared=$(git rev-parse HEAD)
echo fixture > include/rules.mk
git add .
git commit -qm shared
: > "$tmp/commands"
run "$shared" board
grep -Fxq 'mode=board' "$tmp/board/plan"
grep -Fxq -- '-j3 BUILD_LOG=1 package/compile' "$tmp/commands"
: > "$tmp/commands"
run "$base" mixed
grep -Fxq 'mode=board' "$tmp/mixed/plan"
grep -Fxq -- '-j3 BUILD_LOG=1 package/compile' "$tmp/commands"
grep -Fxq -- '-j3 BUILD_LOG=1 package/example/compile' "$tmp/commands"
# Local routine validation must refuse an exhaustive profile before invoking make.
for option in CONFIG_ALL CONFIG_ALL_KMODS; do
    cp "$tmp/scoped/config" .config
    printf '%s=y\n' "$option" >> .config
    : > "$tmp/commands"
    if run "$shared" "rejected-$option"; then exit 1; fi
    [[ ! -s "$tmp/commands" ]]
done
echo WAVE7_LOCAL_SELECTION_PASS
