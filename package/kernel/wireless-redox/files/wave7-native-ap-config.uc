// SPDX-License-Identifier: GPL-2.0-only
// Prepare one private UCI package before the hardware attempt. The shell
// binds the selected live phy after it has passed admission.
import * as fs from 'fs';
import * as uci from 'uci';

function require(ok) {
	if (!ok)
		die('invalid or unwritable private AP configuration\n');
}

function printable(value, min, max) {
	if (type(value) != 'string' || length(value) < min || length(value) > max)
		return false;
	for (let i = 0; i < length(value); i++) {
		let byte = ord(value, i);
		if (byte < 32 || byte > 126)
			return false;
	}
	return true;
}

const [directory, country, channel, mode, layout] = ARGV;
require(length(ARGV) == 5 && match(country, /^[A-Z]{2}$/));
if (layout == 'integrated')
	require(match(channel, /^([1-9]|1[0-3])$/) && (mode == 'HT20' || mode == 'HE20'));
else
	require(layout == 'companion' && country == 'PL' && channel == '36' && mode == 'HE20');

let input;
try {
	const raw = fs.readfile('/dev/stdin', 1025);
	require(length(raw) <= 1024);
	input = json(raw);
}
catch (e) {
	die('invalid credential JSON\n');
}

// The password file grammar uses "|" for per-peer/password directives.
require(type(input) == 'object' && length(keys(input)) == 2 &&
	printable(input.ssid, 1, 32) && printable(input.key, 8, 63) &&
	index(input.key, '|') == -1);

const delta = directory + '/delta', override = directory + '/override';
require(fs.mkdir(directory, 0700) && fs.mkdir(delta, 0700) && fs.mkdir(override, 0700));
require(fs.writefile(directory + '/wireless', '') != null);
const cursor = uci.cursor(directory, delta, override, { strict: true, print_errors: false });
require(cursor && cursor.load('wireless'));

const sections = {
	diag_radio: {
		'.type': 'wifi-device', type: 'mac80211', band: layout == 'companion' ? '5g' : '2g', channel,
		htmode: mode, country, disabled: '1',
	},
	diag_bss: {
		'.type': 'wifi-iface', device: 'diag_radio', ifname: 'wave7-diag-ap0',
		mode: 'ap', network: ['lan'], encryption: 'sae+ccmp', ieee80211w: '2',
		// Native AP operation does not support periodic survey requests.
		bss_load_update_period: '0',
		sae_password_file: '/var/run/hostapd-wave7-diag-ap0.sae',
		ssid: input.ssid,
	},
};
// HE20 uses neither BSS coloring nor the accompanying spatial reuse controls.
if (mode == 'HE20')
	sections.diag_radio.he_bss_color_enabled = '0';

for (let name, options in sections) {
	require(cursor.set('wireless', name, options['.type']));
	for (let key, value in options)
		if (key != '.type')
			require(cursor.set('wireless', name, key, value));
}
require(cursor.commit('wireless'));

const check = uci.cursor(directory, delta, override, { strict: true, print_errors: false });
require(check && check.load('wireless'));
const actual = check.get_all('wireless');
require(length(keys(actual)) == 2 && actual.diag_radio.disabled == '1' &&
	actual.diag_bss.ssid == input.ssid && !('key' in actual.diag_bss));
const key = input.key + '\n';
require(fs.writefile(directory + '/sae', key) == length(key));
