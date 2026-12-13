// SPDX-License-Identifier: GPL-2.0-only
// Observe real UBus requests to the original hostapd/supplicant services.
import * as ubus from 'ubus';
import * as uloop from 'uloop';
import * as fs from 'fs';
uloop.init();
let conn = ubus.connect();
if (!conn)
	die('isolated UBus service connection unavailable');
let objects = [];
function record(service, method) {
	let log = fs.readfile('/tmp/wpad-requests') ?? '';
	fs.writefile('/tmp/wpad-requests', log + service + ':' + method + '\n');
	return 0;
}
for (let name in ['hostapd', 'wpa_supplicant']) {
	let service = name;
	let obj = conn.publish(service, {
		config_reset: { call: () => record(service, 'config_reset') },
		mld_set: { args: { config: {} }, call: () => record(service, 'mld_set') },
		mld_start: { call: () => record(service, 'mld_start') },
	});
	if (!obj)
		die('cannot publish fixture service: ' + service);
	push(objects, obj);
}
fs.writefile('/tmp/services-ready', '1');
uloop.run();
