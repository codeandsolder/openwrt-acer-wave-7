#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Exercise real archived stock wireless configs with the target UCI runtime.
set -euo pipefail
umask 077
[[ $# == 4 ]] || { echo "usage: $0 UCODE_EXECUTABLE STOCK_5G_CONFIG STOCK_6G_CONFIG SCRATCH" >&2; exit 2; }
runner=$1
five=$(realpath -e "$2")
six=$(realpath -e "$3")
scratch=$(realpath -e "$4")
helper="$(dirname "$(realpath "$0")")/../prepare-separate-wiphy-config.sh"
work=$(mktemp -d "$scratch/native-config-test.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$work/input" "$work/output" "$work/delta" "$work/override"
# Read both configs with the actual libuci, compare all semantic options
# without exposing credentials. Metadata keys are intentionally ignored.
cat > "$work/compare.uc" <<'UC'
'use strict';
import { cursor } from 'uci';
function require(ok, message) { if (!ok) die(message + '\n'); }
let [dir, band] = ARGV;
function read(which) {
    return cursor(dir + '/' + which, dir + '/delta', dir + '/override').get_all('wireless');
}
function options(section) {
    let result = {};
    for (let k,v in section)
        if (substr(k, 0, 1) != '.')
            result[k] = v;
    return result;
}
function equal(a,b) {
    require(length(keys(a)) == length(keys(b)), 'option inventory differs');
    for (let k,v in a)
        require(k in b && sprintf('%J',v) == sprintf('%J',b[k]), 'option differs: ' + k);
}
let old = read('input'), next = read('output');
require(type(old) == 'object' && type(next) == 'object', 'UCI parse failed');
let extra = 0;
for (let name, section in old) {
    require(next[name] && next[name]['.type'] == section['.type'], 'section missing');
    let expected = options(section);
    if (section['.type'] == 'wifi-device') {
        delete expected.radio;
        if (section.band == band)
            expected.path = 'platform/soc@0/soc@0:wifi';
    } else if (section['.type'] == 'wifi-iface' && section.mlo == '1') {
        delete expected.mlo;
        for (let k in keys(expected))
            if (match(k, /^mlo_/))
                delete expected[k];
        expected.device = 'radio0';
        equal(expected, options(next[name]));
        expected.device = 'radio1';
        require(next[name + '_external']['.type'] == 'wifi-iface', 'external AP missing');
        equal(expected, options(next[name + '_external']));
        extra++;
        continue;
    } else if ((section['.type'] in ['wifi-station','wifi-vlan']) &&
               section.iface && 'wave7_mlo_lab' in section.iface) {
        expected.iface = ['wave7_mlo_lab', 'wave7_mlo_lab_external', 'default_radio0'];
    }
    equal(expected, options(next[name]));
}
require(extra == 1 && length(keys(next)) == length(keys(old)) + extra, 'wrong section inventory');
print('Actual UCI option preservation PASS\n');
UC
for band in 5g 6g; do
    source=$five
    [[ "$band" == 5g ]] || source=$six
    cp "$source" "$work/input/wireless"
    sha256sum "$work/input/wireless" > "$work/source.sha256"
    "$helper" "$runner" "$work/input/wireless" "$band" "$work/output/wireless"
    "$runner" "$work/compare.uc" "$work" "$band"
    sha256sum -c "$work/source.sha256"
    [[ $(stat -c %a "$work/output/wireless") == 600 ]]
    rm "$work/output/wireless"
done
# Extend the real input with station and VLAN policy references plus
# list-valued AP options, using real libuci mutation semantics.
cat > "$work/mutate.uc" <<'UC'
'use strict';
import { cursor } from 'uci';
let [dir, action] = ARGV;
let ctx = cursor(dir + '/input', dir + '/delta', dir + '/override');
if (!ctx.load('wireless')) die('load failed');
const ap = 'wave7_mlo_lab';
function set(name,key,value) {
    if (!ctx.set('wireless',name,key,value)) die('set failed');
}
switch(action) {
case 'policy':
    for (let type in ['wifi-station', 'wifi-vlan']) {
        let name = type == 'wifi-station' ? 'station_policy' : 'vlan_policy';
        if (!ctx.set('wireless',name,type)) die('section failed');
        set(name,'iface',[ap,'default_radio0']);
        set(name,'vid','42');
    }
    set('station_policy','key',"test credential with 'quotes'");
    set('vlan_policy','network',['lan','guest']);
    set(ap,'sae_groups',['19','20','21']);
    break;
case 'path': set('radio1','path','wrong'); break;
case 'index': set('radio1','radio','0'); break;
case 'mode': set(ap,'mode','sta'); break;
case 'identity': set(ap,'ifname','fixed'); break;
case 'encryption': set(ap,'encryption','psk2'); break;
case 'reference': set(ap,'device','radio0 missing'); break;
case 'collision':
    if (!ctx.set('wireless',ap + '_external','wifi-iface')) die('section failed');
    break;
default: die('unknown mutation');
}
if (!ctx.commit('wireless')) die('commit failed');
UC
cp "$six" "$work/input/wireless"
"$runner" "$work/mutate.uc" "$work" policy
"$helper" "$runner" "$work/input/wireless" 6g "$work/output/wireless"
"$runner" "$work/compare.uc" "$work" 6g
# Never replace an existing output.
sha256sum "$work/output/wireless" > "$work/output.sha256"
if "$helper" "$runner" "$work/input/wireless" 6g "$work/output/wireless"; then exit 1; fi
sha256sum -c "$work/output.sha256"
rm "$work/output/wireless"
reject() {
    local reason=$1 band=$2
    sha256sum "$work/input/wireless" > "$work/source.sha256"
    if "$helper" "$runner" "$work/input/wireless" "$band" "$work/output/wireless" > "$work/rejected" 2>&1; then
        echo "Unexpected acceptance: $reason" >&2
        exit 1
    fi
    rg -Fq "$reason" "$work/rejected" || { echo "Wrong rejection: $reason" >&2; exit 1; }
    [[ ! -e "$work/output/wireless" ]]
    sha256sum -c "$work/source.sha256"
}
cp "$six" "$work/input/wireless"
reject 'RF selection differs' 5g
while IFS='|' read -r mutation reason; do
    cp "$six" "$work/input/wireless"
    "$runner" "$work/mutate.uc" "$work" "$mutation"
    reject "$reason" 6g
done <<'CASES'
path|not a grouped stock Wave7 radio
index|unexpected source radio index
mode|only a two-radio stock MLO AP
identity|explicit interface identity
encryption|MLO security mode requires explicit standalone policy
reference|unknown wifi-iface radio reference
collision|split AP section name already exists
CASES
echo WAVE7_REAL_SEPARATE_WIPHY_CONFIG_REGRESSION_PASS
