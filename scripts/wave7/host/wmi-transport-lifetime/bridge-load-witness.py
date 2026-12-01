#!/usr/bin/env python3
"""Scoped bridge-flow admission and conservative shortcut witnesses."""
import argparse
from copy import deepcopy
import ipaddress
import json
from pathlib import Path
import re
import runpy

here = Path(__file__).parent
load = runpy.run_path(str(here / 'load-result.py'))
plans = load['flow_plans']()
directions = {'wired': 'downlink', 'wifi': 'uplink'}
source = '192.168.76.2'
server_port = 52231


def require(ok, message):
    if not ok:
        raise ValueError(message)


def validate(table, peer, plan):
    require(re.fullmatch(r'wave7_bridge_[0-9a-f]{12}', table), 'invalid private table')
    address = ipaddress.IPv4Address(peer)
    require(str(address) == peer and address in ipaddress.IPv4Network('192.168.76.0/24')
            and peer not in ('192.168.76.0', '192.168.76.1', source,
                             '192.168.76.250', '192.168.76.255'), 'invalid lab client address')
    require(plan in plans, 'unknown flow plan')


def rules(table, peer, plan, accelerated):
    validate(table, peer, plan)
    ports = sorted({port for phase in load['flow_ports'](plans[plan]).values()
                    for stream in phase.values() for port in stream})
    port_set = '{ ' + ', '.join(map(str, ports)) + ' }'
    # Both treatments create the same flowtable and conntrack expressions.
    # Only admission of established, exact benchmark tuples differs.
    admit = ' flow add @f' if accelerated else ''
    return f'''table bridge {table} {{
    counter slow_wired {{}}
    counter slow_wifi {{}}
    counter established_wired {{}}
    counter established_wifi {{}}
    flowtable f {{ hook ingress priority 0; devices = {{ lan, ap-mld0 }}; counter; }}
    chain forward {{
        type filter hook forward priority 0; policy accept;
        iifname "lan" oifname "ap-mld0" ip saddr {source} ip daddr {peer} tcp sport {port_set} tcp dport {server_port} jump wired
        iifname "ap-mld0" oifname "lan" ip saddr {peer} ip daddr {source} tcp sport {server_port} tcp dport {port_set} jump wifi
    }}
    chain wired {{
        counter name slow_wired
        ct state established counter name established_wired{admit}
    }}
    chain wifi {{
        counter name slow_wifi
        ct state established counter name established_wifi{admit}
    }}
}}
'''


def expected_rules(peer, plan, accelerated):
    ports = sorted({port for phase in load['flow_ports'](plans[plan]).values()
                    for stream in phase.values() for port in stream})

    def match(left, right, op='=='):
        return {'match':dict(op=op, left=left, right=right)}

    def meta(key, value):
        return match({'meta':{'key':key}},value)

    def packet(proto, field, value):
        return match({'payload':{'protocol':proto,'field':field}},value)

    return {
        'forward': [
            [meta('iifname','lan'),meta('oifname','ap-mld0'),
             packet('ip','saddr',source),packet('ip','daddr',peer),
             packet('tcp','sport',{'set':ports}),packet('tcp','dport',server_port),{'jump':{'target':'wired'}}],
            [meta('iifname','ap-mld0'),meta('oifname','lan'),
             packet('ip','saddr',peer),packet('ip','daddr',source),
             packet('tcp','sport',server_port),packet('tcp','dport',{'set':ports}),{'jump':{'target':'wifi'}}]
        ],
        **{port: [[{'counter':f'slow_{port}'}],
                   [match({'ct':{'key':'state'}},'established','in'),{'counter':f'established_{port}'}]
                   + ([{'flow':{'op':'add','flowtable':'@f'}}] if accelerated else [])]
           for port in directions}}


def snapshot(data, table, peer, plan, accelerated):
    require(isinstance(data, dict) and set(data) == {'nftables'}, 'invalid nft snapshot')
    rows = deepcopy(data['nftables'])
    counters, tables, flowtables = {}, [], []
    chains, expressions = {}, {}
    for row in rows:
        require(isinstance(row, dict) and len(row) == 1, 'invalid nft object')
        kind, obj = next(iter(row.items()))
        if kind == 'metainfo':
            continue
        require(obj.get('family') == 'bridge', 'unexpected family')
        if kind == 'table':
            require(obj['name'] == table, 'unexpected table')
            tables.append(obj['name'])
        else:
            require(obj.get('table') == table, 'foreign table object')
        if kind == 'flowtable':
            flowtables.append(obj['name'])
            require(obj['name'] == 'f' and set(obj['dev']) == {'lan', 'ap-mld0'}
                    and obj['hook'] == 'ingress' and obj['prio'] == 0
                    and not obj.get('flags'), 'unexpected flowtable device, hook or flags')
        elif kind == 'counter':
            name = obj['name']
            require(name not in counters, 'duplicate counter')
            counter = {key: obj.pop(key) for key in ('packets', 'bytes')}
            require(all(type(v) is int and v >= 0 for v in counter.values()), 'invalid counter value')
            counters[name] = counter
        elif kind == 'chain':
            name = obj['name']
            require(name not in chains, 'duplicate chain')
            chains[name] = {k:v for k,v in obj.items() if k not in ('family','table','name','handle')}
        elif kind == 'rule':
            expressions.setdefault(obj['chain'],[]).append(obj['expr'])
        else:
            require(kind == 'table', f'unexpected nft object: {kind}')
    require(tables == [table] and flowtables == ['f'], 'missing or duplicated table/flowtable')
    require(chains == {'forward':dict(type='filter',hook='forward',prio=0,policy='accept'),
                       'wired':{},'wifi':{}}, 'unexpected chain inventory or policy')
    require(expressions == expected_rules(peer,plan,accelerated), 'unexpected bridge admission expressions')
    require(set(counters) == {f'{kind}_{port}' for kind in ('slow', 'established') for port in directions},
            'counter inventory changed')
    return rows, counters


def witness(before, after, traffic, table, peer, plan, accelerated):
    validate(table, peer, plan)
    first, a = snapshot(before, table, peer, plan, accelerated)
    last, b = snapshot(after, table, peer, plan, accelerated)
    require(first == last, 'ruleset changed during load')
    require(all(v == 0 for row in a.values() for v in row.values()), 'counters not fresh')
    require(traffic['source'] == peer and traffic['flow_plan'] == plan, 'wrong benchmark endpoint or flow plan')
    require(set(traffic['cases']) == set(load['MODES']), 'incomplete load directions')
    payload = dict.fromkeys(directions.values(), 0)
    expected = load['flow_ports'](plans[plan])
    for phase, ports in expected.items():
        for direction, source_ports in ports.items():
            row = traffic['cases'][phase][direction]
            require(row['source_ports'] == source_ports, 'wrong benchmark TCP ports')
            require(type(row['receiver_bytes']) is int and row['receiver_bytes'] > 0, 'missing delivered payload')
            payload[direction] += row['receiver_bytes']
    result = {}
    for port, direction in directions.items():
        slow, established = b[f'slow_{port}'], b[f'established_{port}']
        require(0 < established['packets'] <= slow['packets'] and
                0 < established['bytes'] <= slow['bytes'], 'missing established traffic witness')
        delivered = payload[direction]
        # An ordinary bridge forward counter includes at least the TCP payload.
        # Overhead, retransmissions and omitted iperf seconds only increase it.
        # A deficit is therefore a conservative lower bound on bypassed payload.
        lower_bound = max(0, delivered - slow['bytes'])
        require(accelerated or lower_bound == 0, 'ordinary path did not account for delivered bytes')
        result[direction] = dict(delivered_payload_bytes=delivered, slow=slow, established=established,
                                 slow_bytes_per_payload_byte=slow['bytes']/delivered,
                                 bypassed_payload_lower_bound_bytes=lower_bound,
                                 bypassed_payload_lower_bound_fraction=lower_bound/delivered)
    return dict(mode='accelerated' if accelerated else 'baseline', peer=peer, flow_plan=plan,
                directions=result, bidirectional_shortcut_proven=accelerated and all(
                    v['bypassed_payload_lower_bound_bytes'] > 0 for v in result.values()))


def phase_witness(directory, before, after, traffic, table, peer, plan, accelerated):
    first, previous = snapshot(before,table,peer,plan,accelerated)
    result = {}
    for phase in load['MODES']:
        snapshots = [json.loads((directory/f'{phase}-{side}.json').read_text())
                     for side in ('before','after')]
        pairs = []
        for data in snapshots:
            ruleset, current = snapshot(data,table,peer,plan,accelerated)
            require(ruleset == first, 'phase ruleset changed')
            require(all(current[k][f] >= previous[k][f] for k in current for f in current[k]),
                    'non-monotonic phase counters')
            pairs.append(current)
            previous = current
        a,b = pairs
        rows = {}
        for port,direction in directions.items():
            if direction not in traffic['cases'][phase]:
                continue
            delivered = traffic['cases'][phase][direction]['receiver_bytes']
            require(b[f'established_{port}']['packets'] > a[f'established_{port}']['packets'],
                    'phase lacks established tuple witness')
            delta = b[f'slow_{port}']['bytes'] - a[f'slow_{port}']['bytes']
            deficit = max(0,delivered-delta)
            require(accelerated or deficit == 0, 'baseline phase misses payload')
            rows[direction] = dict(delivered_payload_bytes=delivered, slow_bytes=delta,
                                   bypassed_payload_lower_bound_bytes=deficit,
                                   bypassed_payload_lower_bound_fraction=deficit/delivered)
        result[phase] = rows
    _, last = snapshot(after,table,peer,plan,accelerated)
    require(all(last[k][f] >= previous[k][f] for k in last for f in last[k]), 'final counter regression')
    return result


def summarize(cases):
    require(len(cases) == 3, 'expected A/B/A')
    compare = runpy.run_path(str(here / 'compare-load.py'))['compare']
    loads = [c[0] for c in cases]
    witnesses = [c[1] for c in cases]
    require([w['mode'] for w in witnesses] == ['baseline', 'accelerated', 'baseline'], 'wrong treatment order')
    require(len({r['boot'] for r in loads}) == 1 and len({r['image_sha256'] for r in loads}) == 1,
            'AP boot/image changed')
    require(all(r['identity']['iperf_source'] == w['peer'] and
                r['identity']['flow_plan'] == w['flow_plan'] for r,w in cases), 'load/witness identity mismatch')
    ab, a2b, drift = (compare(loads[a], loads[b]) for a,b in ((0,1),(2,1),(0,2)))
    require(all(r['matched'] for r in (ab,a2b,drift)), 'unmatched load')
    return dict(boot=loads[0]['boot'], image_sha256=loads[0]['image_sha256'],
                all_measured_directions_proven=all(
                    v['bypassed_payload_lower_bound_bytes'] > 0
                    for phase in witnesses[1]['phases'].values() for v in phase.values()),
                bidirectional_shortcut_proven=witnesses[1]['bidirectional_shortcut_proven'],
                witnesses=witnesses, ab=ab, a2b=a2b, drift=drift)


def selftest():
    table, peer, plan = 'wave7_bridge_0123456789ab', '192.168.76.145', 'a'
    a, b = rules(table,peer,plan,False), rules(table,peer,plan,True)
    assert b.replace(' flow add @f','') == a and b.count(' flow add @f') == 2
    assert 'tcp sport { 22000, 22001, 22002, 22003,' in b and '192.168.76.145' in b
    for bad in ('192.168.76.1', '192.168.76.2', '192.168.76.250', '10.0.0.2', '192.168.76.255'):
        try: rules(table,bad,plan,True)
        except ValueError: pass
        else: raise AssertionError('unsafe endpoint accepted')
    def snap(count, accelerated=False):
        mode = 'accelerated' if accelerated else 'baseline'
        data = json.loads((here/'fixtures/bridge-load'/f'{mode}.json').read_text())
        for row in data['nftables']:
            if 'counter' in row:
                row['counter'].update(bytes=count,packets=count//10)
        return data
    traffic=dict(source=peer,flow_plan=plan,cases={phase:{d:dict(source_ports=ports,receiver_bytes=100)
        for d,ports in flows.items()} for phase,flows in load['flow_ports'](plans[plan]).items()})
    assert not witness(snap(0),snap(210),traffic,table,peer,plan,False)['bidirectional_shortcut_proven']
    assert witness(snap(0,True),snap(20,True),traffic,table,peer,plan,True)['bidirectional_shortcut_proven']
    for before,after,acc in ((snap(10),snap(210),False),(snap(0),snap(20),False),(snap(0,True),snap(0,True),True)):
        try: witness(before,after,traffic,table,peer,plan,acc)
        except ValueError: pass
        else: raise AssertionError('invalid counter evidence accepted')
    changed=snap(20,True)
    next(row['flowtable'] for row in changed['nftables'] if 'flowtable' in row)['dev']=['lan','lan1']
    try: witness(snap(0,True),changed,traffic,table,peer,plan,True)
    except ValueError: pass
    else: raise AssertionError('changed flowtable accepted')
    for wrong in (snap(0), snap(0,True)):
        try: snapshot(wrong,table,peer,'b',False)
        except ValueError: pass
        else: raise AssertionError('wrong plan accepted')
    import tempfile
    with tempfile.TemporaryDirectory() as work:
        directory=Path(work)
        for i,phase in enumerate(load['MODES']):
            for side,value in (('before',20*i),('after',20*(i+1))):
                (directory/f'{phase}-{side}.json').write_text(json.dumps(snap(value,True)))
        report=phase_witness(directory,snap(0,True),snap(60,True),traffic,table,peer,plan,True)
        assert all(v['bypassed_payload_lower_bound_bytes']==80 for rows in report.values() for v in rows.values())
        (directory/'downlink-after.json').write_text(json.dumps(snap(0,True)))
        try: phase_witness(directory,snap(0,True),snap(60,True),traffic,table,peer,plan,True)
        except ValueError: pass
        else: raise AssertionError('counter regression accepted')
    print('BRIDGE_LOAD_WITNESS_SELFTEST_PASS')


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    sub=parser.add_subparsers(dest='action',required=True)
    for name in ('rules','witness'):
        p=sub.add_parser(name)
        p.add_argument('table')
        p.add_argument('peer')
        p.add_argument('plan')
        p.add_argument('mode',choices=('baseline','accelerated'))
        if name=='witness':
            p.add_argument('before',type=Path)
            p.add_argument('after',type=Path)
            p.add_argument('traffic',type=Path)
            p.add_argument('--phase-dir',type=Path,required=True)
    p=sub.add_parser('summarize')
    p.add_argument('case',type=Path,nargs=3)
    sub.add_parser('selftest')
    args=parser.parse_args()
    if args.action=='selftest':
        selftest()
    elif args.action=='rules':
        print(rules(args.table,args.peer,args.plan,args.mode=='accelerated'),end='')
    elif args.action=='witness':
        before,after,traffic = (json.loads(p.read_text()) for p in (args.before,args.after,args.traffic))
        config = (args.table,args.peer,args.plan,args.mode=='accelerated')
        result = witness(before,after,traffic,*config)
        result['phases'] = phase_witness(args.phase_dir,before,after,traffic,*config)
        print(json.dumps(result,indent=2))
    else:
        print(json.dumps(summarize([(json.loads((p/'load.json').read_text()),
                                    json.loads((p/'witness.json').read_text())) for p in args.case]),indent=2))


if __name__=='__main__':
    main()
