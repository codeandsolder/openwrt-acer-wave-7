#!/usr/bin/env python3
"""Qualify a bounded same-boot BE queue limit treatment."""
from pathlib import Path
import re
import runpy

series = runpy.run_path(str(Path(__file__).with_name('load-series.py')))
require = series['require']


def expected_policy(original, requested):
    import copy
    require(original['enabled'] == 1 and
            original['limits_us']['BE']['high'] < requested <= original['threshold_us'],
            'invalid BE high-limit treatment')
    expected = copy.deepcopy(original)
    expected['limits_us']['BE']['high'] = requested
    return expected


def parse(text, boot, intervals, active):
    lines = iter(text.splitlines())
    require(next(lines, '') == 'AQL_LIMIT_ORIGINAL', 'missing original AQL policy')
    original = series['aql_policy'](lines)
    ready = re.fullmatch(r'AQL_LIMIT_READY boot=([0-9a-f-]{36}) uptime=(\d+\.\d+) high=(\d+) seconds=335', next(lines, ''))
    stop = re.fullmatch(r'AQL_LIMIT_STOP boot=([0-9a-f-]{36}) uptime=(\d+\.\d+)', next(lines, ''))
    require(ready and stop and ready[1] == stop[1] == boot, 'AQL limit boot identity')
    start, end = float(ready[2]), float(stop[2])
    require(334 <= end-start <= 340 and all(start <= a < b <= end for a,b in intervals.values()),
            'AQL limit does not cover load phases')
    requested = int(ready[3])
    require(active == expected_policy(original, requested), 'unexpected active AQL policy')
    require(next(lines, '') == 'AQL_LIMIT_RESTORE' and series['aql_policy'](lines) == original,
            'AQL limit not restored')
    require(next(lines, '') == 'AQL_LIMIT_END rc=0' and next(lines, None) is None,
            'AQL limit profile incomplete')
    return dict(original=original, requested_high_us=requested)
