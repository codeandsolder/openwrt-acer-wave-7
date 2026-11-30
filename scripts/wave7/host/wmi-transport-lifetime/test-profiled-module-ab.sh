#!/usr/bin/env bash
# Execute the actual selected-profile orchestration with a fake supervisor.
set -Eeuo pipefail
cd "$(dirname "$(realpath "$0")")"
script=$PWD/run-profiled-module-ab.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail(){ echo "fixture failure: $*" >&2; exit 17; }
for selection in default irq both; do
    for scenario in success reuse-success reuse-failure baseline-failure candidate-failure comparison-failure; do
        root="$tmp/$selection-$scenario"
        parent="$root/parent"
        candidate="$root/candidate"
        prev="$parent/runs/native-old"
        out="$root/out"
        mkdir -p "$prev" "$out"
        trace="$root/trace"
        touch "$trace"
        loads=$selection
        # Exercise the actual selection and execution code, not a copy.
        a_mode=--single-link
        b_mode=--single-link
        irq_mode=--irq-diagnostic=reo-all
        resume=''
        reuse=''
        t=fixture/native
        h=fixture
        band=6
        if [[ $scenario == reuse-* ]]; then
            reuse="$root/prior"
            mkdir "$reuse"
        fi
        uv(){
            if [[ "$*" == "run --offline --no-project python -B $h/reuse-module-control.py $reuse $prev $candidate $out/contrast-plan.json $band" ]]; then
                echo reuse >> "$trace"
                [[ $scenario != reuse-failure ]] || return 1
                jq -n --arg p "$prev/client-ab-control" '{controls:{default:$p,spread:$p}}'
                return
            fi
            [[ "$*" == "run --offline --no-project python -B $h/module-ab-summary.py $out "* ]]
            printf 'summary %s\n' "${@: -1}" >> "$trace"
            echo '{}'
        }
        source <(sed -n '/^case "\$loads" in$/,/^esac$/p' "$script")
        if [[ $scenario == reuse-success ]]; then
            mkdir "$prev/client-ab-control"
            echo exit=0 > "$prev/client-ab-control/status"
        fi
        run_load(){
            printf 'load %s %s\n' "$2" "$3" >> "$trace"
            [[ "$scenario:$2" != baseline-failure:a-* ]] || return 1
            [[ "$scenario:$2" != candidate-failure:b-* ]] || return 1
            return 0
        }
        contrast(){
            printf 'compare %s %s %s\n' "$1" "$2" "$3" >> "$trace"
            [[ "$scenario:$3" != comparison-failure:ab-* ]]
        }
        bash(){
            [[ "$1:$2" == "$t:--run-native" ]]
            local target=$3 prior=$4 predecessor=$5 run="$3/runs/native-new"
            if [[ "$target" == "$candidate" ]]; then
                [[ "$prior" == "$parent" && "$predecessor" == "$prev" ]]
                echo candidate >> "$trace"
            else
                [[ "$target" == "$parent" && "$prior" == "$candidate" &&
                   "$predecessor" == "$candidate/runs/native-new" ]]
                echo restore >> "$trace"
            fi
            mkdir -p "$run"
            echo SOAK_PASS > "$run/status"
            echo "RUN_DIR=$run"
        }
        # The child has errexit active. Do not execute it as an if-condition,
        # since Bash suppresses errexit in all nested functions in that case.
        set +e
        ( set -e; source <(sed -n '/^load_selected(){/,$p' "$script") )
        rc=$?
        set -e
        if [[ $scenario == success || $scenario == reuse-success ]]; then
            [[ $rc == 0 && -s $out/restored-run.txt ]]
            expected_loads=3
            if [[ $scenario == reuse-success ]]; then
                expected_loads=2
                rg -qx reuse "$trace"
                ! rg -q '^load a-' "$trace"
            fi
            [[ $(rg -c '^load ' "$trace") == $(("${#profiles[@]}" * expected_loads)) ]]
            [[ $(rg -c '^compare ' "$trace") == $(("${#profiles[@]}" * 3)) ]]
            for profile in "${profiles[@]}"; do
                mode=$a_mode
                [[ $profile != spread ]] || mode=$irq_mode
                for phase in b a2; do rg -qx "load $phase-$profile $mode" "$trace"; done
                if [[ $scenario == reuse-success ]]; then
                    [[ $(cat "$out/a-$profile-dir.txt") == "$prev/client-ab-control" ]]
                else
                    rg -qx "load a-$profile $mode" "$trace"
                fi
                rg -qx "compare a-$profile b-$profile ab-$profile" "$trace"
                rg -qx "compare a-$profile a2-$profile drift-$profile" "$trace"
                rg -qx "compare a2-$profile b-$profile a2b-$profile" "$trace"
                rg -qx "summary $profile" "$trace"
                [[ $(cat "$out/summary-$profile.json") == '{}' ]]
            done
        elif [[ $scenario == baseline-failure || $scenario == reuse-failure ]]; then
            [[ $rc != 0 && ! -e $out/candidate-run.txt ]]
            ! rg -qx candidate "$trace"
        else
            [[ $rc == 17 && -s $out/restored-run.txt ]]
            rg -qx restore "$trace"
            ! rg -q '^load a2-' "$trace"
        fi
    done
done
echo PROFILED_MODULE_AB_PASS
