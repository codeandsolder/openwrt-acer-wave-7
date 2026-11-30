#!/usr/bin/env python3
import copy
from pathlib import Path
import runpy

root=Path(__file__).parent
m=runpy.run_path(str(root/'control-variation.py'))
fixture=runpy.run_path(str(root/'test-module-ab-summary.py'))
runs=copy.deepcopy(list(fixture['runs'].values()))
seed,ppe=fixture['seed'],fixture['ppe']['seed']
for i,r in enumerate(runs):
    r['image_sha256']='same-image'
    r['boot']='one-boot' if i<2 else 'another-boot'
    for phase in r['phases'].values():
        phase['tx_doorbells']={m['RADIO']:dict(total=dict(doorbells_per_descriptor=1-i*.25))}
        phase['aql']['pending_us']['BE']['median']=100+i
        phase['irq_activity']['qcn6432']={int(k):v for k,v in phase['irq_activity']['qcn6432'].items()}
res=m['describe'](runs,fixture['compare'],seed,ppe)
d=res['groups']['all']['phases']['downlink']
assert d['metrics']['downlink_mbps']['min']==100
assert d['metrics']['downlink_mbps']['max']==120
# Fixture throughput 100,120,110 and writes 1,.75,.5.
assert abs(d['goodput_associations'][m['DOORBELLS']]['spearman']+.5)<1e-12
assert res['groups']['one-boot']['phases']['downlink']['goodput_associations'][m['DOORBELLS']]['spearman'] is None
assert m['ranks']([3,1,1,2])==[3,.5,.5,2]
assert m['association']([1,2,3],[2,2,2])['pearson'] is None
for field,value in (('image_sha256','other'),('path',runs[0]['path'])):
    bad=copy.deepcopy(runs);bad[1][field]=value
    fixture['reject'](lambda:m['describe'](bad,fixture['compare'],seed,ppe))
bad=copy.deepcopy(runs);bad[1]['identity']['flow_plan']='b'
fixture['reject'](lambda:m['describe'](bad,fixture['compare'],seed,ppe))
print('CONTROL_VARIATION_PASS identical image/treatment, seed gates, tied ranks and insufficient samples')
