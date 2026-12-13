// SPDX-License-Identifier: GPL-2.0-only
// Run the actual wireless-device module. Only netifd's process/link
// callbacks are fixtures; ucode, fs and uloop are the real target modules.
import * as owner from './wireless-device.uc';
import * as uloop from 'uloop';
import * as ubus from 'ubus';
import * as fs from 'fs';
import { is_equal } from './utils.uc';

let calls = [], links = [], cancelled = 0, alive = true;
global.netifd = {
	L_DEBUG: 0, log: function(...args) {},
	wireless: { path: '/fixture', devices: {} },
	process: function(args) {
		push(calls, args);
		return { cancel: function() { cancelled++; } };
	},
	interface_get_enabled: function() { return { enabled: true, ifindex: 2 }; },
	interface_get_bridge: function() { return false; },
	interface_handle_link: function(args) { push(links, args); },
	device_set: function() {},
	process_check: function() { return alive; },
};

function require(value, message) {
	if (!value)
		die(message + '\n');
}
function radio(name) {
	let data = {
		name, config: { type: 'mac80211', channel: 1 },
		vif: [{ name: 'bss', config: { mode: 'ap', network: ['lan'] }, vlan: [], sta: [] }],
	};
	let dev = owner.new(data, 'mac80211.sh');
	netifd.wireless.devices[name] = dev;
	return dev;
}
function notify(dev, command, data, iface) {
	return dev.notify({ args: { command, data, interface: iface } });
}
function operations() { return map(calls, (c) => c.argv[2]); }
function expect_ops(expected) {
	require(is_equal(operations(), expected), 'unexpected handler operations: ' + sprintf('%J', operations()));
}
function prepare(dev) {
	dev.start();
	require(dev.state == 'setup', 'initial setup not admitted');
	expect_ops(['setup']);
	require(notify(dev, 1, { phy: 'phy0', txantenna: 3 }) == 0, 'radio identity not recorded');
	require(notify(dev, 1, { ifname: 'ap0' }, '01') == 0, 'BSS identity not recorded');
	require(notify(dev, 2, { pid: 1234, exe: '/usr/sbin/hostapd' }) == 0, 'process identity not recorded');
}
function held(dev, reason) {
	let s = dev.status();
	require(dev.state == 'held' && !s.up && !s.pending && !s.autostart && s.retry_setup_failed, 'not held: ' + sprintf('%J', s));
	require(s.coldboot_attempted && s.coldboot_held_reason == reason, 'incorrect held reason: ' + sprintf('%J', s));
	require(dev.handler_data[dev.name].phy == 'phy0' &&
		dev.handler_data.bss.ifname == 'ap0' && length(dev.procs) == 1 &&
		dev.procs[0].pid == 1234, 'original owner metadata lost');
	require(fs.stat('/tmp/wave7-coldboot-ap-attempt').type == 'directory', 'boot attempt not reserved');
	require(cancelled == 0, 'setup task cancelled without completion');
	expect_ops(['setup']);
	let n = length(links);
	dev.start();
	dev.retry_setup();
	dev.check();
	dev.stop();
	dev.teardown();
	dev.destroy();
	dev.update({ name: dev.name, config: { channel: 11 }, vif: [] });
	dev.hotplug('ap0', false);
	require(notify(dev, 0, {}) == ubus.STATUS_INVALID_ARGUMENT, 'held operation published up');
	require(dev.status().coldboot_held_reason == reason, 'first failure overwritten');
	require(dev.data.config.channel == 1 && length(dev.procs) == 1 && length(links) == n,
		'held device metadata or link changed');
	expect_ops(['setup']);
}

uloop.init();
let scenario = ARGV[0];
let dev = radio('radio0');
if (scenario == 'restart-blocked') {
	dev.start();
	require(dev.state == 'held' && !dev.status().up &&
		dev.status().coldboot_held_reason == 'coldboot attempt already reserved or unavailable',
		'restarted netifd admitted another setup');
	expect_ops([]);
	printf('PASS restart-blocked\n');
	exit(0);
}
if (scenario == 'empty-disabled') {
	let empty = owner.new({ name: 'empty', config: { type: 'mac80211' }, vif: [] }, 'mac80211.sh');
	let disabled = radio('disabled');
	disabled.data.config.disabled = true;
	empty.start();
	disabled.start();
	require(empty.state == 'down' && disabled.state == 'down' &&
		!fs.access('/tmp/wave7-coldboot-ap-attempt'), 'empty/disabled setup consumed cold boot');
	expect_ops([]);
	prepare(dev);
	calls[0].cb();
	held(dev, 'setup did not publish up');
	printf('PASS empty-disabled\n');
	exit(0);
}
prepare(dev);
if (scenario == 'production') {
	require(!fs.access('/tmp/wave7-coldboot-ap-attempt'), 'production reserved diagnostic marker');
	calls[0].cb();
	expect_ops(['setup', 'teardown']);
	require(dev.state == 'teardown', 'production did not enter teardown');
	calls[1].cb();
	expect_ops(['setup', 'teardown', 'setup']);
	require(dev.state == 'setup', 'production did not retry');
	require(notify(dev, 1, { ifname: 'ap0' }, '01') == 0, 'production BSS not recorded');
	require(notify(dev, 0, {}) == 0 && dev.status().up, 'production did not publish up');
	calls[2].cb();
	dev.stop();
	expect_ops(['setup', 'teardown', 'setup', 'teardown']);
	calls[3].cb();
	require(dev.state == 'down' && !dev.status().up, 'production did not stop');
	printf('%J\n', { operations: operations(), status: dev.status(), links, cancelled });
	exit(0);
}

require(owner.coldboot_attempt_reserved(), 'diagnostic marker absent');
if (scenario == 'failure') {
	calls[0].cb();
	held(dev, 'setup did not publish up');
} else if (scenario == 'reported-failure') {
	require(notify(dev, 4, { retry: false }) == 0, 'failure notification not consumed');
	require(notify(dev, 0, {}) == ubus.STATUS_INVALID_ARGUMENT, 'failed handler reported up');
	calls[0].cb();
	held(dev, 'handler reported setup failure');
} else if (scenario == 'timeout') {
	let deadline = uloop.timer(31000, () => uloop.end());
	require(uloop.run() == 0, 'actual handler timer failed');
	deadline.cancel();
	held(dev, 'setup timed out');
	calls[0].cb();
	held(dev, 'setup timed out');
} else if (scenario == 'second-radio') {
	let other = radio('radio1');
	other.start();
	require(other.state == 'held' && !other.status().up, 'second radio admitted');
	expect_ops(['setup']);
	calls[0].cb();
	held(dev, 'setup did not publish up');
} else {
	require(notify(dev, 0, {}) == 0 && dev.status().up, 'original up notification rejected');
	calls[0].cb();
	dev.start();
	dev.check();
	dev.retry_setup();
	require(dev.status().up && length(links) == 1 && links[0].up && links[0].ifname == 'ap0',
		'original positive AP link publication changed');
	expect_ops(['setup']);
	if (scenario == 'success') {
		require(length(dev.procs) == 1 && !dev.status().retry_setup_failed, 'positive owner lost');
	} else if (scenario == 'config-change') {
		dev.update({ name: dev.name, config: { channel: 11 }, vif: [] });
		held(dev, 'configuration changed');
	} else if (scenario == 'stop') {
		dev.stop();
		held(dev, 'stop requested');
	} else if (scenario == 'destroy') {
		dev.destroy();
		held(dev, 'device deletion requested');
	} else if (scenario == 'process-death') {
		alive = false;
		let deadline = uloop.timer(1250, () => uloop.end());
		require(uloop.run() == 0, 'process timer failed');
		deadline.cancel();
		held(dev, 'teardown requested');
	} else {
		die('unknown scenario\n');
	}
}
printf('PASS %s\n', scenario);
