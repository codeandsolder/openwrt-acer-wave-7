#!/usr/bin/env python3
"""Validate opt-in AP load samples and correlate host service with radio progress.

The counters and hardware pointers are not atomically sampled. Report their
actual read windows, not a fictional simultaneous queue conservation proof.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import re
import statistics


def helper(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


load = helper('load-ap-delta')
srng = helper('srng-pointer-delta')
tx = srng.tx
require = load.require
SAMPLES = 120
DEVICES = (tx.IPQ, tx.QCN)
PATHS = {f'/sys/kernel/debug/ath12k/{d}/device_dp_stats' for d in DEVICES}
STAMP = r'(\d+\.\d+)'


AQL_ACS = ('VO', 'VI', 'BE', 'BK', 'BC/MC', 'total')


def aql_pending(lines):
    require(len(lines) == 7 and lines[0].split() == ['AC', 'AQL', 'pending'],
            'invalid AQL pending header')
    values = {}
    for ac, line in zip(AQL_ACS, lines[1:]):
        match = re.fullmatch(r'(\S+)\s+(\d+) us', line)
        require(match and match[1] == ac and int(match[2]) <= 2147483647,
                'invalid AQL pending value')
        values[ac] = int(match[2])
    return values


def aql_policy(lines):
    require(next(lines, '') == 'AQL_POLICY_BEGIN', 'missing AQL policy')
    enabled, threshold, header = (next(lines, '') for _ in range(3))
    require(enabled in ('0', '1') and re.fullmatch(r'\d+', threshold) and
            int(threshold) <= 2147483647 and
            header.split() == ['AC', 'AQL', 'limit', 'low', 'AQL', 'limit', 'high'],
            'invalid AQL policy header')
    limits = {}
    for ac in AQL_ACS[:5]:
        parts = next(lines, '').split()
        require(len(parts) == (2 if ac == 'BC/MC' else 3) and parts[0] == ac and
                all(re.fullmatch(r'\d+', v) and int(v) <= 2147483647 for v in parts[1:]),
                'invalid AQL limits')
        values = list(map(int, parts[1:]))
        require(len(values) == 1 or values[0] <= values[1], 'inverted AQL limits')
        limits[ac] = dict(low=values[0], high=values[-1])
    require(next(lines, '') == 'AQL_POLICY_END', 'missing AQL policy end')
    return dict(enabled=int(enabled), threshold_us=int(threshold), limits_us=limits)


def doorbell_counts(lines):
    rows = [m for line in lines if (m := load.MATRIX.fullmatch(line)) and m[1] == 'tx_doorbells']
    require(len(rows) == 1, 'missing or duplicate TX doorbell matrix')
    pairs = [tuple(map(int, p.split(':'))) for p in rows[0][2].split()]
    require([i for i, _ in pairs] == list(range(4)) and
            all(0 <= v < 2**64 for _, v in pairs), 'invalid TX doorbell matrix')
    return dict(pairs)


def sample(boot, start, end, lines, schema=1, with_doorbells=False):
    sections, section = {}, None
    for line in lines:
        if line.startswith('==== '):
            section = line[5:]
            require(section not in sections, 'duplicate sample section')
            sections[section] = []
        else:
            require(section is not None, 'missing sample section')
            sections[section].append(line)
    expected = PATHS | {'CPU', 'SRNG'} | ({'AQL'} if schema == 2 else set())
    require(sections.keys() == expected, 'incomplete sample sections')
    cpu = {}
    for line in sections['CPU']:
        if m := load.CPU.fullmatch(line):
            index = int(m[1])
            fields = tuple(map(int, m[2].split()))
            require(index not in cpu and len(fields) >= 8, 'invalid CPU sample')
            cpu[index] = fields[:8]
    require(cpu and sorted(cpu) == list(range(len(cpu))), 'incomplete CPU sample')
    header = [boot, f'{start} 0']
    raw = '\n'.join(header + [line for path in sorted(PATHS)
                              for line in ['===' + path, *sections[path]]])
    _, _, rx = load.rx.parse(raw)
    logical = {d: tx.parse(raw, d)[2] for d in DEVICES}
    _, _, release, mapping, rings = srng.parse('\n'.join(header + sections['SRNG']))
    result = dict(start_s=start, end_s=end, cpu=cpu, rx=rx, tx=logical,
                  release=release, mapping=mapping, rings=rings)
    if schema == 2:
        result['aql_pending_us'] = aql_pending(sections['AQL'])
    if with_doorbells:
        result['doorbells'] = {d: doorbell_counts(sections[f'/sys/kernel/debug/ath12k/{d}/device_dp_stats'])
                               for d in DEVICES}
    return result


def parse(text, with_doorbells=False):
    lines = iter(text.splitlines())
    begin = re.fullmatch(r'LOAD_SERIES_BEGIN boot=([0-9a-f-]{36}) samples=120(?: schema=(2))?', next(lines, ''))
    require(begin and load.rx.BOOT.fullmatch(begin[1]), 'missing load series identity')
    boot = begin[1]
    schema = int(begin[2] or 1)
    policy = aql_policy(lines) if schema == 2 else None
    samples = []
    for i in range(SAMPLES):
        start = re.fullmatch(rf'LOAD_SAMPLE {i} {STAMP}', next(lines, ''))
        require(start, 'missing sample or sequence')
        body = []
        for line in lines:
            if line.startswith('LOAD_SAMPLE_END '):
                break
            body.append(line)
        else:
            raise ValueError('incomplete sample')
        end = re.fullmatch(rf'LOAD_SAMPLE_END {i} {STAMP}', line)
        require(end, 'invalid sample closing marker')
        a, b = float(start[1]), float(end[1])
        require(0 <= a <= b and b - a <= .5, 'sample read window too wide')
        if samples:
            require(.9 <= a - samples[-1]['end_s'] <= 2, 'sample discontinuity')
        samples.append(sample(boot, a, b, body, schema, with_doorbells))
        if i == 0:
            require(next(lines, '') == 'LOAD_SERIES_READY', 'missing readiness')
    if schema == 2:
        require(policy == aql_policy(lines), 'AQL policy changed during observation')
    require(next(lines, '') == f'LOAD_SERIES_END boot={boot} samples=120' and next(lines, None) is None,
            'invalid closing series identity')
    return boot, samples, policy


def interval(a, b):
    require(a['release'] == b['release'] and a['mapping'] == b['mapping'] and
            a['rings'].keys() == b['rings'].keys(), 'changed SRNG map')
    ticks = load.subtract(a['cpu'], b['cpu'])
    cpu = {}
    for index, counts in ticks.items():
        total = sum(counts)
        require(total > 0, 'empty CPU interval')
        cpu[index] = dict(busy_pct=100 * (total - counts[3] - counts[4]) / total,
                          softirq_pct=100 * counts[6] / total)
    radios = {}
    for d in DEVICES:
        rx = load.subtract(a['rx'][d], b['rx'][d])
        old, new = a['tx'][d], b['tx'][d]
        queued = load.subtract(dict(enumerate(old['tx_enqueued'])), dict(enumerate(new['tx_enqueued'])))
        completed = load.subtract(dict(enumerate(old['tx_completed'])), dict(enumerate(new['tx_completed'])))
        radios[d] = dict(tx_enqueued=queued, tx_completed=completed, pending=new['pending'],
                         rx_received=sum(v for k, v in rx.items() if k.startswith('REO Rx Received/')),
                         reo_oor=rx.get('REO errors/Frame OOR', 0),
                         ba_duplicates=rx.get('REO errors/BA dup', 0),
                         rx_errors={k: v for k, v in rx.items() if v and not k.startswith('REO Rx Received/')})
    occupancy = {}
    for name, old in a['rings'].items():
        new = b['rings'][name]
        require(all(old[k] == new[k] for k in ('id', 'entry', 'size')), 'changed SRNG geometry')
        occupancy[name] = dict(entries=new['size'] // new['entry'],
                               sampled_fill=(new['hp'] - new['tp']) % new['size'] // new['entry'],
                               hardware=new)
    result = dict(start_s=a['start_s'], start_read_end_s=a['end_s'], end_s=b['start_s'],
                  end_read_end_s=b['end_s'], cpu=cpu, radios=radios, ipq_ring_samples=occupancy)
    require(('aql_pending_us' in a) == ('aql_pending_us' in b), 'AQL sample inventory changed')
    if 'aql_pending_us' in a:
        result['aql_pending_us'] = dict(before=a['aql_pending_us'], after=b['aql_pending_us'])
    return result


def summarize_aql(contained, policy):
    # Each complete contained interval contributes its ending snapshot;
    # snapshots are not simultaneous with driver counters or one another.
    samples = [r['aql_pending_us']['after'] for r in contained]
    result = {}
    for ac in AQL_ACS:
        values = [r[ac] for r in samples]
        summary = dict(min=min(values), median=statistics.median(values), max=max(values))
        limit = policy['limits_us'].get(ac)
        if limit:
            summary['at_or_above_policy_high_samples'] = sum(v >= limit['high'] for v in values)
        result[ac] = summary
    return dict(policy=policy, samples=len(samples), pending_us=result,
                note='independent AQL atomics; policy limit is not necessarily a per-station or aggregate hard cap')


def prepare(text):
    boot, samples, policy = parse(text)
    rows = [interval(a, b) for a, b in zip(samples, samples[1:])]
    return boot, rows, policy


def summarize_prepared(prepared, phase):
    boot, rows, policy = prepared
    start, end = phase['radio']['start_s'], phase['radio']['end_s']
    require(phase['radio']['boot'] == boot, 'series boot differs from phase')
    require(rows[0]['start_s'] <= start + 5 and rows[-1]['end_read_end_s'] >= end,
            'series does not cover load phase')
    # One continuous observation spans all three TCP phases. Never count
    # inter-phase or idle-tail intervals as load. Report the edge gaps.
    contained = [r for r in rows if start <= r['start_s'] and r['end_read_end_s'] <= end]
    require(contained and contained[-1]['end_read_end_s'] - contained[0]['start_s'] >= .65 * (end - start),
            'insufficient sampled load coverage')
    result = dict(boot=boot, schema=2 if policy else 1, phase_start_s=start, phase_end_s=end,
                  leading_unsampled_s=contained[0]['start_s'] - start,
                  trailing_unsampled_s=end - contained[-1]['end_read_end_s'],
                  intervals=contained, all_intervals=rows,
                  note='independent, non-atomic host counters and IPQ AHB ring pointer samples; not exact instantaneous occupancy')
    if policy:
        result['aql'] = summarize_aql(contained, policy)
    return result


def summarize(text, before, after):
    return summarize_prepared(prepare(text), load.compare(before, after))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('series', type=Path)
    p.add_argument('--before', required=True, type=Path)
    p.add_argument('--after', required=True, type=Path)
    args = p.parse_args()
    print(json.dumps(summarize(*(f.read_text() for f in (args.series, args.before, args.after))), indent=2))


if __name__ == '__main__':
    main()
