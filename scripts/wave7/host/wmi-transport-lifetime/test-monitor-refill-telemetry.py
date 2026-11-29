#!/usr/bin/env python3
"""Check optional per-radio refill counters, debt gauges and publication rates."""
import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location('load', Path(__file__).with_name('load-ap-delta.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

keys = [f'/sys/kernel/debug/ath12k/{dev}/device_dp_stats' for dev in ('ipq5332', 'qcn6432')]

def lines(credits, posted, batches, deferred, pending):
    return [f'mon_refill_{k}: {v}' for k, v in
            zip(('credits', 'posted', 'batches', 'deferred', 'pending'),
                (credits, posted, batches, deferred, pending))]

before = lines(1024, 1020, 40, 4, 4)
after = lines(2048, 2048, 56, 6, 0)
zeros = lines(0, 0, 0, 0, 0)
a = m.parse_monitor_refill(dict(zip(keys, (zeros, before))))
b = m.parse_monitor_refill(dict(zip(keys, (zeros, after))))
d = m.monitor_refill_delta(a, b)
assert d['qcn6432'] == dict(counters=dict(credits=1024, posted=1028, batches=16, deferred=2),
                           pending_before=4, pending_after=0, buffers_per_publication=1028/16)
assert d['ipq5332']['buffers_per_publication'] is None
assert not m.parse_monitor_refill(dict.fromkeys(keys, ['other: 1']))
bad = [[], after[:-1], after + after[:1], after[:-1]+['mon_refill_pending: -1'],
       after[:-1]+['mon_refill_pending: 4294967296'], after[:-1]+['mon_refill_other: 0']]
for rows in bad:
    try:
        m.parse_monitor_refill(dict(zip(keys, (zeros, rows))))
    except ValueError:
        pass
    else:
        raise AssertionError(f'accepted bad counters: {rows}')
try:
    m.monitor_refill_delta(b, a)
except ValueError:
    pass
else:
    raise AssertionError('accepted counter reset')
print('MONITOR_REFILL_TELEMETRY_PASS valid=2 rejected=7')
