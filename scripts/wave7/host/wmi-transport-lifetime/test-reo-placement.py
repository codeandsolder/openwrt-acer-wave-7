#!/usr/bin/env python3
"""Verify REO placement evidence and lab-only seed witnesses."""
import copy
import importlib.util
import hashlib
from pathlib import Path
import re

root = Path(__file__).parent
spec = importlib.util.spec_from_file_location('compare', root / 'compare-load.py')
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

patch = (root / 'specs/lock-reo-seed-lab-only.patch').read_text()
seed = b''
for family, length in ((4,20),(6,44)):
    body = re.search(r'lab_seed'+str(family)+r'\[.*?\] = \{(.*?)\+\s*\};',patch,re.S)[1]
    data = bytes(int(x,16) for x in re.findall(r'0x([0-9a-f]{2})',body))
    assert len(data)==length
    seed += data
seed_id = hashlib.sha256(seed).hexdigest()
assert seed_id in patch
boot='91c58e4f-5a5d-4534-bb58-87dc3a38bc90'
line=lambda radio,pdev: f'[  123.000000] ath12k_wifi7_ahb {radio}: lab REO seed {seed_id} pdev {pdev} submitted'
valid='\n'.join((boot,line('c000000.wifi',1),line('soc@0:wifi',1)))
w=m.reo_seed_witness(valid,valid,boot)
assert set(w)=={'c000000.wifi','soc@0:wifi'} and all(v['seed']==seed_id for v in w.values())
assert m.reo_seed_witness(boot,boot,boot) is None
assert m.reo_seed_witness(valid+'\n'+line('soc@0:wifi',1),valid,boot)==w
bad_cases=[
    (valid,boot),
    (boot,valid),
    (valid,valid.replace(seed_id,'0'*64,1)),
    (valid,valid.replace('soc@0:wifi','unexpected.wifi')),
    (valid,valid.replace('submitted','failed')),
    (valid,valid.replace(boot,'other')),
    (valid,valid+'\n'+line('soc@0:wifi',2)),
    (valid,valid.splitlines()[0]+'\n'+valid.splitlines()[1]),
]
for a,b in bad_cases:
    try: m.reo_seed_witness(a,b,boot)
    except ValueError: pass
    else: raise AssertionError('unattested REO seed accepted')
for n in range(1,129):
    assert m.reo_distribution({0:n})['effective_rings']==1
    assert m.reo_distribution({0:n,1:n,2:n,3:n})['effective_rings']==4
    for ring in range(4):
        a={'radio':{'ring_packets':{ring:n}}}
        b={'radio':{'ring_packets':{(ring+1)%4:n}}}
        assert m.reo_placement_change(a,b)['radio']['total_variation']==1
        assert m.reo_placement_change(a,a)['radio']['total_variation']==0
        assert m.reo_placement_change(a,{'radio':{'ring_packets':{r:n for r in range(4)}}})['radio']['total_variation']==.75
assert m.reo_distribution({0:0}) is None
phase=dict(directions={'uplink':{'mbps':100}},latency={k:{'rtt_ms':None} for k in ('v4','v6')})
a=dict(boot=boot,identity={},phases=dict.fromkeys(m.load.MODES,phase))
b=copy.deepcopy(a)
assert m.compare(a,b)['reo_seed_status']=='same_boot'
b['boot']='second'
assert m.compare(a,b)['reo_seed_status']=='uncontrolled_across_boots'
for r in (a,b): r['identity']['reo_seed_witness']=w
assert m.compare(a,b,require_reo_seed=seed_id)['reo_seed_status']=='same_submitted_lab_seed'
for pin in ('0'*64,'invalid'):
    try: m.compare(a,b,require_reo_seed=pin)
    except ValueError: pass
    else: raise AssertionError('wrong seed pin accepted')
print('REO_PLACEMENT_PASS 1792 distribution checks, lab seed and cross-boot qualification')

import runpy
preflight = runpy.run_path(str(root/'reo-seed-preflight.py'))['preflight']
assert preflight(valid+'\n'+boot,boot,seed_id)==w
for capture,pin in ((valid,seed_id),(valid+'\nother',seed_id),
                    (valid+'\n'+boot,'0'*64),
                    (boot+'\n'+line('c000000.wifi',1)+'\n'+boot,seed_id),
                    (boot+'\n'+boot,seed_id)):
    try: preflight(capture,boot,pin)
    except ValueError: pass
    else: raise AssertionError('unattested REO preflight')
print('REO_SEED_PREFLIGHT_PASS')
