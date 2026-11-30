#!/usr/bin/env python3
"""Exercise the actual comparator and three-edge module report."""
import copy
import json
from pathlib import Path
import runpy
import tempfile

root = Path(__file__).parent
m = runpy.run_path(str(root/'compare-load.py'))
s = runpy.run_path(str(root/'module-ab-summary.py'))
compare, collect, summarize, contrast = m['compare'], s['collect'], s['summarize'], s['contrast']
seed = '1'*64
ppe = dict(seed='106fa778', config_sha256='2'*64)
plan = dict(loads='irq', reo_seed=seed, ppe_seed=ppe['seed'], flow_plan='a', irq_plan='reo-all')
identity = dict(reo_seed_witness={r:dict(seed=seed) for r in ('radio0','radio1')},
                ppe_rss_witness=ppe, flow_plan='a')
def capture(name, value, cost, image):
    phases = {}
    for mode in s['MODES']:
        directions = ('uplink','downlink') if mode == 'bidirectional' else (mode,)
        def activity(irq):
            return dict(irq=irq, per_cpu=[100,0,0,0], total=100)
        phases[mode] = dict(directions={d:dict(mbps=value,retransmits_per_MiB=.1) for d in directions},
            latency={k:dict(rtt_ms=dict(mean=5)) for k in ('v4','v6')},
            cpu={str(i):dict(busy_pct=90-i,softirq_pct=80-i) for i in range(4)},
            cpu_cost=dict(elapsed_s=10,busy_ns_per_station_packet=cost,busy_core_seconds_per_station_gbit=2),
            softnet={str(i):dict(counters=dict(time_squeeze=100-i)) for i in range(4)},
            irq_activity=dict(qcn6432={str(i):activity(78+i) for i in range(12)},
                              edma={f'txcmpl_{i}':activity(i) for i in range(4,16)}),
            tx_doorbells={'radio':dict(total=dict(doorbells_per_descriptor=.5))},
            ppe_rss=dict(effective_rings=2,dominant_share=.5,ring_shares={'12':.5,'13':.5,'14':0,'15':0}),
            aql=dict(samples=10,pending_us={'BE':dict(median=12000,max=12000,at_or_above_policy_high_samples=8)}))
    return dict(boot=name,image_sha256=image,path=f'/captures/{name}',identity=copy.deepcopy(identity),phases=phases)

runs = {name:capture(name,v,c,img) for name,v,c,img in
        [('a',100,20000,'parent'),('b',120,15000,'candidate'),('a2',110,22000,'parent')]}

def reject(f):
    try:
        f()
    except ValueError:
        return
    raise AssertionError('invalid A/B/A accepted')

with tempfile.TemporaryDirectory() as td:
    d = Path(td)
    (d/'contrast-plan.json').write_text(json.dumps(plan))
    for name,r in runs.items():
        (d/f'{name}-spread-dir.txt').write_text(r['path']+'\n')
    for edge,left,right in s['EDGES']:
        report=compare(runs[left],runs[right],require_reo_seed=seed,require_ppe_seed=ppe['seed'])
        assert report['matched']
        (d/f'{edge}-spread.json').write_text(json.dumps(report))
    recovered=collect(d,'spread')
    summary=summarize(*recovered)
    down=summary['phases']['downlink']
    assert down['downlink_mbps']['control_mean']==105
    assert down['downlink_mbps']['candidate_minus_control']==15
    assert down['downlink_mbps']['candidate_position']=='above'
    assert down['busy_ns_per_station_packet']['candidate_position']=='below'
    assert down['aql_BE_high_fraction']['values']['b']==.8
    assert down['ppe_ring14_share']['candidate_pct'] is None
    assert summary['phases']['bidirectional']['aggregate_mbps']['candidate_minus_control']==30
    reject(lambda:collect(d,'default'))
    for edge,_,_ in s['EDGES']:
        p=d/f'{edge}-spread.json'
        raw=p.read_text()
        report=json.loads(raw)
        for key,value in (('matched',False),('mismatches',['flow_plan']),
                          ('matched_except_irq',True),('reo_seed_status','uncontrolled_across_boots'),
                          ('ppe_rss_status','uncontrolled_across_boots')):
            bad=copy.deepcopy(report);bad[key]=value;p.write_text(json.dumps(bad))
            reject(lambda:collect(d,'spread'))
        bad=copy.deepcopy(report);bad['candidate']['path']='/captures/other'
        p.write_text(json.dumps(bad));reject(lambda:collect(d,'spread'));p.write_text(raw)
    for field,value in (('boot','a'),('image_sha256','candidate')):
        p=d/'drift-spread.json';q=d/'a2b-spread.json'
        oldp,oldq=p.read_text(),q.read_text()
        left,right=json.loads(oldp),json.loads(oldq)
        left['candidate'][field]=right['baseline'][field]=value
        p.write_text(json.dumps(left));q.write_text(json.dumps(right))
        reject(lambda:collect(d,'spread'))
        p.write_text(oldp);q.write_text(oldq)
    bad=copy.deepcopy(runs)
    bad['b']['phases']['downlink'].pop('aql')
    reject(lambda:summarize(plan,bad))
    for bad in (-1,float('nan'),float('inf'),True):
        reject(lambda:contrast(dict(a=1,b=bad,a2=2)))
    assert contrast(dict(a=0,b=0,a2=0))['candidate_position']=='within'
    assert contrast(dict(a=0,b=None,a2=0))['effects'] is None
print('MODULE_AB_SUMMARY_PASS exact three-edge identity, controls, metric inventory and invalid evidence')
