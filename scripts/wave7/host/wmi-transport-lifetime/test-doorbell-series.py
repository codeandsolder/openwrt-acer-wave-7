#!/usr/bin/env python3
import copy
from pathlib import Path
import runpy

root=Path(__file__).parent
fixture=runpy.run_path(str(root/'test-load-series.py'))
m=runpy.run_path(str(root/'doorbell-series.py'))
s=m['series']
text=fixture['v2']
lines=[]
for line in text.splitlines():
    lines.append(line)
    if line.startswith('tx_enqueued:'):
        lines.append(line.replace('tx_enqueued:','tx_doorbells:').replace('0:','0:',1))
raw='\n'.join(lines)
boot,samples,policy=s['parse'](raw,with_doorbells=True)
assert boot==fixture['BOOT']
rows=[m['interval'](a,b) for a,b in zip(samples,samples[1:])]
expected={d:dict(total=dict(enqueued=1000,doorbells=1000)) for d in s['DEVICES']}
report=m['phase'](rows,9.9,27.1,expected)
assert len(report['intervals'])==16
assert all(v['doorbells_per_descriptor']==1 for v in report['radios'].values())
assert all(v['enqueued']==176 and v['completed']==160 for v in report['radios'].values())
assert s['prepare'](text)==s['prepare'](raw) # old derived report unchanged

def reject(f):
    try:f()
    except ValueError:return
    raise AssertionError('bad doorbell series accepted')

for bad in (raw.replace('tx_doorbells: 0:0 1:0 2:0 3:0\n','',1),
            raw.replace('tx_doorbells: 0:0 1:0 2:0 3:0','tx_doorbells: 0:0 1:0 2:0 2:0',1),
            raw.replace('tx_doorbells: 0:0 1:0 2:0 3:0','tx_doorbells: 0:0 1:0 2:0 3:0\ntx_doorbells: 0:0 1:0 2:0 3:0',1)):
    reject(lambda:s['parse'](bad,with_doorbells=True))
bad=copy.deepcopy(samples[1]);bad['doorbells'][s['DEVICES'][0]][0]=0
reject(lambda:m['interval'](samples[2],bad))
reject(lambda:m['phase'](rows,9.9,150,expected))
reject(lambda:m['phase'](rows,9.9,27.1,{d:dict(total=dict(enqueued=1,doorbells=1)) for d in s['DEVICES']}))
print('DOORBELL_SERIES_PASS exact counter inventories, unchanged sealed report, contained phase bounds')
