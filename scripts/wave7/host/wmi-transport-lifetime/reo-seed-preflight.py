#!/usr/bin/env python3
"""Verify the submitted Wi-Fi hash keys on the exact boot before traffic."""
import argparse
import json
from pathlib import Path
import runpy

witness = runpy.run_path(str(Path(__file__).with_name('compare-load.py')))['reo_seed_witness']


def preflight(text, boot, seed):
    lines = text.splitlines()
    if len(lines) < 3 or lines[0] != boot or lines[-1] != boot:
        raise ValueError('REO preflight boot mismatch')
    values = witness(text, text, boot)
    if not values or len(values) != 2 or any(v['seed'] != seed for v in values.values()):
        raise ValueError('required lab REO seed not submitted')
    return values


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('capture', type=Path)
    p.add_argument('boot')
    p.add_argument('seed')
    a = p.parse_args()
    print(json.dumps(preflight(a.capture.read_text(), a.boot, a.seed), indent=2))
