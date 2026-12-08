// SPDX-License-Identifier: GPL-2.0-only
// Offline conversion of a grouped stock Wave7 wireless UCI package.
// Preserve all unrelated options and sections. No network or sysfs writes.
'use strict';
import { cursor } from 'uci';

function require(ok, message) {
    if (!ok)
        die(message + '\n');
}

let [dir, pkg, external_band] = ARGV;
require(length(ARGV) == 3 && match(pkg, /^wave7_native_[a-zA-Z0-9]+$/) &&
        (external_band == '5g' || external_band == '6g'), 'invalid conversion arguments');
let ctx = cursor(dir, dir + '/delta', dir + '/override');
let config = ctx.get_all(pkg);
require(type(config) == 'object', 'cannot parse source UCI');
const internal_path = 'platform/soc@0/c000000.wifi';
const external_path = 'platform/soc@0/soc@0:wifi';
let radios = {};
let count = 0;
for (let name, section in config) {
    if (section['.type'] != 'wifi-device')
        continue;
    count++;
    require(section.type == 'mac80211' && section.path == internal_path &&
            !section.phy && !section.macaddr, 'not a grouped stock Wave7 radio');
    let band = section.band;
    require(band == '2g' || band == external_band, 'RF selection differs from source configuration');
    require(!radios[band], 'duplicate source radio band');
    require(section.radio == (band == '2g' ? '0' : '1'), 'unexpected source radio index');
    radios[band] = name;
}
require(count == 2 && radios['2g'] && radios[external_band], 'exactly two source radios required');

function devices(value) {
    if (type(value) == 'array')
        return value;
    if (type(value) == 'string')
        return filter(split(trim(value), /\s+/), v => length(v));
    return [];
}

let split_count = 0;
let plans = [];
let split_names = {};
for (let name, section in config) {
    if (section['.type'] != 'wifi-iface')
        continue;
    let refs = devices(section.device);
    require(length(refs) > 0 && length(refs) <= 2 &&
            !length(filter(refs, r => r != radios['2g'] && r != radios[external_band])),
            'unknown wifi-iface radio reference');
    if (length(refs) == 1) {
        require(!section.mlo || section.mlo == '0', 'single-radio MLO requires explicit configuration');
        continue;
    }
    require(refs[0] != refs[1] && section.mode == 'ap' && section.mlo == '1',
            'only a two-radio stock MLO AP can be split');
    require(!section.ifname && !section.macaddr && !section.bssid &&
            !section.owe_transition_ifname && !section.owe_transition_bssid,
            'explicit interface identity requires manual conversion');
    // MLO can silently promote older security modes, and its RSNE overrides
    // are not equivalent to independent WPA2 or transition-mode BSSes.
    // Accept the standalone WPA3/OWE security modes whose AKMs remain the
    // same on both bands. Mixed or legacy MLO needs an explicit policy choice.
    let encryption = split(section.encryption ?? 'none', '+', 2)[0];
    require(encryption in ['sae', 'psk3', 'owe', 'wpa3', 'wpa3-192', 'dpp'],
            'MLO security mode requires explicit standalone policy');
    let new_name = name + '_external';
    require(!config[new_name], 'split AP section name already exists');
    push(plans, [name, new_name, section]);
    split_names[name] = new_name;
}

function set(name, key, value) {
    require(ctx.set(pkg, name, key, value), 'cannot set UCI option ' + key);
    require(sprintf('%J', ctx.get(pkg, name, key)) == sprintf('%J', value),
            'UCI option not preserved: ' + key);
}
function remove(name, key) {
    require(ctx.delete(pkg, name, key), 'cannot remove UCI option ' + key);
}

for (let band, name in radios) {
    set(name, 'path', band == '2g' ? internal_path : external_path);
    remove(name, 'radio');
}
for (let plan in plans) {
    let [name, new_name, section] = plan;
    require(ctx.set(pkg, new_name, 'wifi-iface'), 'cannot create split AP');
    for (let key, value in section) {
        if (substr(key, 0, 1) == '.' || key == 'device')
            continue;
        // MLO controls have no meaning on independent interfaces.
        if (key == 'mlo' || match(key, /^mlo_/)) {
            remove(name, key);
            continue;
        }
        set(new_name, key, value);
    }
    set(name, 'device', radios['2g']);
    set(new_name, 'device', radios[external_band]);
    split_count++;
}
// Station-specific credentials and VLANs are scoped by an iface list.
// Expand each reference to a split AP, preserving the original and the
// rest of the list. Otherwise the new external AP could lose its policy.
for (let name, section in config) {
    if (!(section['.type'] in ['wifi-station', 'wifi-vlan']))
        continue;
    let refs = devices(section.iface);
    let expanded = [];
    let changed = false;
    for (let ref in refs) {
        push(expanded, ref);
        if (split_names[ref]) {
            push(expanded, split_names[ref]);
            changed = true;
        }
    }
    if (changed)
        set(name, 'iface', expanded);
}
require(ctx.commit(pkg), 'cannot commit staged UCI package');
printf('Wave7 offline separate-wiphy configuration: two radios, %d split AP sections\n', split_count);
