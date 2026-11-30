#!/usr/bin/env python3
import runpy
from pathlib import Path

m = runpy.run_path(str(Path(__file__).with_name('perf-hotspots.py')))
parse, counts = m['parse'], m['record_counts']
boot = '12345678-1234-1234-1234-123456789abc'
profile = f'PERF_CLOCK_START mono_before_ns=9999999900 boot_ns=10000000000 mono_after_ns=10000000100\nPERF_READY boot={boot} uptime=10.00 period=5000000\nPERF_CLOCK_STOP mono_before_ns=349999999900 boot_ns=350000000000 mono_after_ns=350000000100\nPERF_STOP boot={boot} uptime=350.00\nPERF_END rc=0'
header = '# clockid: monotonic (1)\n'
symbols = 'ffffff8000000000 T _stext\nffffff8000001000 t ath12k_tx [ath12k]\n'
intervals = {'downlink':(20.00,21.00), 'uplink':(30.00,31.00)}
lines = []
for start in (20,30):
    lines += [f'[00{i%4}] K {start}.{(i+2)*5000000+1000000:09d}: 5000000 ffffff8000001000 ath12k_tx+0x0 ([ath12k])'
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
       (1,header.replace('monotonic','boottime')), (2,samples.replace(' K ',' H ',1)),
       (2,samples.replace('5000000 ffff','1000 ffff',1)), (3,'0000000000000000 T _stext\n'),
       (4,'00000000-0000-0000-0000-000000000000'),(5,{'downlink':(1,2)}),(6,241)]
for i,value in bad:
    a=args.copy();a[i]=value
    try: parse(*a)
    except ValueError: pass
    else: raise AssertionError((i,value))
unresolved=parse(profile,header,samples.replace('ath12k_tx+0x0 ([ath12k])','[unknown] ([unknown])'),symbols,boot,intervals,240)
assert unresolved['phases']['downlink']['total']['unresolved_pct']==100
print('PERF_HOTSPOTS_PASS')

# Duplicate function names may occur in multiple modules. Verify exact
# owner and start address, with unknown/invalid resolution kept visible.
alias_symbols = symbols + 'ffffff8000002000 t ath12k_tx [ath12k_wifi7]\n'
def attribute_cases(sample_text, syms=alias_symbols):
    return parse(profile,header,sample_text,syms,boot,intervals,240)['phases']['downlink']['total']
ok = attribute_cases(samples.replace('ffffff8000001000 ath12k_tx+0x0 ([ath12k])',
    'ffffff8000002010 ath12k_tx+0x10 ([ath12k_wifi7])'))
assert ok['functions'][0]['dso']=='[ath12k_wifi7]' and ok['unresolved_pct']==0
for old,new,reason in (
    ('ath12k_tx+0x0 ([ath12k])','ath12k_tx ([ath12k])','missing_symbol_offset'),
    ('ath12k_tx+0x0 ([ath12k])','ath12k_tx+0x4 ([ath12k])','symbol_address_mismatch'),
    ('ath12k_tx+0x0 ([ath12k])','ath12k_tx+0x0 ([ath12k_wifi7])','symbol_address_mismatch'),
    ('ath12k_tx+0x0 ([ath12k])','ath12k_tx+0x0 ([qcom_ppe])','unknown_symbol_or_dso'),
    ('ath12k_tx+0x0 ([ath12k])','ath12k_tx+0x0 ([kernel.kallsyms])','unknown_symbol_or_dso')):
    x=attribute_cases(samples.replace(old,new))
    assert x['unresolved_pct']==100 and x['unresolved_reasons']=={reason:120} and x['functions']==[]
kernel=attribute_cases(samples.replace('ffffff8000001000 ath12k_tx+0x0 ([ath12k])',
    'ffffff8000000008 _stext+0x8 ([kernel.kallsyms])'))
assert kernel['functions'][0]['symbol']=='_stext'
print('PERF_SYMBOL_ADDRESS_PASS exact address/DSO and unresolved accounting')

# Monotonic time can be offset by previous suspend. Shift all sampled times
# by 2s and provide a clock pair with a known nonzero offset.
shifted = profile.replace('mono_before_ns=9999999900', 'mono_before_ns=7999999900').replace(
    'mono_after_ns=10000000100', 'mono_after_ns=8000000100').replace(
    'mono_before_ns=349999999900', 'mono_before_ns=347999999900').replace(
    'mono_after_ns=350000000100', 'mono_after_ns=348000000100')
shifted_samples = samples.replace(' K 20.', ' K 18.').replace(' K 30.', ' K 28.')
r = parse(shifted,header,shifted_samples,symbols,boot,intervals,240)
assert r['boottime_offset_ns']==[1999999900,2000000100]
assert r['phases']['downlink']['total']['samples']==120
for invalid in (shifted.replace('mono_after_ns=8000000100','mono_after_ns=8002000100'),
                shifted.replace('mono_before_ns=347999999900','mono_before_ns=346999999900').replace(
                    'mono_after_ns=348000000100','mono_after_ns=347000000100'),
                shifted.replace('PERF_CLOCK_START','PERF_CLOCK_STOP')):
    try: parse(invalid,header,shifted_samples,symbols,boot,intervals,240)
    except ValueError: pass
    else: raise AssertionError('invalid clock witness accepted')
print('PERF_CLOCK_WITNESS_PASS')

# Actual Cortex-A53 perf overflow records can land in user mode, despite
# the hardware event having exclude_user=1. Account for all records but
# exclude these IPs from kernel function attribution.
mixed = samples.replace(' K ', ' U ',1)
report = parse(profile,header,mixed,symbols,boot,intervals,240)
assert report['user_ip_samples']==1
assert report['phases']['downlink']['user_ip_samples']==1
assert report['phases']['downlink']['total']['samples']==119
events = '\n'.join(' '.join([x[0],x[1],x[2],x[3],'cycles:k:',x[4]])
                    for x in (line.split() for line in mixed.splitlines()))
m['verify_stream'](events,mixed)
for bad in (events.replace('cycles:k:', 'dummy:u:',1),events.replace(' K ',' U ',1),
            events.replace('5000000','6000000',1),events+'\n'+events.splitlines()[0]):
    try:m['verify_stream'](bad,mixed)
    except ValueError:pass
    else:raise AssertionError('unmatched event stream accepted')
print('PERF_EVENT_IDENTITY_PASS user IP samples isolated and exact event stream checked')
