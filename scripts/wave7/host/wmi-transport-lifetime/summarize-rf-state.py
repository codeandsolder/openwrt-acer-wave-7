#!/usr/bin/env python3
"""Attest observed RF geometry and report DFS state of every occupied 20 MHz channel."""
import argparse
import json
from pathlib import Path
import re
import runpy

PROFILES = runpy.run_path(str(Path(__file__).with_name('band-profile.py')))['PROFILES']
SECTIONS = ('IW_TOOL', 'UPTIME', 'LINK', 'CHANNELS', 'REG', 'HOSTAPD', 'CONFIG', 'DFS_LOG', 'END')
CHANNEL = re.compile(r'^\s*\*\s+(\d+)(?:\.0+)? MHz\s+\[(\d+)\](.*)$')
GEOMETRY = re.compile(r'channel (\d+) \((\d+) MHz\), width: (\d+) MHz, center1: (\d+) MHz')


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def parse(text, boot, profile, iw_sha256):
    lines = text.splitlines()
    require(bool(lines) and lines[0] == f'RF_STATE_BEGIN {boot}' and
            lines[-1] == f'RF_STATE_END {boot}', 'RF capture boot/termination')
    parts = {}
    section = None
    for line in lines[1:-1]:
        if line.startswith('=== '):
            section = line[4:]
            require(section in SECTIONS and section not in parts, 'RF section identity')
            parts[section] = []
        else:
            require(section is not None, 'RF capture missing section')
            parts[section].append(line)
    require(tuple(parts) == SECTIONS and not parts['END'], 'RF capture incomplete')
    require(re.fullmatch(r'[0-9a-f]{64}', iw_sha256) is not None and
            parts['IW_TOOL'] == [iw_sha256], 'full iw identity')
    uptime = float(' '.join(parts['UPTIME']).split()[0])
    require(uptime >= 0, 'uptime')
    links = []
    for line in parts['LINK']:
        m = GEOMETRY.search(line)
        if m:
            links.append(dict(zip(('channel', 'primary_mhz', 'width_mhz', 'center_mhz'),
                                  map(int, m.groups()))))
    band, channel, width, center = PROFILES[profile]
    primary = (5000 if band == 5 else 5950) + channel * 5
    expected = dict(channel=channel, primary_mhz=primary, width_mhz=width, center_mhz=center)
    geometry_matches = links.count(expected) == 1
    frequencies = {}
    current = None
    for line in parts['CHANNELS']:
        m = CHANNEL.match(line)
        if m:
            freq, num = map(int, m.groups()[:2])
            require(freq not in frequencies, f'duplicate wiphy channel {freq}')
            flags = m[3]
            current = dict(frequency_mhz=freq, channel=num, flags=flags.strip(),
                           radar=False,
                           disabled='(disabled)' in flags.lower(), dfs_state=None,
                           dfs_cac_ms=None, dfs_state_age_s=None)
            frequencies[freq] = current
        elif current is not None:
            detail = line.strip()
            if detail == 'Radar detection':
                current['radar'] = True
            m = re.fullmatch(r'DFS state:\s+(\w+)(?: \(for (\d+) sec\))?', detail)
            if m:
                require(current['dfs_state'] is None, 'duplicate DFS state')
                current['dfs_state'] = m[1]
                current['dfs_state_age_s'] = int(m[2]) if m[2] is not None else None
            m = re.search(r'DFS CAC time:\s+(\d+) ms', line)
            if m:
                require(current['dfs_cac_ms'] is None, 'duplicate DFS CAC time')
                current['dfs_cac_ms'] = int(m[1])
    occupied = list(range(center - width // 2 + 10, center + width // 2, 20))
    require(all(f in frequencies for f in occupied), 'occupied channel missing from wiphy dump')
    channels = [frequencies[f] for f in occupied]
    require(primary in occupied, 'primary outside occupied channels')
    require(all(c['radar'] or (c['dfs_state'] is None and c['dfs_cac_ms'] is None)
                for c in channels), 'DFS attributes without radar flag')
    hostapd = json.loads('\n'.join(parts['HOSTAPD']))
    require(isinstance(hostapd, dict) and isinstance(hostapd.get('links'), list),
            'hostapd MLD status')
    high_links = [link for link in hostapd['links'] if link.get('freq') == primary]
    require(parts['REG'] and parts['CONFIG'], 'regulatory/config evidence absent')
    dfs_state_complete = all(c['dfs_state'] in {'usable', 'available', 'unavailable'} and
                             c['dfs_cac_ms'] is not None for c in channels if c['radar'])
    tx_ready = (geometry_matches and hostapd.get('status') == 'ENABLED' and len(high_links) == 1 and
                dfs_state_complete and all(not c['disabled'] and
                    (not c['radar'] or c['dfs_state'] == 'available') for c in channels))
    return dict(boot=boot, profile=profile, iw_sha256=iw_sha256, uptime_s=uptime, expected=expected,
                links=links, geometry_matches=geometry_matches,
                hostapd_status=hostapd.get('status'), hostapd_high_links=high_links,
                occupied_channels=channels,
                radar_channels=[c['channel'] for c in channels if c['radar']],
                dfs_state_complete=dfs_state_complete, tx_ready=tx_ready,
                dfs_log_records=parts['DFS_LOG'])


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('capture', type=Path)
    p.add_argument('--boot', required=True)
    p.add_argument('--profile', required=True, choices=PROFILES)
    p.add_argument('--iw-sha256', required=True)
    a = p.parse_args()
    print(json.dumps(parse(a.capture.read_text(), a.boot, a.profile, a.iw_sha256), indent=2))


if __name__ == '__main__':
    main()
