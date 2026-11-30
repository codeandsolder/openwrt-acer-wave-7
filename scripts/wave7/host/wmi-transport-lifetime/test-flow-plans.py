#!/usr/bin/env python3
"""Exercise fixed TCP tuple qualification against independent iperf reports."""
import copy
import importlib.util
import json
from pathlib import Path

spec = importlib.util.spec_from_file_location('load', Path(__file__).with_name('load-result.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

def reports(mode, base, streams=4):
    bidir = mode == 'bidirectional'
    count = streams * (1 + bidir)
    params = dict(protocol='TCP', num_streams=streams, duration=15, omit=2,
                  reverse=int(mode == 'uplink'), bidir=int(bidir))
    client = dict(start=dict(test_start=params, connected=[]), end=dict(streams=[]))
    server = dict(start=dict(test_start=params, connected=[]), end=dict(streams=[]))
    for i in range(count):
        uplink = mode == 'uplink' or (bidir and i >= streams)
        port = base + i
        for report, local, remote, sport, dport, sender in (
            (client, '192.168.76.2', '192.168.76.145', port, 52231, not uplink),
            (server, '192.168.76.145', '192.168.76.2', 52231, port, uplink),
        ):
            socket = i + (4 if report is client else 20)
            report['start']['connected'].append(dict(socket=socket, local_host=local,
                remote_host=remote, local_port=sport, remote_port=dport))
            stat = dict(socket=socket, bytes=15000000, sender=sender, retransmits=0)
            report['end']['streams'].append(dict(sender=stat, receiver=dict(stat)))
    summary = dict(bytes=15000000*streams, seconds=15, bits_per_second=8000000*streams, retransmits=0)
    for report in (client, server):
        for suffix in ('', '_bidir_reverse') if bidir else ('',):
            for name in ('sum_sent', 'sum_received'):
                report['end'][name+suffix] = summary
    return client, server

def qualify(c, s, mode, base, streams):
    return m.iperf(json.dumps(c), json.dumps(s), mode, '192.168.76.145', flow_base=base, streams=streams)

valid = rejected = 0
for name, plan in m.flow_plans().items():
    streams=plan["streams"]
    for mode, port in plan["ports"].items():
        c,s = reports(mode,port,streams)
        result = qualify(c,s,mode,port,streams)
        assert sorted(p for entry in result.values() for p in entry['source_ports']) == list(range(port,port+(2*streams if mode=='bidirectional' else streams)))
        valid += 1
        assert {k:v['source_ports'] for k,v in result.items()}==m.flow_ports(plan)[mode]
        try: qualify(c,s,mode,port,streams+1)
        except ValueError: rejected += 1
        else: raise AssertionError('accepted wrong stream count')
        for mutated in (
            lambda c,s: c['start']['connected'][0].update(local_port=port+2*streams+1),
            lambda c,s: (c['start']['connected'][0].update(local_port=port+2*streams+1),
                         s['start']['connected'][0].update(remote_port=port+2*streams+1)),
            lambda c,s: c['start']['connected'][1].update(local_port=port),
        ):
            x,y = copy.deepcopy(c),copy.deepcopy(s)
            mutated(x,y)
            try: qualify(x,y,mode,port,streams)
            except ValueError: rejected += 1
            else: raise AssertionError('accepted wrong TCP ports')
        try: qualify(c,s,mode,port+1,streams)
        except ValueError: rejected += 1
        else: raise AssertionError('accepted wrong requested flow plan')
        if mode == 'bidirectional':
            # Direction swapping preserves the port set, but not the flow plan.
            for r in (c,s):
                for stream in r['end']['streams']:
                    stream['sender']['sender'] = not stream['sender']['sender']
            try: qualify(c,s,mode,port,streams)
            except ValueError: rejected += 1
            else: raise AssertionError('accepted reversed bidirectional port assignment')
print(f'FLOW_PLANS_PASS valid={valid} rejected={rejected}')

for bad in (
    {"a":{"streams":0,"ports":dict(uplink=22000,downlink=22016,bidirectional=22032)}},
    {"a":{"streams":32,"ports":dict(uplink=22000,downlink=22016,bidirectional=22032)}},
    {"a":{"streams":8,"ports":dict(uplink=22000,downlink=22016,bidirectional=65530)}},
    {"a":{"streams":True,"ports":dict(uplink=22000,downlink=22016,bidirectional=22032)}},
    {"a":{"streams":8,"ports":dict(uplink=22000,downlink=22016)}},
):
    try:m.validate_flow_plans(bad)
    except ValueError:pass
    else:raise AssertionError('invalid flow plan accepted')
assert m.flow_plans()['c']['streams']==8
print('FLOW_PLAN_REGISTRY_PASS exact count, bounds, modes and disjoint ports')
