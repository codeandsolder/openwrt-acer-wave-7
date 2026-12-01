#!/usr/bin/env python3
"""Read autonomous VDEV wire commands and responses from an attested boot."""
import argparse
import json
from pathlib import Path
import re
import runpy

helpers = runpy.run_path(str(Path(__file__).with_name('summarize-mgmt-driver-lifetime.py')))
require, wmi_fields = (helpers[name] for name in ('require', 'wmi_fields'))
RECORD = re.compile(r'^\[\s*(\d+\.\d+)\] .*?\bWAVE7_VDEV_(CHANNEL|RESPONSE) (.+)$')
RESPONSE_FIELDS = set('device pdev vdev resp_type status requestor chain_mask smps fw_pdev tx_streams rx_streams max_tx_power_raw'.split())


def response_fields(body):
    pairs = [part.split('=', 1) for part in body.split()]
    require(all(len(p) == 2 for p in pairs), 'malformed VDEV response')
    row = dict(pairs)
    require(len(row) == len(pairs) and row.keys() == RESPONSE_FIELDS, 'VDEV response schema')
    for key in RESPONSE_FIELDS - {'device'}:
        row[key] = int(row[key])
        require(0 <= row[key] <= 0xffffffff, 'VDEV response field range')
    return row


def parse_records(log):
    records = []
    for line in log.splitlines():
        if 'WAVE7_VDEV_' not in line:
            continue
        m = RECORD.fullmatch(line)
        require(m, 'malformed VDEV boot record')
        stamp, kind, body = m.groups()
        row = (wmi_fields('ath12k_wmi_vdev_channel', body) if kind == 'CHANNEL'
               else response_fields(body))
        row.update(time=float(stamp), kind=kind)
        require(not records or row['time'] >= records[-1]['time'], 'VDEV clock regressed')
        records.append(row)
    return records


def parse(initial, final, state, observer, status, manifest):
    require(status.strip() == 'SOAK_PASS', 'unqualified boot')
    state = dict(line.split('=', 1) for line in state.splitlines())
    boot = state['boot']
    require(re.fullmatch(r'[0-9a-f-]{36}', boot), 'invalid boot ID')
    for key, field in (('rev','revision'), ('merged_rev','revision'), ('builder','builder_commit'), ('kernel','kernel')):
        require(state[key] == manifest[field], 'boot identity mismatch: '+key)
    module = manifest['module_sha256']['ath12k.ko']
    require(re.fullmatch(r'[0-9a-f]{64}', module), 'invalid module hash')
    # The first snapshot is obtained only after the supervisor verifies both
    # lower and merged module hashes. The final snapshot has an explicit boot ID.
    start = f'NEW_BOOT {boot} revision={manifest["revision"]}'
    last_boot = [i for i,line in enumerate(observer.splitlines()) if ' NEW_BOOT ' in line]
    require(last_boot and start in observer.splitlines()[last_boot[-1]], 'observer boot identity')
    events = observer.splitlines()[last_boot[-1]:]
    require(any(line.endswith(' RADIO_IDENTITY_VERIFIED') for line in events) and
            events[-1].endswith(' SOAK_PASS'), 'missing runtime identity/soak witness')
    profile = initial.split('[    0.000000]', 1)[0].splitlines()
    require(f'trial_ath12k_sha256={module}' in profile and
            f'revision={manifest["revision"]}' in profile and
            f'builder_commit={manifest["builder_commit"]}' in profile, 'initial profile identity')
    require(final.splitlines()[0] == boot, 'final boot identity')
    for log in (initial, final):
        require(re.search(r'^\[\s*0\.000000\] Linux version ', log, re.M), 'boot log start unavailable')
        require(log.count('wave7-autoprobe: ABOUT_TO_MODPROBE ath12k_wifi7') == 1,
                'missing or repeated initial probe')
    first, records = parse_records(initial), parse_records(final)
    require(first and records[:len(first)] == first, 'initial VDEV witness missing or inconsistent')
    pending, commands = {}, []
    for row in records:
        key = (row['device'], row['pdev'], row['vdev'])
        if row['kind'] == 'CHANNEL':
            require(key not in pending and row['restart'] in (0, 1), 'ambiguous VDEV command')
            pending[key] = row
            commands.append(row)
        else:
            require(key in pending, 'orphan VDEV response')
            cmd = pending.pop(key)
            require(cmd['restart'] == row['resp_type'], 'VDEV response type mismatch')
            cmd['response'] = row
            cmd['response_ms'] = round((row['time']-cmd['time'])*1000, 3)
    require(not pending, 'unconfirmed VDEV command')
    # Keep incorrect geometry and firmware status as evidence; they are
    # precisely the differences this diagnostic is intended to expose.
    starts = [c for c in commands if not c['restart']]
    low = [c for c in starts if c['device'] == 'c000000.wifi']
    high = [c for c in starts if c['device'] == 'soc@0:wifi']
    require(low and high, 'missing initial radio start')
    band = manifest['band_profile']
    primary, center1, center2 = {'6g160': (5975,5985,6025), '5g160': (5180,5210,5250)}[band]
    expected = dict(primary=primary, center1=center1, center2=center2, phymode=28)
    for cmd in high:
        cmd['expected_geometry'] = all(cmd[k] == v for k,v in expected.items())
    return dict(boot=boot, module_sha256=module, band_profile=band, source='autonomous-boot-log',
                expected_high_band=expected, vdev_commands=commands)



def selftest():
    boot = '12345678-1234-1234-1234-123456789abc'
    manifest = dict(revision='r', builder_commit='b', kernel='6.18.64', band_profile='5g160',
                    module_sha256={'ath12k.ko': 'a'*64})
    state = f'boot={boot}\nrev=r\nmerged_rev=r\nbuilder=b\nkernel=6.18.64\n'
    observer = f'date NEW_BOOT {boot} revision=r\ndate RADIO_IDENTITY_VERIFIED\ndate SOAK_PASS\n'
    pre = '[    0.000000] Linux version 6.18.64\n[   35.000000] wave7-autoprobe: ABOUT_TO_MODPROBE ath12k_wifi7\n'
    profile = 'revision=r\nbuilder_commit=b\ntrial_ath12k_sha256='+'a'*64+'\n'
    def pair(t, device, p, c1, c2, mode):
        return (f'[{t:.6f}] {device}: WAVE7_VDEV_CHANNEL device={device} pdev=1 vdev=0 restart=0 '
                f'primary={p} center1={c1} center2={c2} chan_info={mode} reg_info1=0 reg_info2=0 '
                'cac_ms=0 regdomain=0 tx_streams=2 rx_streams=2 punct=65535\n'
                f'[{t+.002:.6f}] {device}: WAVE7_VDEV_RESPONSE device={device} pdev=1 vdev=0 '
                'resp_type=0 status=0 requestor=0 chain_mask=3 smps=0 fw_pdev=1 tx_streams=2 rx_streams=2 max_tx_power_raw=20\n')
    low = pair(40,'c000000.wifi',2412,2412,0,31)
    high = pair(41,'soc@0:wifi',5180,5210,5250,65564)
    initial = profile+pre+low+high
    final = boot+'\n'+pre+low+high
    r = parse(initial,final,state,observer,'SOAK_PASS',manifest)
    assert len(r['vdev_commands']) == 2 and r['vdev_commands'][1]['dfs_freq2_flag']
    assert r['vdev_commands'][1]['response_ms'] == 2
    bad_geometry = parse(initial.replace('primary=5180','primary=5200'),
                         final.replace('primary=5180','primary=5200'),state,observer,'SOAK_PASS',manifest)
    assert not bad_geometry['vdev_commands'][1]['expected_geometry']
    failed = high.replace('status=0','status=3')
    r = parse(profile+pre+low+failed,boot+'\n'+pre+low+failed,state,observer,'SOAK_PASS',manifest)
    assert r['vdev_commands'][1]['response']['status'] == 3
    # Equal vdev IDs on different devices are independent commands; they
    # may both be outstanding before either firmware response arrives.
    low_cmd, low_rsp = low.splitlines(keepends=True)
    high_cmd, high_rsp = high.splitlines(keepends=True)
    high_cmd = high_cmd.replace('[41.000000]', '[40.001000]')
    concurrent = low_cmd+high_cmd+low_rsp+high_rsp
    r = parse(profile+pre+concurrent,boot+'\n'+pre+concurrent,state,observer,'SOAK_PASS',manifest)
    assert len(r['vdev_commands']) == 2
    for bad in (low_cmd+low_cmd+low_rsp+high, low_rsp+low_cmd+high):
        try: parse(profile+pre+bad,boot+'\n'+pre+bad,state,observer,'SOAK_PASS',manifest)
        except ValueError: pass
        else: raise AssertionError('ambiguous/orphan response accepted')

    for a,b,s,o,st in ((initial,final.replace(boot,'wrong'),state,observer,'SOAK_PASS'),
                        (initial,final,state,observer,'SOAKING'),
                        (initial.replace('a'*64,'c'*64),final,state,observer,'SOAK_PASS'),
                        (initial,final.replace(high,''),state,observer,'SOAK_PASS'),
                        (initial.replace('resp_type=0','resp_type=1'),final.replace('resp_type=0','resp_type=1'),state,observer,'SOAK_PASS'),
                        (initial,final,state,observer.replace('RADIO_IDENTITY_VERIFIED','OTHER'),'SOAK_PASS')):
        try: parse(a,b,s,o,st,manifest)
        except ValueError: pass
        else: raise AssertionError('invalid boot witness accepted')
    print('VDEV_BOOT_LOG_SELFTEST_PASS')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--selftest', action='store_true')
    p.add_argument('--run', type=Path)
    p.add_argument('--manifest', type=Path)
    a = p.parse_args()
    if a.selftest:
        selftest()
    else:
        if not a.run or not a.manifest:
            p.error('run and manifest required')
        files = ['initial-radio.txt','soak-final.txt','last-state.txt','observer.log','status']
        print(json.dumps(parse(*( (a.run / name).read_text() for name in files),
                               json.loads(a.manifest.read_text())), indent=2))


if __name__ == '__main__':
    main()
