#!/usr/bin/env bash
# Verify the actual build recipe uses exact package targets, not basename
# aliases or an accidental entire-tree compile for a narrow change.
set -euo pipefail
scripts=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$scripts/wave7-ci-build.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
git init -q
git config user.name CI
git config user.email ci@example.invalid
mkdir -p package/{libs,utils}/duplicate package/kernel/mac80211
touch package/{libs,utils}/duplicate/Makefile package/kernel/mac80211/Makefile
git add .
git commit -qm fixture
valid='kernel/mac80211 libs/duplicate utils/duplicate'
validate_package_scope kernel ''
validate_package_scope board ''
validate_package_scope board "$valid"
validate_package_scope packages all
validate_package_scope packages "$valid"
for bad in '' ' ' duplicate 'libs/missing' '../libs/duplicate' 'libs/../utils/duplicate' '/libs/duplicate' 'all libs/duplicate' 'libs/duplicate;echo' $'libs/duplicate\nutils/duplicate'; do
    if validate_package_scope packages "$bad"; then
        echo "accepted bad scope: $bad" >&2
        exit 1
    fi
done
if validate_package_scope kernel all || validate_package_scope board all || validate_package_scope unknown all; then exit 1; fi
build(){ printf 'build %s\n' "$*"; }
check_tree(){ printf 'check_tree %s\n' "$*"; }
actual=$(check_package_sources "$valid"; compile_packages "$valid")
expected=$(cat <<'EOF'
build package/kernel/mac80211/download package/kernel/mac80211/check FIXUP=1
build package/libs/duplicate/download package/libs/duplicate/check FIXUP=1
build package/utils/duplicate/download package/utils/duplicate/check FIXUP=1
check_tree packages-fixed
build package/kernel/mac80211/compile
build package/libs/duplicate/compile
build package/utils/duplicate/compile
EOF
)
test "$actual" = "$expected"
actual=$(check_package_sources all; compile_packages all)
test "$actual" = "$(printf '%s\n' 'build package/download package/check FIXUP=1' 'check_tree packages-fixed' 'build package/compile')"
echo WAVE7_PACKAGE_SCOPE_PASS
