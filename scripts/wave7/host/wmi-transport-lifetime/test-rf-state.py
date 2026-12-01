#!/usr/bin/env python3
"""RF-state evidence fixtures; an absent DFS log is not a successful CAC."""
import json
from pathlib import Path
import runpy

_parse = runpy.run_path(str(Path(__file__).with_name('summarize-rf-state.py')))['parse']
BOOT = '7e6275b6-7867-448c-894f-cb024bfb6442'
IW_SHA = '36d53ae834363dd824975a66d9f3efea53345c040568fc8e381b14b6f2c4a7ca'

def parse(text, boot, profile):
    return _parse(text, boot, profile, IW_SHA)


def fixture(profile, logs=''):
    band = int(profile[0])
    width = int(profile[2:])
    primary = 5180 if band == 5 else 5975
    channel = 36 if band == 5 else 5
    center = (5210 if width == 80 else 5250) if band == 5 else (5985 if width == 80 else 6025)
    first = 5180 if band == 5 else 5955
    phy = []
    for freq in range(first, first + 160, 20):
        num = (freq - (5000 if band == 5 else 5950)) // 5
        radar = band == 5 and freq >= 5260
        phy += [f'\t* {freq} MHz [{num}] ', '\t  Maximum TX power: 23.0 dBm']
        if radar:
            phy.append('\t  Radar detection')
        phy.append('\t  Channel widths: 20MHz HT40+ VHT80 VHT160')
        if radar:
            phy += ['\t\t\t  DFS state: available (for 120 sec)', '\t\t\t  DFS CAC time: 60000 ms']
    hostapd = dict(status='ENABLED', links=[dict(link_id=0, freq=2412), dict(link_id=1, freq=primary)])
    return '\n'.join([
        f'RF_STATE_BEGIN {BOOT}', '=== IW_TOOL', IW_SHA, '=== UPTIME', '300.12 450.02', '=== LINK',
        'MLD with links:', ' - link ID 0', 'channel 1 (2412 MHz), width: 20 MHz, center1: 2412 MHz',
        ' - link ID 1', f'channel {channel} ({primary} MHz), width: {width} MHz, center1: {center} MHz',
        '=== CHANNELS', 'Band 2:', *phy, '=== REG', 'country PL: DFS-ETSI',
        '=== HOSTAPD', json.dumps(hostapd), '=== CONFIG',
        'CONFIG_FILE /var/run/hostapd-phy0.0.conf', 'country_code=PL', 'channel=1',
        'CONFIG_FILE /var/run/hostapd-phy0.1.conf', 'country_code=PL', f'channel={channel}',
        '=== DFS_LOG', *logs.splitlines(), '=== END', f'RF_STATE_END {BOOT}', ''])


for profile, radar in [('5g80', []), ('5g160', [52, 56, 60, 64]), ('6g80', []), ('6g160', [])]:
    result = parse(fixture(profile), BOOT, profile)
    assert result['geometry_matches'] and len(result['hostapd_high_links']) == 1
    assert result['radar_channels'] == radar
    assert result['dfs_log_records'] == [] and result['dfs_state_complete'] and result['tx_ready']
    assert len(result['occupied_channels']) == int(profile[2:]) // 20

full = fixture('5g160', 'hostapd: DFS-CAC-COMPLETED success=1')
result = parse(full, BOOT, '5g160')
assert result['dfs_log_records'] == ['hostapd: DFS-CAC-COMPLETED success=1']
assert result['occupied_channels'][-1]['dfs_cac_ms'] == 60000
assert result['occupied_channels'][-1]['dfs_state'] == 'available'
assert result['occupied_channels'][-1]['dfs_state_age_s'] == 120
unknown = full.replace('DFS state: available', 'DFS state: unknown')
assert not parse(unknown, BOOT, '5g160')['dfs_state_complete']
assert not parse(unknown, BOOT, '5g160')['tx_ready']
for state in ('usable', 'unavailable'):
    blocked = parse(full.replace('DFS state: available', 'DFS state: ' + state), BOOT, '5g160')
    assert blocked['dfs_state_complete'] and not blocked['tx_ready']
assert not parse(fixture('6g160').replace('* 5975 MHz [5] ', '* 5975 MHz [5] (disabled)'), BOOT, '6g160')['tx_ready']
# Capture a changed geometry instead of throwing away the post-association evidence.
drift = full.replace('width: 160 MHz, center1: 5250 MHz', 'width: 80 MHz, center1: 5210 MHz')
assert not parse(drift, BOOT, '5g160')['geometry_matches']
assert not parse(drift, BOOT, '5g160')['tx_ready']
# A missing DFS state is unknown, not available or proof of a completed CAC.
missing = full.replace('DFS state: available (for 120 sec)', '')
assert parse(missing, BOOT, '5g160')['occupied_channels'][-1]['dfs_state'] is None
assert not parse(missing, BOOT, '5g160')['dfs_state_complete']
assert not parse(missing, BOOT, '5g160')['tx_ready']
for bad in (full.replace('Radar detection', ''), full.replace(IW_SHA, '0' * 64), full.replace('=== REG', '=== OTHER'), full.replace('=== REG', '=== CHANNELS'),
            full.replace('RF_STATE_END ' + BOOT, 'RF_STATE_END wrong'),
            full.replace('* 5320 MHz [64]', '* 5340 MHz [68]')):
    try:
        parse(bad, BOOT, '5g160')
    except ValueError:
        pass
    else:
        raise AssertionError('malformed RF capture accepted')
print('RF_STATE_FIXTURE_PASS')
