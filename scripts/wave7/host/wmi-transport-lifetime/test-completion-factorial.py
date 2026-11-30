#!/usr/bin/env python3
"""Exercise all four affinity edges using the real qualification comparator."""
import copy
import importlib.util
import json
from pathlib import Path
import tempfile


def module(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name+'.py'))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


m = module('compare-load')
f = module('completion-factorial')
boot = 'bf76e34f-beec-40e2-92ab-ba8e2afd5817'
names = [f'txcmpl_{i}' for i in range(4,16)] + [f'rxdesc_{i}' for i in range(12,16)]
original = {name:dict(configured=[0,1,2,3],effective=[0]) for name in names}
for i in range(4):
    original[f'rxdesc_{12+i}'] = dict(configured=[i],effective=[i])
edma_plan = {f'txcmpl_{i}':i%4 for i in range(4,16) if i%4}
wifi_plans = {name:{78+g:c for g,c in m.irq_plans()[name].items()}
              for name in ('reo-all','reo-tx')}


def capture(name, value, wifi, edma):
    wifi_plan = wifi_plans['reo-tx' if wifi else 'reo-all']
    edma_affinity = m.edma_tx_expected(original,edma_plan) if edma else original
    identity = {'diagnostic_profiles': ['irq-profile.txt','load-series.txt']}
    if edma:
        identity['diagnostic_profiles'].insert(0,'edma-tx-profile.txt')
    phases = {}
    for mode in f.MODES:
        identity[f'affinity_{mode}'] = dict.fromkeys(range(78,90),'0') | wifi_plan
        identity[f'edma_affinity_{mode}'] = edma_affinity
        directions = ('uplink','downlink') if mode == 'bidirectional' else (mode,)
        def activity(irq,cpu,count):
            return dict(irq=irq,per_cpu=[count if i==cpu else 0 for i in range(4)],total=count)
        phases[mode] = dict(directions={d:{'mbps':value} for d in directions},
            latency={k:{'rtt_ms':None} for k in ('v4','v6')},
            cpu={str(i):dict(busy_pct=90-i,softirq_pct=80-i) for i in range(4)},
            cpu_cost=dict(elapsed_s=10,busy_ns_per_station_packet=20000,
                          busy_core_seconds_per_station_gbit=2),
            softnet={str(i):{'counters':{'time_squeeze':100-i}} for i in range(4)},
            irq_activity=dict(
                qcn6432={str(i):activity(78+i,int(wifi_plan.get(78+i,0)),100) for i in range(12)},
                edma={n:activity(37+i,v['effective'][0],100)
                      for i,(n,v) in enumerate(edma_affinity.items())}),
            tx_doorbells={'radio':{'total':{'doorbells_per_descriptor':.5}}})
    return dict(boot=boot,image_sha256='image',path=name,identity=identity,
                irq_profile=wifi_plan,edma_tx_profile=edma_plan if edma else None,phases=phases)


runs = {name:capture(name,v,w,e) for name,v,w,e in
        [('a',100,False,False),('a2',110,False,False),('wifi',120,True,False),
         ('edma',130,False,True),('both',150,True,True)]}
with tempfile.TemporaryDirectory() as td:
    root = Path(td)
    for filename,left,right,flag in f.EDGES:
        report = m.compare(runs[left],runs[right],
                           compare_irq=flag=='matched_except_irq',
                           compare_edma_tx=flag=='matched_except_edma_tx')
        assert report[flag]
        (root/(filename+'.json')).write_text(json.dumps(report))
    recovered = f.collect(root)
    result = f.summarize(recovered)['phases']
    throughput = result['downlink']['downlink_mbps']
    assert throughput['control_mean']==105 and throughput['control_drift']==10
    assert throughput['wifi_without_edma']==15 and throughput['edma_without_wifi']==25
    assert throughput['wifi_with_edma']==20 and throughput['edma_with_wifi']==30
    assert throughput['interaction']==5 and throughput['combined_minus_control']==45
    assert throughput['combined_outside_control_range']
    assert result['bidirectional']['aggregate_mbps']['interaction']==10
    assert result['downlink']['wifi_tx_groups_cpu0_irq_per_s']['values']['both']==10
    assert result['downlink']['edma_tx_cpu0_irq_per_s']['values']['both']==30
    assert result['downlink']['edma_tx_cpu0_irq_per_s']['values']['a']==120
    assert result['downlink']['cpu0_time_squeeze_per_s']['values']['both']==10
    def reject(fn):
        try:
            fn()
        except ValueError:
            return
        raise AssertionError('invalid factorial accepted')
    for filename,left,right,flag in f.EDGES:
        path=root/(filename+'.json')
        raw=path.read_text()
        report=json.loads(raw)
        for field,value in ((flag,False),('reo_seed_status','uncontrolled_across_boots')):
            bad=copy.deepcopy(report);bad[field]=value
            path.write_text(json.dumps(bad))
            reject(lambda:f.collect(root))
        bad=copy.deepcopy(report);bad['candidate']['path']='unrelated'
        path.write_text(json.dumps(bad))
        reject(lambda:f.collect(root))
        path.write_text(raw)
    # Combined profile is not accepted as a one-domain contrast.
    reject(lambda:m.compare(runs['a'],runs['both'],compare_irq=True))
    reject(lambda:m.compare(runs['a'],runs['both'],compare_edma_tx=True))
    bad=copy.deepcopy(recovered)
    bad['both']['phases']['downlink']['tx_doorbells']['other']={'total':{'doorbells_per_descriptor':.25}}
    reject(lambda:f.summarize(bad))
    assert f.contrast(dict(a=1,a2=2,wifi=None,edma=2,both=3))['effects'] is None
print('COMPLETION_FACTORIAL_PASS seven qualified edges, exact capture identity, 21 damaged reports, independent axis and interaction metrics')
