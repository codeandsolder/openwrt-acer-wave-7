#!/usr/bin/env python3
"""Summarize a sealed module-only A/B/A contrast, including observed drift."""
import argparse
import json
import math
from pathlib import Path
import runpy

base_metrics = runpy.run_path(str(Path(__file__).with_name('completion-factorial.py')))['metrics']
MODES = ('uplink', 'downlink', 'bidirectional')
EDGES = (('ab', 'a', 'b'), ('drift', 'a', 'a2'), ('a2b', 'a2', 'b'))


def require(ok, message):
    if not ok:
        raise ValueError(message)


def collect(directory, profile):
    plan = json.loads((directory / 'contrast-plan.json').read_text())
    require(profile in ('default', 'spread') and
            plan['loads'] in (('both', 'default') if profile == 'default' else ('both', 'irq')),
            'profile not selected in contrast plan')
    runs = {}
    for edge, left, right in EDGES:
        report = json.loads((directory / f'{edge}-{profile}.json').read_text())
        require(report.get('matched') is True and report.get('mismatches') == [] and
                not any(v for k, v in report.items() if k.startswith('matched_except_')),
                f'unqualified contrast {edge}')
        if plan['reo_seed']:
            require(report['reo_seed_status'] == 'same_submitted_lab_seed',
                    f'uncontrolled REO seed: {edge}')
        if plan['ppe_seed']:
            require(report['ppe_rss_status'] == 'same_attested_config',
                    f'uncontrolled PPE seed: {edge}')
        for name, run in ((left, report['baseline']), (right, report['candidate'])):
            require(name not in runs or runs[name] == run, f'inconsistent capture: {name}')
            runs[name] = run
    require(len({r['path'] for r in runs.values()}) == 3 and
            len({r['boot'] for r in runs.values()}) == 3, 'reused capture or boot')
    require(runs['a']['image_sha256'] == runs['a2']['image_sha256'] !=
            runs['b']['image_sha256'], 'not an A/B/A image contrast')
    require(all(r['identity'] == runs['a']['identity'] for r in runs.values()),
            'capture identity changed')
    for name, run in runs.items():
        path = (directory / f'{name}-{profile}-dir.txt').read_text().strip()
        require(path == run['path'], f'capture path does not match: {name}')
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


def metrics(phase):
    values = base_metrics(phase)
    for direction, d in phase['directions'].items():
        values[f'{direction}_retransmits_per_MiB'] = d.get('retransmits_per_MiB')
    for family, latency in phase['latency'].items():
        if latency['rtt_ms'] is not None:
            values[f'{family}_mean_rtt_ms'] = latency['rtt_ms']['mean']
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
    parser.add_argument('profile', choices=('default', 'spread'))
    args = parser.parse_args()
    print(json.dumps(summarize(*collect(args.directory, args.profile)), indent=2, allow_nan=False))
