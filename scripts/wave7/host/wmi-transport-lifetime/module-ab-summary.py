#!/usr/bin/env python3
"""Summarize qualified module or same-boot AQL A/B/A contrasts."""
import argparse
import json
import math
from pathlib import Path
import runpy

base_metrics = runpy.run_path(str(Path(__file__).with_name('completion-factorial.py')))['metrics']
MODES = ('uplink', 'downlink', 'bidirectional')
flow = runpy.run_path(str(Path(__file__).with_name('load-result.py')))
flow_plans = flow['flow_plans']
EDGES = (('ab', 'a', 'b'), ('drift', 'a', 'a2'), ('a2b', 'a2', 'b'))


def require(ok, message):
    if not ok:
        raise ValueError(message)


def canonical_capture(run):
    # Compare exactly the JSON representation emitted by compare-load.py.
    # Python counter maps use integer keys and tuple inventories internally.
    return json.loads(json.dumps(run, allow_nan=False))


def collect_edges(directory, suffix, validate):
    runs = {}
    for edge, left, right in EDGES:
        report = json.loads((directory / f'{edge}{suffix}.json').read_text())
        validate(edge, report)
        for name, run in ((left, report['baseline']), (right, report['candidate'])):
            require(name not in runs or runs[name] == run, f'inconsistent capture: {name}')
            runs[name] = run
    require(len({r['path'] for r in runs.values()}) == 3, 'reused capture')
    for name, run in runs.items():
        path = (directory / f'{name}{suffix}-dir.txt').read_text().strip()
        require(path == run['path'], f'capture path does not match: {name}')
    return runs


def qualified(edge, report, treatment=None, mismatches=None):
    excepts = {k for k,v in report.items() if k.startswith('matched_except_') and v}
    if treatment and edge != 'drift':
        require(report.get('matched') is False and excepts == {treatment} and
                report.get(treatment) is True and
                report.get('mismatches') == mismatches,
                f'unqualified treatment contrast {edge}')
    else:
        require(report.get('matched') is True and report.get('mismatches') == [] and
                not excepts, f'unqualified contrast {edge}')


def collect(directory, profile):
    plan = json.loads((directory / 'contrast-plan.json').read_text())
    if profile == 'aql':
        return plan, collect_aql(directory, plan)
    if profile == 'flow':
        return plan, collect_flow(directory, plan)
    require(profile in ('default', 'spread') and
            plan.get('loads') in (('both', 'default') if profile == 'default' else ('both', 'irq')),
            'profile not selected in contrast plan')
    def validate(edge, report):
        qualified(edge, report)
        if plan['reo_seed']:
            require(report['reo_seed_status'] == 'same_submitted_lab_seed',
                    f'uncontrolled REO seed: {edge}')
        if plan['ppe_seed']:
            require(report['ppe_rss_status'] == 'same_attested_config',
                    f'uncontrolled PPE seed: {edge}')
    runs = collect_edges(directory, f'-{profile}', validate)
    require(len({r['path'] for r in runs.values()}) == 3 and
            len({r['boot'] for r in runs.values()}) == 3, 'reused capture or boot')
    require(runs['a']['image_sha256'] == runs['a2']['image_sha256'] !=
            runs['b']['image_sha256'], 'not an A/B/A image contrast')
    require(all(r['identity'] == runs['a']['identity'] for r in runs.values()),
            'capture identity changed')
    for name, run in runs.items():
        if plan['reo_seed']:
            witness = run['identity'].get('reo_seed_witness')
            require(witness and len(witness) == 2 and
                    all(v['seed'] == plan['reo_seed'] for v in witness.values()),
                    'REO seed does not match plan')
        if plan['ppe_seed']:
            witness = run['identity'].get('ppe_rss_witness')
            require(witness and witness['seed'] == plan['ppe_seed'],
                    'PPE seed does not match plan')
    return plan, runs


def collect_aql(directory, plan):
    require(set(plan) == {'high_us','flow_plan','irq_plan'} and
            type(plan['high_us']) is int and plan['high_us'] > 0 and
            plan['flow_plan'] in flow_plans() and plan['irq_plan'] == 'reo-all',
            'invalid AQL contrast plan')
    def validate(edge, report):
        qualified(edge, report, 'matched_except_aql_limit',
                  ['aql_limit_profile', 'aql_policy', 'diagnostic_profiles'])
        require(report['reo_seed_status'] == report['ppe_rss_status'] == 'same_boot',
                'AQL contrast must be same boot')
    runs = collect_edges(directory, '', validate)
    require(len({r['boot'] for r in runs.values()}) == 1 and
            len({r['image_sha256'] for r in runs.values()}) == 1,
            'AQL contrast must be same boot and image')
    before, after = runs['a']['identity'], runs['b']['identity']
    require(before == runs['a2']['identity'] and
            all(r['identity']['flow_plan'] == plan['flow_plan'] for r in runs.values()),
            'AQL control or flow identity changed')
    require('aql_limit_profile' not in before and
            'aql-limit-profile.txt' not in before['diagnostic_profiles'],
            'AQL treatment present in control')
    treatment = after['aql_limit_profile']
    require(treatment == dict(original=before['aql_policy'], requested_high_us=plan['high_us']),
            'AQL treatment differs from plan')
    expected_policy = runpy.run_path(str(Path(__file__).with_name('aql-limit-profile.py')))['expected_policy']
    require(after == before | dict(aql_policy=expected_policy(before['aql_policy'],plan['high_us']),
                                 aql_limit_profile=treatment,
                                 diagnostic_profiles=sorted(before['diagnostic_profiles']+['aql-limit-profile.txt'])),
            'AQL treatment changes unrelated identity')
    return runs


def collect_flow(directory, plan):
    plans = flow_plans()
    require(set(plan) == {'control','treatment','irq_plan'} and
            plan['control'] != plan['treatment'] and
            all(plan[k] in plans for k in ('control','treatment')) and
            plan['irq_plan'] == 'reo-all', 'invalid flow contrast plan')
    def validate(edge, report):
        qualified(edge, report, 'matched_except_flow', ['flow_plan','tcp_source_ports'])
        require(report['reo_seed_status'] == report['ppe_rss_status'] == 'same_boot',
                'flow contrast must be same boot')
    runs = collect_edges(directory, '', validate)
    require(len({r['boot'] for r in runs.values()}) == 1 and
            len({r['image_sha256'] for r in runs.values()}) == 1,
            'flow contrast must be same image and boot')
    a, b = runs['a']['identity'], runs['b']['identity']
    require(a == runs['a2']['identity'] and a['flow_plan'] == plan['control'] and
            a['tcp_source_ports'] == flow['flow_ports'](plans[plan['control']]) and
            b == a | dict(flow_plan=plan['treatment'],
                          tcp_source_ports=flow['flow_ports'](plans[plan['treatment']])),
            'flow contrast identity or planned tuples changed')
    return runs


def metrics(phase):
    values = base_metrics(phase)
    for direction, d in phase['directions'].items():
        values[f'{direction}_retransmits_per_MiB'] = d.get('retransmits_per_MiB')
    for family, latency in phase['latency'].items():
        rtt = latency['rtt_ms']
        values[f'{family}_mean_rtt_ms'] = rtt['mean'] if rtt is not None else None
        values[f'{family}_max_rtt_ms'] = rtt.get('max') if rtt is not None else None
        values[f'{family}_loss_fraction'] = ((latency['sent']-latency['received'])/latency['sent']
                                             if latency.get('sent') else None)
    if (ppe := phase.get('ppe_rss')) is not None:
        values['ppe_effective_rings'] = ppe['effective_rings']
        values['ppe_dominant_ring_share'] = ppe['dominant_share']
        for ring, share in ppe['ring_shares'].items():
            values[f'ppe_ring{ring}_share'] = share
    if (aql := phase.get('aql')) is not None:
        for ac, pending in aql['pending_us'].items():
            values[f'aql_{ac}_median_us'] = pending['median']
            values[f'aql_{ac}_max_us'] = pending['max']
            if 'at_or_above_policy_high_samples' in pending:
                values[f'aql_{ac}_high_fraction'] = pending['at_or_above_policy_high_samples'] / aql['samples']
    return values


def contrast(values):
    require(all(v is None or isinstance(v, (int, float)) and not isinstance(v, bool) and
                math.isfinite(v) and v >= 0 for v in values.values()), 'invalid metric')
    if any(v is None for v in values.values()):
        return dict(values=values, effects=None)
    a, b, a2 = (values[k] for k in ('a', 'b', 'a2'))
    center = (a+a2)/2
    return dict(values=values, control_mean=center,
                control_drift=a2-a,
                control_drift_pct=100*(a2-a)/center if center else None,
                candidate_minus_control=b-center,
                candidate_pct=100*(b-center)/center if center else None,
                candidate_pct_vs_a=100*(b-a)/a if a else None,
                candidate_pct_vs_a2=100*(b-a2)/a2 if a2 else None,
                candidate_position=('below' if b < min(a,a2) else
                                    'above' if b > max(a,a2) else 'within'))


def summarize(plan, runs):
    phases = {}
    for mode in MODES:
        measures = {name: metrics(run['phases'][mode]) for name, run in runs.items()}
        keys = measures['a'].keys()
        require(all(m.keys() == keys for m in measures.values()), 'metric inventory changed')
        phases[mode] = {key: contrast({name: m[key] for name, m in measures.items()})
                        for key in sorted(keys)}
    return dict(plan=plan,
                captures={name: {k: run[k] for k in ('path', 'boot', 'image_sha256')}
                          for name, run in runs.items()},
                method='candidate vs two-control mean; observed control range is not a confidence interval',
                phases=phases)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('profile', choices=('default', 'spread', 'aql', 'flow'))
    args = parser.parse_args()
    print(json.dumps(summarize(*collect(args.directory, args.profile)), indent=2, allow_nan=False))
