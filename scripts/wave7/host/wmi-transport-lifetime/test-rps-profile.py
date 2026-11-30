#!/usr/bin/env python3
"""Exercise all masks, wrap-safe softnet counters and exact queue identities."""
import copy
import importlib.util
from pathlib import Path
spec = importlib.util.spec_from_file_location('rps', Path(__file__).with_name('rps-profile.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

def reject(fn, *args):
    try:
        fn(*args)
    except ValueError:
        return
    raise AssertionError('malformed telemetry accepted')

def rows(counters, backlog=0):
    out=[]
    for cpu in range(4):
        v=[0]*15
        for field,index in m.COUNTERS.items():
            v[index]=counters[cpu][field]
        v[11]=backlog
        v[12]=cpu
        v[13]=backlog
        out.append(' '.join(f'{x:08x}' for x in v))
    return out

cases=0
for mask in range(16):
    for flows in (0, 256, 4096):
        lines=['sock_flow_entries 4096',f'ap-mld0 13 rx-0 {mask:x} {flows}',
               'eth0 2 rx-0 0000000f 0','eth0 2 rx-1 0 0','lo 1 rx-0 0 0']
        state=m.parse_state(lines)
        assert state['devices']['ap-mld0']['queues']['0']==dict(mask=mask, flows=flows)
        zero={c:dict.fromkeys(m.COUNTERS,0) for c in range(4)}
        for base in (0, 0xfffffff0, 0xffffffff):
            before=copy.deepcopy(zero)
            after=copy.deepcopy(zero)
            for cpu in range(4):
                for i,k in enumerate(m.COUNTERS):
                    before[cpu][k]=base
                    after[cpu][k]=(base+cpu+i+1)&0xffffffff
            a=m.snapshot({'RPS':lines,'SOFTNET':rows(before,1)})
            b=m.snapshot({'RPS':lines,'SOFTNET':rows(after,4)})
            delta=m.delta(a,b)
            for cpu in range(4):
                assert delta['cpus'][cpu]['counters']=={k:cpu+i+1 for i,k in enumerate(m.COUNTERS)}
                assert delta['cpus'][cpu]['queues_before']['backlog']==1
                assert delta['cpus'][cpu]['queues_after']['backlog']==4
            assert 'ifindex' not in delta['identity']['devices']['ap-mld0']
            bad=copy.deepcopy(b)
            bad['state']['devices']['ap-mld0']['queues']['0']['mask'] ^= 1
            reject(m.delta,a,bad)
            cases+=1
for bad in (lines[1:],lines[:-4],lines+[lines[-1]],lines+['other 2 rx-0 0 0'],
            lines+['eth0 9 rx-2 0 0'],lines+['eth0 2 rx-3 10 0'],
            lines+['eth0 2 rx-3 0 4294967296']):
    reject(m.parse_state,bad)
soft=rows(zero)
reject(m.parse_softnet,soft[:-1])
reject(m.parse_softnet,soft+[soft[0]])
reject(m.parse_softnet,[soft[0].rsplit(' ',1)[0],*soft[1:]])
reject(m.snapshot,{'RPS':lines})
assert m.snapshot({}) is None
print(f'RPS_TELEMETRY_PASS cases={cases} plus negative cases')
