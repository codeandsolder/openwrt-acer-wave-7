#!/usr/bin/env python3
"""Reject all uncontrolled differences in the same-boot tuple-plan contrast."""
import copy
import json
from pathlib import Path
import runpy
import tempfile

root=Path(__file__).parent
fixture=runpy.run_path(str(root/'test-module-ab-summary.py'))
s=runpy.run_path(str(root/'module-ab-summary.py'))
compare=fixture['compare']
reject=fixture['reject']
runs=copy.deepcopy(fixture['runs'])
plans=s['flow_plans']()
for name,r in runs.items():
    plan='c' if name=='b' else 'a'
    r['boot']='one-boot'
    r['image_sha256']='one-image'
    r['identity'].update(flow_plan=plan,tcp_source_ports=s['flow']['flow_ports'](plans[plan]))
a,b=runs['a'],runs['b']
assert compare(a,b,compare_flow=True)['matched_except_flow']
reject(lambda:compare(a,b))
for field,value in (('boot','other'),('image_sha256','other')):
    reject(lambda:compare(a,b|{field:value},compare_flow=True))
for key,value in (('flow_plan','b'),('tcp_source_ports',a['identity']['tcp_source_ports']),
                  ('wireless_policy','other')):
    reject(lambda:compare(a,b|{'identity':b['identity']|{key:value}},compare_flow=True))
with tempfile.TemporaryDirectory() as td:
    d=Path(td)
    plan=dict(control='a',treatment='c',irq_plan='reo-all')
    (d/'contrast-plan.json').write_text(json.dumps(plan))
    for name,r in runs.items():
        (d/f'{name}-dir.txt').write_text(r['path']+'\n')
    for edge,left,right in s['EDGES']:
        (d/f'{edge}.json').write_text(json.dumps(compare(runs[left],runs[right],compare_flow=edge!='drift')))
    result=s['summarize'](*s['collect'](d,'flow'))
    assert result['phases']['downlink']['downlink_mbps']['values']['b']==120
    for bad in (plan|{'treatment':'b'},plan|{'control':'c'},plan|{'irq_plan':'spread'}):
        (d/'contrast-plan.json').write_text(json.dumps(bad))
        reject(lambda:s['collect'](d,'flow'))
print('FLOW_CONTRAST_PASS strict tuple directions, same image/boot, three matched edges')
