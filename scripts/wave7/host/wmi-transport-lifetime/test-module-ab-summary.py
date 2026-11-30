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

# Same-boot AQL treatment uses the identical metric aggregation and
# independently verifies the three exact edge identities.
policy = dict(enabled=1, threshold_us=24000,
              limits_us={'BE':dict(low=5000,high=12000)})
plan_aql = dict(high_us=18000,flow_plan='a',irq_plan='reo-all')
same = copy.deepcopy(runs)
for r in same.values():
    r['boot']='one-boot'
    r['image_sha256']='one-image'
    r['identity'].update(aql_policy=copy.deepcopy(policy),diagnostic_profiles=['irq-profile.txt','load-series.txt'])
    for phase in r['phases'].values():
        phase['latency']['v6'].update(sent=100,received=99,rtt_ms=dict(mean=5,max=20))
same['b']['identity'].update(aql_limit_profile=dict(original=policy,requested_high_us=18000),
    aql_policy=dict(enabled=1,threshold_us=24000,limits_us={'BE':dict(low=5000,high=18000)}),
    diagnostic_profiles=['aql-limit-profile.txt','irq-profile.txt','load-series.txt'])
with tempfile.TemporaryDirectory() as td:
    d=Path(td)
    (d/'contrast-plan.json').write_text(json.dumps(plan_aql))
    for name,r in same.items():
        (d/f'{name}-dir.txt').write_text(r['path']+'\n')
    for edge,left,right in s['EDGES']:
        r=compare(same[left],same[right],compare_aql_limit=edge!='drift')
        (d/f'{edge}.json').write_text(json.dumps(r))
    recovered=collect(d,'aql')
    summary=summarize(*recovered)
    assert summary['phases']['downlink']['v6_loss_fraction']['values']['b']==.01
    assert summary['phases']['downlink']['v6_max_rtt_ms']['values']['b']==20
    reject(lambda:collect(d,'spread'))
    for edge,_,_ in s['EDGES']:
        p=d/f'{edge}.json';raw=p.read_text();r=json.loads(raw)
        for k,v in (('matched_except_irq',True),('ppe_rss_status','same_attested_config'),
                    ('mismatches',['flow_plan'])):
            bad=copy.deepcopy(r);bad[k]=v;p.write_text(json.dumps(bad))
            reject(lambda:collect(d,'aql'))
        p.write_text(raw)
    for k,v in (('high_us',20000),('flow_plan','b'),('irq_plan','default')):
        bad=plan_aql|{k:v};(d/'contrast-plan.json').write_text(json.dumps(bad))
        reject(lambda:collect(d,'aql'))
    (d/'contrast-plan.json').write_text(json.dumps(plan_aql))
    for field in ('boot','image_sha256'):
        for edge,key in (('ab','candidate'),('a2b','candidate')):
            p=d/f'{edge}.json';r=json.loads(p.read_text());r[key][field]='other';p.write_text(json.dumps(r))
        reject(lambda:collect(d,'aql'))
        for edge,left,right in s['EDGES']:
            (d/f'{edge}.json').write_text(json.dumps(compare(same[left],same[right],compare_aql_limit=edge!='drift')))
print('AQL_AB_SUMMARY_PASS exact policy, same boot/image, three edge qualification and latency')

# Immediate chaining must not silently reuse a stale or unrelated control.
from datetime import datetime,timedelta,timezone
reuse=runpy.run_path(str(root/'reuse-module-control.py'))['controls']
now=datetime.now(timezone.utc)
with tempfile.TemporaryDirectory() as td:
    lab=Path(td)
    parent=lab/'parent'
    previous=lab/'previous'
    candidate=lab/'next'
    candidate.mkdir()
    prior=previous/'harness-verification'/'complete'
    prior.mkdir(parents=True)
    before=parent/'runs'/'native-a'
    restored=parent/'runs'/'native-a2'
    old=previous/'runs'/'native-b'
    fixtures=copy.deepcopy(runs)
    for name,p in (('a',before),('b',old),('a2',restored)):
        c=p/'client-ab-fixture'
        c.mkdir(parents=True)
        (p/'status').write_text('SOAK_PASS\n')
        fixtures[name]['path']=str(c)
        (prior/f'{name}-spread-dir.txt').write_text(str(c)+'\n')
    reuse_plan=plan|dict(a_mode='--single-link',b_mode='--single-link')
    (prior/'contrast-plan.json').write_text(json.dumps(reuse_plan))
    (prior/'wrapper.log').write_text(f'PROFILED_MODULE_AB_COMPLETE {now.isoformat()}\n')
    (prior/'restored-run.txt').write_text(str(restored)+'\n')
    (prior/'candidate-run.txt').write_text(str(old)+'\n')
    (prior/'summary-spread.json').write_text('{}')
    for edge,left,right in s['EDGES']:
        (prior/f'{edge}-spread.json').write_text(json.dumps(compare(fixtures[left],fixtures[right],
                   require_reo_seed=seed,require_ppe_seed=ppe['seed'])))
    def read_run(path,band):
        assert band=='6'
        r=copy.deepcopy(next(r for r in fixtures.values() if r['path']==str(path)))
        # Actual comparator returns integer CPU/ring keys before JSON.
        for phase in r['phases'].values():
            phase['irq_activity']['qcn6432']={int(k):v for k,v in phase['irq_activity']['qcn6432'].items()}
        return r
    def run(**kwargs):
        return reuse(**(dict(prior=prior,parent_run=restored,candidate=candidate,plan=reuse_plan,
                            band='6',now=now,read_run=read_run)|kwargs))
    assert run()['controls']=={'spread':fixtures['a2']['path']}
    reject(lambda:run(now=now+timedelta(seconds=301)))
    reject(lambda:run(now=now-timedelta(seconds=1)))
    reject(lambda:run(parent_run=before))
    reject(lambda:run(candidate=previous))
    reject(lambda:run(plan=reuse_plan|{'flow_plan':'b'}))
    reject(lambda:run(read_run=lambda p,b:read_run(p,b)|{'image_sha256':'changed'}))
    (prior/'wrapper.log').write_text('failed\n')
    reject(run)
print('MODULE_CONTROL_REUSE_PASS live predecessor provenance, fresh complete plan, all raw seals requalified')
