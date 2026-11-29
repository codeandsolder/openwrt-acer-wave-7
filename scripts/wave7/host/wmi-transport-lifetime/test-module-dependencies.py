#!/usr/bin/env python3
"""Check that modpost import order is irrelevant, but identity is strict."""
from pathlib import Path
import runpy

parse = runpy.run_path(str(Path(__file__).with_name('module-dependencies.py')))['dependencies']
assert parse('ath12k,mhi,mac80211,cfg80211,compat\n') == parse('ath12k,mac80211,mhi,cfg80211,compat\n')
assert parse('crc-ccitt,ppp_generic') == parse('ppp-generic,crc_ccitt')
assert parse('') == frozenset()
assert parse('a,b') != parse('a,c')
assert parse('a,b') != parse('a')
for raw in ('a,a', 'a-b,a_b', 'a,,b', ',a', 'a,', 'a\nb', 'a, b'):
    try:
        parse(raw)
    except ValueError:
        pass
    else:
        raise AssertionError(raw)
print('MODULE_DEPENDENCIES_PASS')
