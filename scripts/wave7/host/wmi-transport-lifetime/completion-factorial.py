#!/usr/bin/env python3
"""Summarize qualified same-boot completion-placement factorial contrasts.

IRQ counts describe interrupts, not packet work; a low count can hide long
NAPI polls. Keep measured CPU, packet cost and goodput as separate metrics.
The two unchanged controls bound observed drift, not statistical confidence.
"""
import argparse
import json
from pathlib import Path

EDGES = (
    ('a-wifi', 'a', 'wifi', 'matched_except_irq'),
    ('a-edma', 'a', 'edma', 'matched_except_edma_tx'),
    ('wifi-both', 'wifi', 'both', 'matched_except_edma_tx'),
    ('edma-both', 'edma', 'both', 'matched_except_irq'),
    ('a2-wifi', 'a2', 'wifi', 'matched_except_irq'),
    ('a2-edma', 'a2', 'edma', 'matched_except_edma_tx'),
    ('drift', 'a', 'a2', 'matched'),
)
MODES = ('uplink', 'downlink', 'bidirectional')


def require(condition, message):
    if not condition:
        raise ValueError(message)


def collect(directory):
    runs = {}
    for filename, left, right, flag in EDGES:
        report = json.loads((directory / (filename + '.json')).read_text())
        require(report.get(flag) is True and report.get('reo_seed_status') == 'same_boot',
                f'unqualified comparison {filename}')
        for name, run in ((left, report['baseline']), (right, report['candidate'])):
            require(name not in runs or runs[name] == run, f'inconsistent capture for {name}')
            runs[name] = run
    require(len({r['path'] for r in runs.values()}) == len(runs), 'reused capture')
    require(len({(r['boot'], r['image_sha256']) for r in runs.values()}) == 1,
            'different image or boot')
    return runs


def per_cpu_irqs(entries):
    counts = [0] * 4
    for entry in entries:
        per_cpu = entry['per_cpu']
        require(len(per_cpu) == len(counts) and sum(per_cpu) == entry['total'],
                'invalid IRQ count')
        counts = [a + b for a, b in zip(counts, per_cpu)]
    return counts


def metrics(phase):
    values = {f'{d}_mbps': v['mbps'] for d, v in phase['directions'].items()}
    values['aggregate_mbps'] = sum(values.values())
    for cpu, v in phase['cpu'].items():
        values[f'cpu{cpu}_busy_pct'] = v['busy_pct']
        values[f'cpu{cpu}_softirq_pct'] = v['softirq_pct']
    cost = phase['cpu_cost']
    values['busy_ns_per_station_packet'] = cost['busy_ns_per_station_packet']
    values['busy_core_seconds_per_station_gbit'] = cost['busy_core_seconds_per_station_gbit']
    for cpu, v in phase['softnet'].items():
        values[f'cpu{cpu}_time_squeeze_per_s'] = v['counters']['time_squeeze'] / cost['elapsed_s']
    irq = phase['irq_activity']
    wifi = (irq['qcn6432'][str(group)] for group in (0, 1, 2, 11))
    edma = (v for k, v in irq['edma'].items() if k.startswith('txcmpl_'))
    for domain, entries in (('wifi_tx_groups', wifi), ('edma_tx', edma)):
        for cpu, count in enumerate(per_cpu_irqs(entries)):
            values[f'{domain}_cpu{cpu}_irq_per_s'] = count / cost['elapsed_s']
    if 'tx_doorbells' in phase:
        for device, entry in phase['tx_doorbells'].items():
            total = entry['total']
            # No descriptor activity is not a batching ratio of zero.
            values[f'{device}_doorbells_per_descriptor'] = total['doorbells_per_descriptor']
    return values


def contrast(values):
    a, a2, wifi, edma, both = (values[k] for k in ('a', 'a2', 'wifi', 'edma', 'both'))
    if any(v is None for v in values.values()):
        return dict(values=values, effects=None)
    center = (a + a2) / 2
    return dict(values=values, control_mean=center, control_drift=a2-a,
                wifi_without_edma=wifi-center, wifi_with_edma=both-edma,
                edma_without_wifi=edma-center, edma_with_wifi=both-wifi,
                interaction=both-wifi-edma+center,
                combined_minus_control=both-center,
                combined_outside_control_range=not min(a,a2) <= both <= max(a,a2))


def summarize(runs):
    result = {}
    for mode in MODES:
        measures = {name: metrics(r['phases'][mode]) for name,r in runs.items()}
        keys = measures['a'].keys()
        require(all(m.keys() == keys for m in measures.values()), 'metric inventory changed')
        result[mode] = {key: contrast({name: m[key] for name,m in measures.items()})
                        for key in sorted(keys)}
    return dict(boot=runs['a']['boot'], image_sha256=runs['a']['image_sha256'],
                captures={name: r['path'] for name,r in runs.items()},
                method='additive factorial; two-control mean; drift is not a confidence interval',
                phases=result)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    args = parser.parse_args()
    print(json.dumps(summarize(collect(args.directory)), indent=2, allow_nan=False))


if __name__ == '__main__':
    main()
