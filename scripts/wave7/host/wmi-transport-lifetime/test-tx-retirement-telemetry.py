#!/usr/bin/env python3
"""Verify complete per-ring retirement counters and batch effectiveness."""
import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location('compare', Path(__file__).with_name('compare-load.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
base = [f'{name}: 0:80 1:40 2:0 3:8' for name in sorted(m.load.TX_MATRIX)]
groups = [
    [f'{name}: 0:1 1:2 2:0 3:4' for name in sorted(matrix)]
    for matrix in m.load.OPTIONAL_TX_MATRICES[:-1]
]
retirement = ['tx_retire_records: 0:80 1:44 2:0 3:8',
              'tx_retire_batches: 0:10 1:6 2:0 3:2',
              'tx_cookie_pool_locks: 0:10 1:12 2:0 3:8']
keys = ['/sys/kernel/debug/ath12k/ipq5332/device_dp_stats',
        '/sys/kernel/debug/ath12k/qcn6432/device_dp_stats']
for mask in range(16):
    lines = base + [row for i, group in enumerate(groups + [retirement])
                    if mask & (1 << i) for row in group]
    result = m.retirement_summary(m.load.parse_tx_matrices(dict.fromkeys(keys, lines)))
    if mask & 8:
        assert set(result) == {'ipq5332', 'qcn6432'}
        q = result['qcn6432']
        assert q['total'] == dict(records=132, batches=18, cookie_pool_locks=30,
                                  completed=128, records_per_batch=132/18,
                                  pool_locks_per_completion=30/128)
        assert q['rings']['0']['records_per_batch'] == 8
        assert q['rings']['0']['pool_locks_per_completion'] == .125
        assert q['rings']['2']['records_per_batch'] is None
        assert q['rings']['2']['pool_locks_per_completion'] is None
    else:
        assert not result
for a, b in [(base, base+retirement),
             (base+retirement[:-1], base+retirement),
             (base+retirement+retirement[:1], base+retirement),
             (base+retirement[:2]+[retirement[2].replace('3:8','4:8')], base+retirement)]:
    try:
        m.load.parse_tx_matrices(dict(zip(keys, (a, b))))
    except ValueError:
        pass
    else:
        raise AssertionError('accepted incomplete/ambiguous retirement telemetry')
print('TX_RETIREMENT_TELEMETRY_PASS valid=16 rejected=4')
