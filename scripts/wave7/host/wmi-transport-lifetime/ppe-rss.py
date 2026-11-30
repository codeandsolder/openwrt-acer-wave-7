#!/usr/bin/env python3
"""Wave7 lab PPE register readback and EDMA descriptor distribution."""
import argparse
import hashlib
import json
from pathlib import Path
import re


def require(ok, message):
    if not ok:
        raise ValueError(message)


def parse(lines):
    expected = {
        'v4_mask': [0xfff], 'v6_mask': [0xfff],
        'v4_mix': [0x13, 0xb, 0x13, 0xb, 0x13],
        'v6_mix': [0x13, 0xb] * 5 + [0x13],
        'v4_fin': [0x205, 0x264, 0x227, 0x245, 0x201],
        'v6_fin': [0x205, 0x264, 0x227, 0x245, 0x201],
        'hash': [0, 8, 16, 24] * 64,
    }
    regs = {(name, i): val for name, values in expected.items()
            for i, val in enumerate(values)}
    regs.update({('queue', q): (12 + q // 8) * 0x01010101
                 for q in range(0, 32, 4)})
    regs.update({('v4_seed', 0): None, ('v6_seed', 0): None})
    seen, rings = {}, {}
    for line in lines:
        if m := re.fullmatch(r'rxdesc (\d+) (\d+) (\d+)', line):
            ring, descriptors, reaps = map(int, m.groups())
            require(12 <= ring <= 15 and ring not in rings and
                    max(descriptors, reaps) < 2**64, 'invalid PPE RX descriptor counters')
            rings[ring] = dict(descriptors=descriptors, reaps=reaps)
        elif m := re.fullmatch(r'([a-z0-9_]+) (\d+) ([0-9a-f]{8})', line):
            name, idx, value = m.groups()
            key = (name, int(idx))
            value = int(value, 16)
            require(key in regs and key not in seen, 'unexpected/duplicate PPE register')
            require(regs[key] is None or regs[key] == value,
                    f'unexpected PPE register {key}: {value:#x}')
            seen[key] = value
        else:
            raise ValueError('malformed PPE RSS readback')
    require(seen.keys() == regs.keys() and rings.keys() == set(range(12, 16)),
            'incomplete PPE RSS readback')
    seed = seen['v4_seed', 0]
    require(seed == seen['v6_seed', 0], 'IPv4/IPv6 PPE seed mismatch')
    canonical = json.dumps(sorted((name, idx, val) for (name, idx), val in seen.items()),
                           separators=(',', ':')).encode()
    return dict(identity=dict(seed=f'{seed:08x}',
                              config_sha256=hashlib.sha256(canonical).hexdigest()),
                rings=rings)


def delta(a, b):
    require(a['identity'] == b['identity'], 'PPE RSS changed during load')
    rings = {}
    for ring, before in a['rings'].items():
        after = b['rings'][ring]
        d = {k: after[k] - v for k, v in before.items()}
        require(min(d.values()) >= 0, 'PPE counter reset')
        require(not d['descriptors'] or d['reaps'], 'descriptors without reap')
        rings[ring] = d | dict(descriptors_per_reap=(
            d['descriptors'] / d['reaps'] if d['reaps'] else None))
    total = sum(v['descriptors'] for v in rings.values())
    shares = {k: v['descriptors'] / total if total else 0 for k, v in rings.items()}
    return dict(identity=a['identity'], rings=rings, descriptors=total,
                ring_shares=shares, dominant_share=max(shares.values()) if total else None,
                effective_rings=1 / sum(x*x for x in shares.values()) if total else None)


def preflight(lines, boot, seed):
    require(re.fullmatch(r'[0-9a-f]{8}', seed) and
            re.fullmatch(r'[0-9a-f-]{36}', boot), 'invalid PPE preflight pins')
    require(len(lines) > 2 and lines[0] == lines[-1] == boot,
            'PPE preflight boot mismatch')
    witness = parse(lines[1:-1])['identity']
    require(witness['seed'] == seed, 'required PPE seed not read back')
    return witness


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('capture', type=Path)
    parser.add_argument('--boot', required=True)
    parser.add_argument('--seed', required=True)
    args = parser.parse_args()
    print(json.dumps(preflight(args.capture.read_text().splitlines(),
                               args.boot, args.seed), indent=2))


if __name__ == '__main__':
    main()
