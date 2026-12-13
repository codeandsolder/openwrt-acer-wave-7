// SPDX-License-Identifier: GPL-2.0-only
// Actual wireless manager over isolated ubusd. Only netifd's kernel and
// process callbacks are fixtures; no real interface exists in this namespace.
import * as ubus from 'ubus';
import * as uloop from 'uloop';
import * as fs from 'fs';
import * as owner from './wireless-device.uc';
import { is_equal } from './utils.uc';

function require(ok, message) {
	if (!ok)
		die(message + '\n');
}
let calls = [];
global.netifd = {
	L_DEBUG: 0, L_WARNING: 1,
	log: function(level, msg) { printf('%s', msg); },
	main_path: ARGV[0],
	process: function() { die('unexpected setup'); },
	interface_get_enabled: function() { return { enabled: true, ifindex: 2 }; },
	interface_get_bridge: function() { return false; },
	interface_handle_link: function() { die('unexpected link'); },
	device_set: function() { die('unexpected device'); },
	process_check: function() { return true; },
};
global.system = function(args) { push(calls, args); return 0; };
uloop.init();
netifd.ubus = ubus.connect();
require(netifd.ubus, 'isolated bus unavailable');
let retained = ARGV[1] == 'retained';
if (retained)
	require(fs.mkdir('/tmp/wave7-coldboot-ap-attempt', 0700), 'could not seed prior attempt');
require(fs.writefile('/run/wdev-phy0.json', '{}'), 'could not seed prior wdev');
let mod = loadfile(ARGV[0] + '/wireless.uc')();
require(mod && netifd.wireless.obj, 'actual wireless manager not published');
if (!retained) {
	require(is_equal(calls, [['ucode', '/usr/share/hostap/wdev.uc', 'phy0', 'reset']]),
		'ordinary startup wdev reset changed: ' + sprintf('%J', calls));
	printf('PASS ordinary manager reset\n');
	exit(0);
}
require(!length(calls), 'manager reset original wdev on restart');
let dev = owner.new({ name: 'radio0', config: { type: 'mac80211' }, vif: [{ name: 'bss', config: { mode: 'ap', network: ['lan'] }, vlan: [], sta: [] }] }, 'mac80211.sh');
netifd.wireless.devices.radio0 = dev;
dev.start();
require(dev.state == 'held', 'restarted manager admitted another setup');
fs.writefile('/tmp/manager-ready', '1');
let deadline = uloop.timer(8000, () => die('manager client timed out'));
let done = uloop.interval(50, () => { if (fs.access('/tmp/manager-done')) uloop.end(); });
require(uloop.run() == 0, 'manager event loop failed');
done.cancel();
deadline.cancel();
require(!length(calls) && dev.state == 'held' && !dev.status().up &&
	dev.status().coldboot_held_reason == 'coldboot attempt already reserved or unavailable',
	'manager altered retained owner');
printf('PASS retained manager: %J\n', dev.status());
