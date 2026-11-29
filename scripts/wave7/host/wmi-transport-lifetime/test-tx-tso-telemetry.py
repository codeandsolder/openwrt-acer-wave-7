#!/usr/bin/env python3
"""Validate complete optional per-radio TSO counters and interval summaries."""
import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location('compare', Path(__file__).with_name('compare-load.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
base = [f'{name}: 0:10 1:20 2:30 3:40' for name in sorted(m.load.TX_MATRIX)]
sg = [f'{name}: 0:1 1:2 2:3 3:4' for name in sorted(m.load.SG_MATRIX)]
door = ['tx_doorbells: 0:5 1:10 2:15 3:20']
tso = ['tx_tso_batches: 0:0 1:1 2:3 3:2',
       'tx_tso_segments: 0:0 1:6 2:12 3:12',
       'tx_tso_completed: 0:1 1:6 2:12 3:10']
keys = ['/sys/kernel/debug/ath12k/ipq5332/device_dp_stats', '/sys/kernel/debug/ath12k/qcn6432/device_dp_stats']
for mask in range(8):
    lines = base + (sg if mask & 1 else []) + (door if mask & 2 else []) + (tso if mask & 4 else [])
    result = m.tso_summary(m.load.parse_tx_matrices(dict.fromkeys(keys, lines)))
    if mask & 4:
        assert set(result) == {'ipq5332', 'qcn6432'}
        assert result['qcn6432']['total'] == dict(batches=6, segments=30, completed=29,
                                                  segments_per_batch=5, fraction_of_descriptors=.3)
        assert result['qcn6432']['rings']['0']['segments_per_batch'] is None
    else:
        assert not result
for a,b in [(base,base+tso), (base+tso[:-1],base+tso), (base+tso+tso[:1],base+tso),
            (base+tso[:2]+[tso[2].replace('3:10','4:10')],base+tso)]:
    try:
        m.load.parse_tx_matrices(dict(zip(keys,(a,b))))
    except ValueError:
        pass
    else:
        raise AssertionError('accepted incomplete/ambiguous TSO telemetry')
print('TX_TSO_TELEMETRY_PASS valid=8 rejected=4')
