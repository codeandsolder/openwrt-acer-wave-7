#!/usr/bin/env python3
"""Describe repeated qualified controls, never mix firmware or treatments."""
import argparse
import json
import math
from pathlib import Path
import re
import runpy
import statistics

root = Path(__file__).parent
comparator = runpy.run_path(str(root/'compare-load.py'))
summary = runpy.run_path(str(root/'module-ab-summary.py'))
require = summary['require']
RADIO = 'ahb-soc@0:wifi'
DOORBELLS = f'{RADIO}_doorbells_per_descriptor'


def ranks(values):
    order = sorted(range(len(values)), key=values.__getitem__)
    result = [0.] * len(values)
    i = 0
    while i < len(order):
        j = i+1
        while j < len(order) and values[order[j]] == values[order[i]]:
            j += 1
        for k in order[i:j]:
            result[k] = (i+j-1)/2
        i = j
    return result


def association(xs, ys):
    pairs = [(x,y) for x,y in zip(xs,ys) if x is not None and y is not None]
    if len(pairs) < 3:
        return dict(n=len(pairs),spearman=None,pearson=None)
    x,y = zip(*pairs)
    if len(set(x)) < 2 or len(set(y)) < 2:
        return dict(n=len(pairs),spearman=None,pearson=None)
    return dict(n=len(pairs),spearman=statistics.correlation(ranks(x),ranks(y)),
                pearson=statistics.correlation(x,y))


def describe(runs, compare, reo_seed, ppe_seed):
    require(len(runs) >= 3 and len({r['path'] for r in runs}) == len(runs),
            'need at least three distinct captures')
    require(re.fullmatch(r'[0-9a-f]{64}',reo_seed) and
            re.fullmatch(r'[0-9a-f]{8}',ppe_seed),'require both seed pins')
    runs = [summary['canonical_capture'](r) for r in runs]
    first = runs[0]
    for r in runs:
        require(r['image_sha256']==first['image_sha256'] and
                r['identity']==first['identity'],'control image or treatment changed')
        report = compare(first,r,require_reo_seed=reo_seed,require_ppe_seed=ppe_seed)
        require(report['matched'] and not report['mismatches'],'unmatched control')
    groups = {'all':runs}
    for r in runs:
        groups.setdefault(r['boot'],[]).append(r)
    result = {}
    for group, selected in groups.items():
        phases = {}
        for mode in summary['MODES']:
            rows = [summary['metrics'](r['phases'][mode]) for r in selected]
            keys = rows[0].keys()
            require(all(row.keys()==keys for row in rows),'metric inventory changed')
            series = {key:[row[key] for row in rows] for key in sorted(keys)}
            for values in series.values():
                require(all(x is None or (type(x) in (int,float) and math.isfinite(x) and x>=0)
                            for x in values),'invalid control metric')
            metrics = {}
            for key, values in series.items():
                nonnull = [v for v in values if v is not None]
                metrics[key] = dict(values=values,n=len(nonnull),
                    min=min(nonnull) if nonnull else None,
                    max=max(nonnull) if nonnull else None,
                    median=statistics.median(nonnull) if nonnull else None)
            goodput = series['aggregate_mbps']
            links = {key:association(goodput,series[key]) for key in
                     (DOORBELLS,'busy_ns_per_station_packet','ppe_effective_rings','aql_BE_median_us')
                     if key in series}
            phases[mode] = dict(metrics=metrics,goodput_associations=links)
        result[group] = dict(captures=[r['path'] for r in selected],phases=phases)
    return dict(image_sha256=first['image_sha256'],identity=first['identity'],
                groups=result,method='Descriptive correlations only; not causal or independent statistical replicates.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--band',required=True,choices=('5','6'))
    parser.add_argument('--reo-seed',required=True)
    parser.add_argument('--ppe-seed',required=True)
    parser.add_argument('captures',type=Path,nargs='+')
    args=parser.parse_args()
    runs=[comparator['read_run'](p.resolve(strict=True),args.band) for p in args.captures]
    print(json.dumps(describe(runs,comparator['compare'],args.reo_seed,args.ppe_seed),
                     indent=2,allow_nan=False))


if __name__=='__main__':
    main()
