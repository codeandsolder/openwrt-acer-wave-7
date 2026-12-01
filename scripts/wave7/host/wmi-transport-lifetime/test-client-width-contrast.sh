#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$(realpath "$0")")"
script=$PWD/run-client-width-contrast.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for scenario in normal bad-a bad-b bad-a2; do
    h=fixture; run=run; base=base; out=$tmp/$scenario; mkdir "$out"
    contrast_load_output(){ printf '%s/%s\n' "$out" "$3"; }
    fail(){ exit 17; }
    bash(){
        [[ $1 == "$h/run-association-diagnostic.sh" && $2 == "$run" ]]
        label=${3##*/}
        echo "CASE $label ${4:-normal}"
        if [[ $scenario == bad-$label ]]; then return 42; fi
        [[ ( $label == b && $# == 4 && $4 == --client-5g80 ) || ( $label != b && $# == 3 ) ]]
        mkdir "$3"; touch "$3/diagnostic.sha256"
    }
    sha256sum(){ return 0; }
    uv(){ printf '{"verdict":"fixture"}\n'; }
    rc=0
    log=$(source <(sed -n '/^cases=()/,$p' "$script")) || rc=$?
    case $scenario in
        normal) [[ $rc == 0 && $log == *$'CASE a normal\nCASE b --client-5g80\nCASE a2 normal\nCLIENT_WIDTH_CONTRAST_COMPLETE '* ]] ;;
        bad-a) [[ $rc == 17 && $log == 'CASE a normal' ]] ;;
        bad-b) [[ $rc == 17 && $log == $'CASE a normal\nCASE b --client-5g80' ]] ;;
        bad-a2) [[ $rc == 17 && $log == $'CASE a normal\nCASE b --client-5g80\nCASE a2 normal' ]] ;;
    esac
done
echo CLIENT_WIDTH_CONTRAST_SEQUENCE_PASS
