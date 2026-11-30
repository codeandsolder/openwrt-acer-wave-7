#!/usr/bin/env bash
# Execute the actual qualification/restoration orchestration, not a copy.
set -Eeuo pipefail
cd "$(dirname "$(realpath "$0")")"
script=$PWD/run-guarded-native-load.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail(){ echo "fixture failure: $*" >&2; exit 17; }
for scenario in keep restore load-failure rolled-back restoration-failure; do
    candidate="$tmp/$scenario/candidate"
    parent="$tmp/$scenario/parent"
    prev="$parent/runs/native-old"
    out="$candidate/harness-verification/run"
    mkdir -p "$prev" "$out"
    h=fixture
    t=fixture/native
    disposition=--keep-qualified
    [[ $scenario != restore && $scenario != restoration-failure ]] || disposition=--restore
    bash(){
        if [[ $1 == "$t" ]]; then
            [[ $2 == --run-native ]]
            local target=$3 source=$4 predecessor=$5 run="$3/runs/native-new"
            mkdir -p "$run"
            echo "RUN_DIR=$run"
            if [[ $target == "$candidate" ]]; then
                [[ $source == "$parent" && $predecessor == "$prev" ]]
                if [[ $scenario == rolled-back ]]; then echo ROLLED_BACK > "$run/status"
                else echo SOAK_PASS > "$run/status"; fi
            else
                [[ $source == "$candidate" && $predecessor == "$candidate/runs/native-new" ]]
                if [[ $scenario == restoration-failure ]]; then echo ROLLED_BACK > "$run/status"
                else echo SOAK_PASS > "$run/status"; fi
            fi
        else
            [[ $1 == "$h/run-band-load.sh" && $2 == "$candidate/runs/native-new" ]]
            mkdir -p "$3"
            if [[ $scenario == load-failure ]]; then return 42; fi
            echo 'BAND_LOAD_COMPLETE now' > "$3/wrapper.log"
        fi
    }
    # Separate shell for the real fail()/exit paths.
    rc=0
    ( set -- --single-link; source <(sed -n '/^bash "\$t" --run-native "\$candidate"/,$p' "$script") ) || rc=$?
    case "$scenario" in
        keep)
            [[ $rc == 0 && ! -e $out/restored-run.txt && -s $out/load-dir.txt ]] ;;
        restore)
            [[ $rc == 0 && $(cat "$out/restored-run.txt") == "$parent/runs/native-new" ]] ;;
        load-failure)
            [[ $rc == 17 && $(cat "$out/restored-run.txt") == "$parent/runs/native-new" ]] ;;
        rolled-back)
            [[ $rc == 17 && ! -e $out/load-dir.txt && ! -e $out/restored-run.txt ]] ;;
        restoration-failure)
            [[ $rc == 17 && ! -e $out/restored-run.txt ]] ;;
    esac
done
echo GUARDED_NATIVE_LOAD_TEST_PASS
