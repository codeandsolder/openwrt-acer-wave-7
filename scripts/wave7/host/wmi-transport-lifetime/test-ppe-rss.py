#!/usr/bin/env python3
"""Readback completeness, monotonic descriptor accounting and matching gates."""
import copy
import importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location('compare', Path(__file__).with_name('compare-load.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
ppe = m.load.ppe_rss


def rows(seed, counts):
    for v, mix in ((4, [19,11,19,11,19]), (6, [19,11]*5+[19])):
        yield f'v{v}_mask 0 00000fff'
        yield f'v{v}_seed 0 {seed}'
        for i, n in enumerate(mix):
            yield f'v{v}_mix {i} {n:08x}'
        for i, n in enumerate((0x205,0x264,0x227,0x245,0x201)):
            yield f'v{v}_fin {i} {n:08x}'
    for i in range(256):
        yield f'hash {i} {8*(i%4):08x}'
    for q in range(0,32,4):
        yield f'queue {q} {(12+q//8)*0x01010101:08x}'
    for ring, (descriptors,reaps) in enumerate(counts,12):
        yield f'rxdesc {ring} {descriptors} {reaps}'


def rejects(fn):
    try:
        fn()
    except ValueError:
        return
    raise AssertionError('invalid RSS witness accepted')


seed = '106fa778'
raw = list(rows(seed, [(100,10)]*4))
a = ppe.parse(raw)
b = ppe.parse(rows(seed, [(200,20),(200,20),(100,11),(100,10)]))
d = ppe.delta(a,b)
assert d['descriptors'] == 200 and d['effective_rings'] == 2
assert d['dominant_share'] == .5 and d['rings'][12]['descriptors_per_reap'] == 10
assert ppe.parse(reversed(raw)) == a
for i in range(len(raw)):
    rejects(lambda: ppe.parse(raw[:i]+raw[i+1:]))
    rejects(lambda: ppe.parse(raw+[raw[i]]))
for old,new in (('hash 0 00000000','hash 0 00000008'),
                ('queue 0 0c0c0c0c','queue 0 0d0c0c0c'),
                ('v6_seed 0 106fa778','v6_seed 0 106fa779'),
                ('rxdesc 12 100 10','rxdesc 12 -1 10')):
    rejects(lambda: ppe.parse([new if l==old else l for l in raw]))
rejects(lambda: ppe.delta(b,a))
rejects(lambda: ppe.delta(a,ppe.parse(rows('106fa779',[(100,10)]*4))))
phase = dict(directions={'uplink': {'mbps': 100}}, latency={k: {'rtt_ms': {'mean': 5}} for k in ('v4', 'v6')})
state = dict(sock_flow_entries=0,devices={dev: {str(i):dict(mask=0,flows=0)
                                              for i in range(4)} for dev in ('lan','switch')})
left = dict(boot='a', identity={f'rps_{mode}':state for mode in m.load.MODES},
            phases=dict.fromkeys(m.load.MODES,phase))
right = copy.deepcopy(left)
right['boot']='b'
rejects(lambda: m.compare(left,right))
report = m.compare(left,right,describe_unmatched=True)
assert not report['matched'] and report['mismatches']==['uncontrolled_ppe_rss']
assert report['ppe_rss_status']=='uncontrolled_across_boots'
right['boot']='a'
assert m.compare(left,right)['matched']
right['boot']='b'
for run in (left,right):
    run['identity']['ppe_rss_witness']=copy.deepcopy(a['identity'])
assert m.compare(left,right,require_ppe_seed=seed)['ppe_rss_status']=='same_attested_config'
rejects(lambda: m.compare(left,right,require_ppe_seed='00000000'))
right['identity']['ppe_rss_witness']['config_sha256']='bad'
rejects(lambda: m.compare(left,right))
print(f'PPE_RSS_SELFTEST_PASS registers_and_rings={len(raw)} negative_inventory={2*len(raw)}')

boot='55bb3216-17e8-4026-b4a8-41c87a74e1c1'
assert ppe.preflight([boot]+raw+[boot],boot,seed)==a['identity']
for capture,pin in (([boot]+raw+[boot],'00000000'),
                    ([boot]+raw+[boot],'not-seed'),
                    ([boot]+raw,seed),
                    (['other']+raw+[boot],seed),
                    ([boot]+raw[:-1]+[boot],seed)):
    rejects(lambda: ppe.preflight(capture,boot,pin))
print('PPE_RSS_PREFLIGHT_PASS exact boot/seed/config, five negative cases')
