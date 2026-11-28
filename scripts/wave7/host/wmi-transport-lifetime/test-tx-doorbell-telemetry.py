#!/usr/bin/env python3
"""Exercise optional doorbell telemetry against actual capture schemas."""
import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location('compare', Path(__file__).with_name('compare-load.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
base = [f'{name}: 0:10 1:20 2:30 3:40' for name in sorted(m.load.TX_MATRIX)]
sg = [f'{name}: 0:1 1:2 2:3 3:4' for name in sorted(m.load.SG_MATRIX)]
door = ['tx_doorbells: 0:5 1:10 2:15 3:20']
keys = ['/sys/kernel/debug/ath12k/ipq5332/device_dp_stats',
        '/sys/kernel/debug/ath12k/qcn6432/device_dp_stats']
for lines in (base, base+sg, base+door, base+sg+door):
    parsed = m.load.parse_tx_matrices(dict.fromkeys(keys, lines))
    summary = m.doorbell_summary(parsed)
    if door[0] in lines:
        assert set(summary) == {'ipq5332', 'qcn6432'}
        assert summary['ipq5332']['total'] == dict(enqueued=100, doorbells=50, doorbells_per_descriptor=.5)
    else:
        assert not summary
for a,b in [(base,base+door), (base+door+door,base+door),
            (base+['tx_doorbells: 0:5 1:10 2:15'],base+door),
            (base+['tx_doorbells: 0:5 1:10 2:15 4:20'],base+door),
            (base+sg[:-1]+door,base+sg+door)]:
    try:
        m.load.parse_tx_matrices(dict(zip(keys,(a,b))))
    except ValueError:
        pass
    else:
        raise AssertionError('accepted incomplete/ambiguous telemetry')
assert m.doorbell_summary({'radio': {'tx_enqueued/0':0,'tx_doorbells/0':2}})['radio']['total']['doorbells_per_descriptor'] is None
print('TX_DOORBELL_TELEMETRY_PASS valid=4 rejected=5')
