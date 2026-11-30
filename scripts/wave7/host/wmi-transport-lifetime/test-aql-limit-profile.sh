#!/usr/bin/env bash
# Execute the actual AP policy transaction against a mock debugfs writer.
set -Eeuo pipefail
cd "$(dirname "$(realpath "$0")")"
source ap-debugfs-reader.sh
script=$PWD/ap-aql-limit-profile.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for scenario in success write-failure readback-failure drain-failure reboot invalid-limit; do
    phy="$tmp/$scenario"
    mkdir "$phy"
    printf '1\n' > "$phy/aql_enable"
    printf '24000\n' > "$phy/aql_threshold"
    printf 'AC AQL limit low AQL limit high\nVO 5000 12000\nVI 5000 12000\nBE 5000 12000\nBK 5000 12000\nBC/MC 50000\n' > "$phy/aql_txq_limit"
    printf 'AC AQL pending\nVO 0 us\nVI 0 us\nBE 0 us\nBK 0 us\nBC/MC 0 us\ntotal 0 us\n' > "$phy/aql_pending"
    cp "$phy/aql_txq_limit" "$phy/original"
    boot=fixture
    seconds=335
    requested=18000
    [[ $scenario != invalid-limit ]] || requested=24001
    changed_boot=0
    source <(sed -n '/^policy(){/,/^healthy$/p' "$script" | head -n -1)
    same_boot(){ (( ! changed_boot )); }
    healthy(){ same_boot; }
    iw(){ if [[ $1 == phy ]]; then echo 'Airtime Queue Limits (AQL)'; fi; }
    write_be(){
        local high=$2
        if [[ $scenario == write-failure && $high == 18000 ]]; then return 1; fi
        if [[ $scenario == readback-failure && $high == 18000 ]]; then high=18004; fi
        printf '%s %s\n' "$1" "$high" >> "$phy/writes"
        awk -v low="$1" -v high="$high" '$1=="BE" {$2=low;$3=high} {print}' "$phy/aql_txq_limit" > "$phy/next"
        mv "$phy/next" "$phy/aql_txq_limit"
    }
    sleep(){
        if [[ $1 == 335 ]]; then
            case "$scenario" in
                reboot) changed_boot=1 ;;
                drain-failure) sed -i 's/BE 0 us/BE 4 us/' "$phy/aql_pending" ;;
            esac
        fi
    }
    set +e
    ( set -e; source <(sed -n '/^healthy$/,$p' "$script") ) > "$phy/trace" 2>&1
    rc=$?
    set -e
    case "$scenario" in
        success)
            [[ $rc == 0 ]]
            cmp "$phy/original" "$phy/aql_txq_limit"
            rg -qx 'AQL_LIMIT_END rc=0' "$phy/trace"
            [[ $(wc -l < "$phy/writes") == 2 ]] ;;
        write-failure|readback-failure|drain-failure)
            [[ $rc != 0 ]]
            cmp "$phy/original" "$phy/aql_txq_limit"
            rg -qx 'AQL_LIMIT_RESTORE' "$phy/trace" ;;
        reboot)
            [[ $rc != 0 && $(wc -l < "$phy/writes") == 1 ]]
            ! rg -qx 'AQL_LIMIT_RESTORE' "$phy/trace" ;;
        invalid-limit)
            [[ $rc != 0 && ! -e $phy/writes ]]
            cmp "$phy/original" "$phy/aql_txq_limit" ;;
    esac
done
echo AQL_LIMIT_TRANSACTION_PASS
