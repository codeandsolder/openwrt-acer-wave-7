#!/usr/bin/env python3
import copy
from pathlib import Path
import runpy

root=Path(__file__).parent
a=runpy.run_path(str(root/'aql-limit-profile.py'))
compare=runpy.run_path(str(root/'compare-load.py'))['compare']
boot='12345678-1234-1234-1234-123456789abc'
policy='\n'.join(['AQL_POLICY_BEGIN','1','24000','AC AQL limit low AQL limit high',
                  'VO 5000 12000','VI 5000 12000','BE 5000 12000','BK 5000 12000',
                  'BC/MC 50000','AQL_POLICY_END'])
old=a['series']['aql_policy'](iter(policy.splitlines()))
new=a['expected_policy'](old,18000)
intervals={'uplink':(30,48),'downlink':(50,68),'bidirectional':(70,88)}
text=f'AQL_LIMIT_ORIGINAL\n{policy}\nAQL_LIMIT_READY boot={boot} uptime=10.00 high=18000 seconds=335\nAQL_LIMIT_STOP boot={boot} uptime=345.00\nAQL_LIMIT_RESTORE\n{policy}\nAQL_LIMIT_END rc=0'
treatment=a['parse'](text,boot,intervals,new)
assert treatment==dict(original=old,requested_high_us=18000)
def reject(f):
    try:f()
    except ValueError:return
    raise AssertionError('invalid AQL limit accepted')
for high in (0,5000,12000,24001):
    reject(lambda:a['expected_policy'](old,high))
for bad in (text.replace('high=18000','high=24001'),text.replace('high=18000','high=12000'),
            text.replace('uptime=345.00','uptime=344.00').replace('uptime=344.00','uptime=343.00'),
            text.replace('AQL_LIMIT_RESTORE','AQL_LIMIT_RESTORE_FAILED'),
            text.replace('BE 5000 12000','BE 5000 18000',1),
            text.replace('AQL_LIMIT_END rc=0','AQL_LIMIT_END rc=1'),
            text.replace('boot='+boot,'boot='+'0'*36,1)):
    reject(lambda:a['parse'](bad,boot,intervals,new))
reject(lambda:a['parse'](text,boot,intervals,old))
reject(lambda:a['parse'](text,boot,{'downlink':(1,2)},new))
phases={mode:dict(directions={mode:dict(mbps=100)},latency={f:dict(rtt_ms=None) for f in ('v4','v6')}) for mode in intervals}
base=dict(boot=boot,image_sha256='image',identity=dict(aql_policy=old,diagnostic_profiles=['irq-profile.txt','load-series.txt']),phases=phases)
candidate=copy.deepcopy(base)
candidate['identity'].update(aql_policy=new,aql_limit_profile=treatment,
                             diagnostic_profiles=['aql-limit-profile.txt','irq-profile.txt','load-series.txt'])
assert compare(base,candidate,compare_aql_limit=True)['matched_except_aql_limit']
reject(lambda:compare(base,candidate))
for key,value in (('boot','other'),('image_sha256','other')):
    bad=copy.deepcopy(candidate);bad[key]=value
    reject(lambda:compare(base,bad,compare_aql_limit=True))
for key,value in (('aql_policy',old),('aql_limit_profile',dict(original=new,requested_high_us=18000)),('flow_plan','b')):
    bad=copy.deepcopy(candidate);bad['identity'][key]=value
    reject(lambda:compare(base,bad,compare_aql_limit=True))
print('AQL_LIMIT_PROFILE_PASS exact treatment, restoration, same-boot contrast and negative cases')
