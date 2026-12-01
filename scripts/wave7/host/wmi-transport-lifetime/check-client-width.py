#!/usr/bin/env python3
"""Verify the complete advertised width-only contrast from real iw phy dumps."""
import argparse
import copy
import json
from pathlib import Path
import re


def require(condition, message):
    if not condition:
        raise ValueError(message)


def one(pattern, text):
    found = re.findall(pattern, text, re.M)
    require(len(found) == 1, f'expected one {pattern}, found {len(found)}')
    return found[0]


def cap(kind, field, text, size):
    value = bytes.fromhex(one(rf'^\s*{kind} {field} Capabilities:? \(0x([0-9a-f]+)\):$', text))
    require(len(value) == size, f'{kind} {field} capability length')
    return list(value)


def parse_maps(text):
    result = {}
    for match in re.finditer(r'^\s*HE (RX|TX) MCS and NSS set (.+)\n((?:\s*\d+ streams: [^\n]+\n)+)', text, re.M):
        direction, width, rates = match.groups()
        key = direction + ' ' + width.strip()
        require(key not in result, 'duplicate HE map')
        streams = re.findall(r'(\d+) streams: ([^\n]+)', rates)
        require([int(i) for i, _ in streams] == list(range(1,9)), 'incomplete HE map')
        result[key] = [rate.strip() for _, rate in streams]
    return result


def parse(text):
    require(len(re.findall(r'^Wiphy \S+$', text, re.M)) == 1, 'expected single client wiphy')
    bands = re.split(r'^\s*Band (\d+):\s*$', text, flags=re.M)
    require(bands[1::2] == ['1','2','4'], 'unexpected client band inventory')
    result = {}
    for number, body in zip(bands[1::2], bands[2::2], strict=True):
        rows = {}
        for match in re.finditer(r'^\s*(HE|EHT) Iftypes: (.+)$', body, re.M):
            kind, iftype = match.groups()
            require(iftype in ('managed','AP'), 'unexpected iftype')
            end = re.search(r'^\s*(?:HE|EHT) Iftypes:|^\s*Bitrates', body[match.end():], re.M)
            section = body[match.end():match.end()+end.start()] if end else body[match.end():]
            row = rows.setdefault(iftype, {})
            require(kind not in row, 'duplicate iftype capability')
            if kind == 'HE':
                maps = parse_maps(section)
                require('RX <= 80 MHz' in maps and 'TX <= 80 MHz' in maps, 'missing HE80 map')
                ppe = one(r'^\s*PPE Threshold ((?:0x[0-9a-f]{2}\s*)+)$', section)
                row[kind] = {'mac': cap(kind,'MAC',section,6), 'phy':cap(kind,'PHY',section,11),
                             'maps':maps, 'ppe':[int(v,16) for v in ppe.split()]}
            else:
                maps = dict(re.findall(r'^\s*EHT-MCS Map \(BW (.+?)\) \(0x([0-9a-f]+)\):$', section, re.M))
                require('<= 80' in maps, 'missing EHT80 map')
                row[kind] = {'mac':cap(kind,'MAC',section,2), 'phy':cap(kind,'PHY',section,9), 'maps':maps}
        require(rows.keys() == {'managed','AP'} and all(r.keys() == {'HE','EHT'} for r in rows.values()),
                'missing iftype HE/EHT capabilities')
        result[number] = {'iftypes':rows}
        if number == '2':
            result[number]['vht'] = int(one(r'^\s*VHT Capabilities \(0x([0-9a-f]+)\):$',body),16)
    return result


def narrow_ppe(ppe):
    nss = (ppe[0] & 7) + 1
    require((ppe[0] >> 3) & 15 == 15 and len(ppe) == (7+24*nss+7)//8, 'unexpected parent PPE')
    bits = int.from_bytes(bytes(ppe), 'little')
    out = (nss-1) | (7<<3)
    for stream in range(nss):
        out |= ((bits >> (7+24*stream)) & ((1<<18)-1)) << (7+18*stream)
    return list(out.to_bytes((7+18*nss+7)//8,'little'))


def expected_narrow(parent):
    expected = copy.deepcopy(parent)
    band = expected['2']
    require(band['vht'] & 0x0c == 4 and band['vht'] & 0x40 and not band['vht'] & 0xc0000000,
            'parent lacks expected VHT160')
    band['vht'] &= ~0x4c
    for row in band['iftypes'].values():
        h = row['HE']['phy']
        require(h[0]&0x08, 'parent lacks HE160')
        for index, mask in ((0,0x18),(4,0xe0),(5,0x38),(7,0xc0),(8,0x0c)):
            h[index] &= ~mask
        for key in ('RX 160 MHz','TX 160 MHz'):
            require(key in row['HE']['maps'], 'missing parent HE160 map')
            del row['HE']['maps'][key]
        row['HE']['ppe'] = narrow_ppe(row['HE']['ppe'])
        e = row['EHT']['phy']
        for index, mask in ((0,0x02),(1,0xfc),(2,0xf8),(6,0x60),(7,0x6c)):
            e[index] &= ~mask
        require('= 160' in row['EHT']['maps'], 'missing parent EHT160 map')
        del row['EHT']['maps']['= 160']
    return expected


def compare(control, candidate):
    expected = expected_narrow(control)
    for band in expected:
        require(expected[band] == candidate[band], f'band {band} capability difference outside expected width-only change')
    return {'width_only': True, 'control':control, 'candidate':candidate}


def selftest():
    ppe = [0x79,0x1c,0xc7,0x71,0x1c,0xc7,0x71]
    assert narrow_ppe(ppe) == [0x39,0x1c,0xc7,0x71,0x1c,0x07]
    # Distinct six-bit values ensure that dropping one RU per stream does
    # not accidentally truncate or shift the second stream's PPE.
    raw = 0x79 | sum((i+1) << (7+6*i) for i in range(8))
    narrowed = int.from_bytes(bytes(narrow_ppe(list(raw.to_bytes(7,'little')))), 'little')
    assert [(narrowed >> (7+6*i)) & 63 for i in range(6)] == [1,2,3,5,6,7]

    def dump(narrow=False, wrong_band=False):
        rows = ['Wiphy phy0']
        for band in (1,2,4):
            width = 80 if band == 1 or (band == 2 and narrow) or (band == 4 and wrong_band) else 160
            rows.append(f'\tBand {band}:')
            if band == 2:
                rows.append(f'\t\tVHT Capabilities (0x{0x339071b2 if narrow else 0x339071f6:08x}):')
            for iftype in ('managed','AP'):
                h = '4c70ce126dc0b3064e3f00' if width == 160 else '4470ce120dc0b306423f00'
                e = 'e80d09fe10610c3606' if width == 160 else 'e80101fe10610c1206'
                ru = ppe if width == 160 else [0x39,0x1c,0xc7,0x71,0x1c,0x07]
                rows.extend((f'\t\tHE Iftypes: {iftype}', '\t\t\tHE MAC Capabilities (0x08011a000040):',
                             f'\t\t\tHE PHY Capabilities: (0x{h}):'))
                for direction in ('RX','TX'):
                    for bw in (('<= 80 MHz','160 MHz') if width == 160 else ('<= 80 MHz',)):
                        rows.append(f'\t\t\tHE {direction} MCS and NSS set {bw}')
                        rows.extend(f'\t\t\t\t{i} streams: '+('MCS 0-11' if i<=2 else 'not supported') for i in range(1,9))
                rows.append('\t\t\tPPE Threshold '+' '.join(f'0x{x:02x}' for x in ru))
                rows.extend((f'\t\tEHT Iftypes: {iftype}', '\t\t\tEHT MAC Capabilities (0x0300):',
                             f'\t\t\tEHT PHY Capabilities (0x{e}):',
                             '\t\t\tEHT-MCS Map (BW <= 80) (0x222222):'))
                if width == 160:
                    rows.append('\t\t\tEHT-MCS Map (BW = 160) (0x222222):')
            rows.append('\t\tBitrates (non-HT):')
        return '\n'.join(rows)+'\n'

    baseline = parse(dump())
    candidate = parse(dump(narrow=True))
    assert compare(baseline, candidate)['width_only']
    for wrong in (baseline, parse(dump(narrow=True, wrong_band=True)),
                  parse(dump(narrow=True).replace('0x222222','0x111111',1))):
        try: compare(baseline, wrong)
        except ValueError: pass
        else: raise AssertionError('invalid width contrast accepted')
    print('CLIENT_WIDTH_SELFTEST_PASS')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--selftest',action='store_true')
    p.add_argument('--control',type=Path)
    p.add_argument('--candidate',type=Path)
    a=p.parse_args()
    if a.selftest:
        selftest()
    elif a.control and a.candidate:
        print(json.dumps(compare(parse(a.control.read_text()),parse(a.candidate.read_text())),indent=2))
    elif a.control:
        print(json.dumps(expected_narrow(parse(a.control.read_text())),indent=2))
    else:
        p.error('control required')


if __name__ == '__main__':
    main()
