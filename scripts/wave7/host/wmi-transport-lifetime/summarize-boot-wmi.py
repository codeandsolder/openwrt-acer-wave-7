#!/usr/bin/env python3
"""Validate the independent pre-probe VDEV channel witness."""
import argparse
import json
from pathlib import Path
import re
import runpy

helpers = runpy.run_path(str(Path(__file__).with_name('summarize-mgmt-driver-lifetime.py')))
LINE, require, wmi_fields = (helpers[name] for name in ('LINE', 'require', 'wmi_fields'))
LOSS = re.compile(r'^(overrun|commit overrun|dropped events):\s*(\d+)$', re.M)


def parse(arm, trace, boot, module):
    require(re.fullmatch(r'[0-9a-f-]{36}', boot) and re.fullmatch(r'[0-9a-f]{64}', module), 'invalid identity')
    identity = f'boot={boot} module={module}'
    require(arm.splitlines() == [f'BOOT_WMI_ARMED {identity}'], 'not armed before module load')
    lines = trace.splitlines()
    require(lines and lines[0] == f'BOOT_WMI_READY {identity}' and lines[-1] == 'BOOT_WMI_END rc=0',
            'incomplete or mismatched boot capture')
    loss = LOSS.findall(trace)
    require(loss and all(not int(value) for _, value in loss), 'trace loss or missing stats')
    require(all(loss.count((name, '0')) == len(loss)//3 for name in ('overrun','commit overrun','dropped events'))
            and len(loss) % 3 == 0, 'incomplete per-CPU stats')
    commands = []
    for line in lines:
        event = LINE.match(line)
        if not event:
            continue
        _, stamp, name, body = event.groups()
        require(name == 'ath12k_wmi_vdev_channel', 'unexpected boot trace event')
        row = wmi_fields(name, body)
        row['time'] = float(stamp)
        require(not commands or row['time'] >= commands[-1]['time'], 'trace clock regressed')
        commands.append(row)
    require(commands, 'no VDEV channel commands')
    return dict(boot=boot, module_sha256=module, armed_before_probe=True, vdev_commands=commands)


def selftest():
    boot = '12345678-1234-1234-1234-123456789abc'
    module = 'a'*64
    identity = f'boot={boot} module={module}'
    arm = f'BOOT_WMI_ARMED {identity}\n'
    row = ('device=soc@0:wifi pdev=1 vdev=0 restart=0 primary=5180 center1=5210 center2=5250 '
           'chan_info=65564 reg_info1=0 reg_info2=0 cac_ms=60000 regdomain=0 tx_streams=2 rx_streams=2 punct=65535')
    trace = (f'BOOT_WMI_READY {identity}\nworker-1 [000] ..... 41.000000: ath12k_wmi_vdev_channel: {row}\n'
             'overrun: 0\ncommit overrun: 0\ndropped events: 0\nBOOT_WMI_END rc=0\n')
    commands = parse(arm, trace, boot, module)['vdev_commands']
    assert commands[0]['dfs_freq2_flag'] and not commands[0]['dfs_primary_flag'] and commands[0]['center2'] == 5250
    for a, t in ((arm.replace(boot, 'x'), trace), (arm, trace.replace('overrun: 0', 'overrun: 1', 1)),
                 (arm, trace.replace('dropped events: 0\n', '')), (arm, trace.replace('rc=0', 'rc=1')),
                 (arm, trace.replace('ath12k_wmi_vdev_channel', 'other'))):
        try: parse(a, t, boot, module)
        except ValueError: pass
        else: raise AssertionError('invalid capture accepted')
    print('BOOT_WMI_WITNESS_SELFTEST_PASS')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--selftest', action='store_true')
    parser.add_argument('--arm', type=Path)
    parser.add_argument('--trace', type=Path)
    parser.add_argument('--boot')
    parser.add_argument('--module')
    args = parser.parse_args()
    if args.selftest:
        selftest()
    else:
        if not all((args.arm, args.trace, args.boot, args.module)):
            parser.error('arm, trace, boot and module required')
        print(json.dumps(parse(args.arm.read_text(), args.trace.read_text(), args.boot, args.module), indent=2))


if __name__ == '__main__':
    main()
