#!/usr/bin/env python3
"""Check exact named EDMA IRQ affinity, independent of Linux IRQ numbering."""
import importlib.util
from pathlib import Path
spec = importlib.util.spec_from_file_location('compare', Path(__file__).with_name('compare-load.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
p = m.load.parse_edma_affinity
names = [f'txcmpl_{i}' for i in range(4,16)] + [f'rxdesc_{i}' for i in range(12,16)]
def fixture(offset):
    irqs = {f'{offset+i}:GIC-0 {200+i} Level {name}': (0,0,0,0)
            for i,name in enumerate(names)}
    lines = [f'{offset+i} {name} 0-3 {i%4}' for i,name in enumerate(names)]
    return irqs,lines
irqs,lines = fixture(37)
expected = p(lines,irqs,range(4))
assert expected['rxdesc_15'] == dict(configured=[0,1,2,3],effective=[3])
other,changed = fixture(101)
assert p(changed,other,range(4)) == expected
assert p([lines[0].replace('0-3 0','0,1,2,3 0'),*lines[1:]],irqs,range(4)) == expected
for bad in (lines[:-1], lines+[lines[0]], [lines[0].replace('37 ','99 '),*lines[1:]],
            [lines[0].replace('0-3 0','1-3 0'),*lines[1:]],
            [lines[0].replace('0-3 0','0-4 0'),*lines[1:]],
            [lines[0].replace('0-3 0','0,0,1-3 0'),*lines[1:]]):
    try: p(bad,irqs,range(4))
    except ValueError: pass
    else: raise AssertionError('invalid EDMA affinity accepted')
print('EDMA_AFFINITY_PASS 16 named IRQs; numbering-independent identity; 6 negative cases')

import copy
boot='bf76e34f-beec-40e2-92ab-ba8e2afd5817'
mapping={name:37+i for i,name in enumerate(names)}
orig=[f'EDMA_TX_ORIGINAL ring={i} irq={mapping[f"txcmpl_{i}"]} configured=0-3 effective=0' for i in range(4,16)]
changed=[i for i in range(4,16) if i%4]
applied=[f'EDMA_TX_APPLIED ring={i} irq={mapping[f"txcmpl_{i}"]} cpu={i%4}' for i in changed]
restore=[f'EDMA_TX_RESTORE ring={i} irq={mapping[f"txcmpl_{i}"]} configured=0-3 effective=0' for i in reversed(changed)]
trace=orig+applied+[f'EDMA_TX_READY boot={boot} seconds=335']+restore+['EDMA_TX_END rc=0']
plan=m.edma_tx_profile('\n'.join(trace),boot,mapping)
assert len(plan)==9
for bad in (trace[:-1],trace[:1]+trace[:1]+trace[2:],trace[:12]+trace[12:13]+trace[12:-1],
            [x.replace(boot,'bad-boot') for x in trace],
            [x.replace('cpu=1','cpu=2') for x in trace]):
    try: m.edma_tx_profile('\n'.join(bad),boot,mapping)
    except ValueError: pass
    else: raise AssertionError('unattested EDMA TX profile')
original = {name:dict(configured=[0,1,2,3],effective=[0]) for name in names}
for i in range(4): original[f'rxdesc_{12+i}']=dict(configured=[i],effective=[i])
phase=dict(directions={'uplink':{'mbps':100}},latency={k:{'rtt_ms':None} for k in ('v4','v6')})
a=dict(boot=boot,image_sha256='image',edma_tx_profile=None,identity={
    'diagnostic_profiles':['irq-profile.txt','load-series.txt'],
    **{f'edma_affinity_{mode}':original for mode in m.load.MODES}},
    phases=dict.fromkeys(m.load.MODES,phase))
b=copy.deepcopy(a)
b['edma_tx_profile']=plan
b['identity']['diagnostic_profiles'].insert(0,'edma-tx-profile.txt')
for mode in m.load.MODES:
    b['identity'][f'edma_affinity_{mode}']=m.edma_tx_expected(original,plan)
assert m.compare(a,b,compare_edma_tx=True)['matched_except_edma_tx']
for field in ('boot','image_sha256','edma_tx_profile'):
    bad=copy.deepcopy(b);bad[field]=None
    try: m.compare(a,bad,compare_edma_tx=True)
    except ValueError: pass
    else: raise AssertionError('uncontrolled EDMA experiment')
bad=copy.deepcopy(b)
bad['identity']['edma_affinity_downlink']['rxdesc_12']['effective']=[1]
try: m.compare(a,bad,compare_edma_tx=True)
except ValueError: pass
else: raise AssertionError('uncontrolled RX placement accepted')
print('EDMA_TX_PROFILE_PASS exact nine changes, restoration, isolation negative cases')
