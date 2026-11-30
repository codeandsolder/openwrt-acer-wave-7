#!/usr/bin/env python3
"""Verify arrival coalescing witness, including asynchronous boundary crossings."""
import importlib.util
from pathlib import Path
spec = importlib.util.spec_from_file_location('compare', Path(__file__).with_name('compare-load.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
cpus = range(4)
p = m.load.parse_txq_arrival
d = m.load.txq_arrival_delta
a = p(['0 30 3', '1 30 3', '2 0 0', '3 0 0'], cpus)
b = p(['0 130 13', '1 80 13', '2 16 1', '3 0 0'], cpus)
x = d(a,b)
assert x['arrivals']==166 and x['rounds']==21 and x['arrivals_per_round']==166/21
assert x['cpus'][2]==dict(arrivals=16,rounds=1)
assert d(a,a)['arrivals_per_round'] is None
# A scheduled wake can cross the boundary, so a delta may have rounds but no arrivals.
assert d(a,p(['0 30 4','1 30 3','2 0 0','3 0 0'],cpus))['arrivals']==0
for rows in (['0 1 1']*4,['0 1 2','1 0 0','2 0 0','3 0 0'],['0 1 -1'],['0 0 0','1 0 0','2 0 0']):
    try: p(rows,cpus)
    except ValueError: pass
    else: raise AssertionError(rows)
try: d(b,a)
except ValueError: pass
else: raise AssertionError('counter reset accepted')
print('TXQ_ARRIVAL_TELEMETRY_PASS')

p = m.load.parse_txq_trywake
d = m.load.txq_trywake_delta
a = p(['0 30 30 3', '1 0 30 3', '2 0 0 0', '3 0 0 0'], cpus)
b = p(['0 130 130 13', '1 80 80 13', '2 20 16 1', '3 0 0 0'], cpus)
x = d(a,b)
assert x['arrivals']==366 and x['immediate']==200 and x['contended']==166
assert x['rounds']==21 and x['contention_fraction']==166/366
assert x['contended_per_round']==166/21
assert x['cpus'][2]==dict(immediate=20,contended=16,rounds=1)
assert d(a,a)['contention_fraction'] is None
# A retry scheduled before the interval can run after its opening snapshot.
assert d(a,p(['0 30 30 4','1 0 30 3','2 0 0 0','3 0 0 0'],cpus))['contended']==0
for rows in (['0 1 1 1']*4,['0 10 1 2','1 0 0 0','2 0 0 0','3 0 0 0'],
             ['0 1 -1 0'],['0 0 0 0','1 0 0 0','2 0 0 0'],
             ['0 1 1','1 0 0 0','2 0 0 0','3 0 0 0']):
    try: p(rows,cpus)
    except ValueError: pass
    else: raise AssertionError(rows)
for before,after in ((b,a),(a,{0:a[0]}),(a,{i:dict(arrivals=1,rounds=0) for i in cpus})):
    try: d(before,after)
    except ValueError: pass
    else: raise AssertionError('counter reset/schema mismatch accepted')
print('TXQ_TRYWAKE_TELEMETRY_PASS')
