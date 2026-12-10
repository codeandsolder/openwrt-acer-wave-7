#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Attest the independently built NAND and RAM native RF descriptions."""
from pathlib import Path
import runpy
import sys


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ('5g', '6g'):
        sys.exit('usage: verify-wave7-native-rf.py 5g|6g DTB...')
    band = sys.argv[1]
    helper = runpy.run_path(str(Path(__file__).with_name(
        'wmi-transport-lifetime') / 'band-profile.py'))
    for path in sys.argv[2:]:
        helper['verify_rf_dtb'](Path(path).read_bytes(), band + '80')
    print(f'Wave7 native RF {band}: {len(sys.argv)-2} exact DTBs select matching external RF path')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, OSError) as exc:
        sys.exit(f'Wave7 native RF: {exc}')
