#!/usr/bin/env python3
"""Reject TSO contrasts on firmware without Ethernet encapsulation."""
import argparse
import json
from pathlib import Path
import re

RADIOS = ('ahb-c000000.wifi', 'ahb-soc@0:wifi')
SERVICE = 461


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def inspect(text, boot):
    lines = text.splitlines()
    require(re.fullmatch(r'[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}', boot), 'invalid expected boot')
    require(len(lines) > 2 and lines[0] == lines[-1] == boot, 'capability boot mismatch')
    sections = {}
    for line in lines[1:-1]:
        if line.startswith('=== '):
            name = line[4:]
            require(name not in sections, f'duplicate capability section: {name}')
            sections[name] = []
        else:
            require(bool(sections), 'data before capability section')
            sections[name].append(line)
    expected = [f'/sys/kernel/debug/ath12k/{radio}/wmi_services' for radio in RADIOS]
    hwpath = '/sys/kernel/debug/ieee80211/phy0/hwflags'
    require(set(sections) == set(expected + [hwpath]), 'incomplete capability capture')
    maps = {}
    for radio, path in zip(RADIOS, expected):
        data = sections[path]
        require(bool(data), f'{radio}: empty service map')
        header = re.fullmatch(r'version=1 limit=([0-9]+)', data[0])
        require(header is not None, f'{radio}: unknown service map format')
        limit = int(header[1])
        require(all(re.fullmatch(r'[0-9]+', n) for n in data[1:]), f'{radio}: malformed services')
        values = [int(n) for n in data[1:]]
        require(values and values == sorted(set(values)) and values[-1] < limit,
                f'{radio}: invalid service IDs')
        maps[radio] = dict(limit=limit, count=len(values), highest=values[-1], eth_offload=SERVICE in values)
    flags = sections[hwpath]
    require(flags and len(flags) == len(set(flags)) and all(re.fullmatch(r'[A-Z0-9_]+', flag) for flag in flags),
            'malformed mac80211 hardware flags')
    tx_encap = 'SUPPORTS_TX_ENCAP_OFFLOAD' in flags
    missing = [radio for radio, m in maps.items() if not m['eth_offload']]
    return dict(boot=boot, radios=maps, tx_encap=tx_encap,
                qualified=not missing and tx_encap,
                missing_service=missing)


def selftest():
    boot = '10438edc-66c1-4b5f-8c69-1f45ca5b3fc0'
    def capture(a, b, flags, end=boot):
        return '\n'.join([boot, f'=== /sys/kernel/debug/ath12k/{RADIOS[0]}/wmi_services',
                          'version=1 limit=462', *a,
                          f'=== /sys/kernel/debug/ath12k/{RADIOS[1]}/wmi_services',
                          'version=1 limit=462', *b,
                          '=== /sys/kernel/debug/ieee80211/phy0/hwflags', *flags, end])
    cases = 0
    for a in (False, True):
        for b in (False, True):
            for tx in (False, True):
                maps = [['0', '411'] + (['461'] if v else []) for v in (a, b)]
                flags = ['HAS_RATE_CONTROL'] + (['SUPPORTS_TX_ENCAP_OFFLOAD'] if tx else [])
                result = inspect(capture(*maps, flags), boot)
                assert result['qualified'] == (a and b and tx)
                cases += 1
    bad = [capture(['0', '461'], ['0', '461'], ['HAS_RATE_CONTROL'], 'other'),
           capture(['0', '462'], ['0', '461'], ['HAS_RATE_CONTROL']),
           capture(['0', '0'], ['0', '461'], ['HAS_RATE_CONTROL']),
           capture(['0', '461'], ['0', '461'], ['INVALID FLAG']),
           capture(['0', '461'], ['0', '461'], ['HAS_RATE_CONTROL']).replace('version=1', 'version=2', 1)]
    for text in bad:
        try:
            inspect(text, boot)
        except ValueError:
            cases += 1
        else:
            raise AssertionError('malformed capability evidence accepted')
    print(f'TSO_CAPABILITY_PREFLIGHT_PASS cases={cases}')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest='command', required=True)
    i = sub.add_parser('inspect')
    i.add_argument('capture', type=Path)
    i.add_argument('boot')
    sub.add_parser('selftest')
    args = p.parse_args()
    if args.command == 'selftest':
        selftest()
    else:
        result = inspect(args.capture.read_text(), args.boot)
        print(json.dumps(result, indent=2))
        return 0 if result['qualified'] else 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
