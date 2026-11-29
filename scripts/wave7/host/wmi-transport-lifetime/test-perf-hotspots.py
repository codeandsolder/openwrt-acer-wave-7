#!/usr/bin/env python3
import runpy
from pathlib import Path

m = runpy.run_path(str(Path(__file__).with_name('perf-hotspots.py')))
parse, counts = m['parse'], m['record_counts']
boot = '12345678-1234-1234-1234-123456789abc'
profile = f'PERF_READY boot={boot} uptime=10.00 period=5000000\nPERF_STOP boot={boot} uptime=350.00\nPERF_END rc=0'
header = '# clockid: boottime (7)\n'
symbols = 'ffffff8000000000 T _stext\nffffff8000001000 t ath12k_tx [ath12k]\n'
intervals = {'downlink':(20.00,21.00), 'uplink':(30.00,31.00)}
lines = []
for start in (20,30):
    lines += [f'[00{i%4}] K {start}.{(i+2)*5000000:09d}: 5000000 ffffff8000001000 ath12k_tx ([ath12k])'
              for i in range(120)]
samples = '\n'.join(lines)
args = [profile,header,samples,symbols,boot,intervals,240]
report = parse(*args)
for mode in intervals:
    assert report['phases'][mode]['total']['samples']==120
    assert report['phases'][mode]['total']['unresolved_pct']==0
    assert report['phases'][mode]['total']['functions'][0]['symbol']=='ath12k_tx'
assert counts(['123 [0x38]: PERF_RECORD_SAMPLE']*240)==240
for record in ('LOST','LOST_SAMPLES','THROTTLE','UNTHROTTLE'):
    try: counts(['123 [0x38]: PERF_RECORD_SAMPLE','123 [0x38]: PERF_RECORD_'+record])
    except ValueError: pass
    else: raise AssertionError(record)
bad = [(0,profile.replace('rc=0','rc=1')), (0,profile.replace('350.00','250.00')),
       (1,header.replace('boottime','monotonic')), (2,samples.replace(' K ',' U ',1)),
       (2,samples.replace('5000000 ffff','1000 ffff',1)), (3,'0000000000000000 T _stext\n'),
       (4,'00000000-0000-0000-0000-000000000000'),(5,{'downlink':(1,2)}),(6,241)]
for i,value in bad:
    a=args.copy();a[i]=value
    try: parse(*a)
    except ValueError: pass
    else: raise AssertionError((i,value))
unresolved=parse(profile,header,samples.replace('ath12k_tx ([ath12k])','[unknown] ([unknown])'),symbols,boot,intervals,240)
assert unresolved['phases']['downlink']['total']['unresolved_pct']==100
print('PERF_HOTSPOTS_PASS')
