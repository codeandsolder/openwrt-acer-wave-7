#!/usr/bin/env python3
"""Attribute TCL publication to complete intervals within sealed TCP phases."""
import argparse
import json
from pathlib import Path
import runpy

root = Path(__file__).parent
series = runpy.run_path(str(root/'load-series.py'))
comparator = runpy.run_path(str(root/'compare-load.py'))
variation = runpy.run_path(str(root/'control-variation.py'))
require = series['require']


def interval(a, b):
    row = series['interval'](a,b)
    elapsed = b['start_s'] - a['start_s']
    ticks = series['load'].subtract(a['cpu'], b['cpu'])
    busy = sum(sum(v)-v[3]-v[4] for v in ticks.values())/100
    radios = {}
    for dev, stats in row['radios'].items():
        writes = series['load'].subtract(a['doorbells'][dev], b['doorbells'][dev])
        enq, comp = stats['tx_enqueued'], stats['tx_completed']
        require(writes.keys()==enq.keys()==comp.keys(), 'doorbell ring inventory changed')
        # Publications can cover entries from a previous interval, and
        # retry writes need not enqueue any descriptor. Do not clamp ratios.
        def metrics(indices):
            d,c,w = (sum(x[i] for i in indices) for x in (enq,comp,writes))
            return dict(enqueued=d, completed=c, doorbells=w,
                        doorbells_per_descriptor=w/d if d else None,
                        completions_per_s=c/elapsed)
        radios[dev] = dict(total=metrics(writes),rings={i:metrics((i,)) for i in writes})
    return dict(start_s=row['start_s'], end_s=row['end_s'], end_read_end_s=row['end_read_end_s'],
                start_read_end_s=row['start_read_end_s'], elapsed_s=elapsed,
                busy_core_seconds=busy, cpu=row['cpu'], radios=radios,
                aql_pending_before_us=a['aql_pending_us'],aql_pending_after_us=b['aql_pending_us'])


def phase(rows, start, end, expected):
    contained = [r for r in rows if start <= r['start_s'] and r['end_read_end_s'] <= end]
    require(contained and contained[-1]['end_read_end_s']-contained[0]['start_s'] >= .65*(end-start),
            'insufficient sampled phase coverage')
    radios = {}
    elapsed = sum(r['elapsed_s'] for r in contained)
    busy = sum(r['busy_core_seconds'] for r in contained)
    for dev in series['DEVICES']:
        values = [r['radios'][dev]['total'] for r in contained]
        totals = {k:sum(v[k] for v in values) for k in ('enqueued','completed','doorbells')}
        boundary = expected[dev]['total']
        # Non-atomic samples are not a simultaneous queue-conservation
        # proof. They must nevertheless be within the enclosing counters.
        require(totals['enqueued']<=boundary['enqueued'] and totals['doorbells']<=boundary['doorbells'],
                'contained counters exceed phase boundaries')
        ratios = [v['doorbells_per_descriptor'] for v in values]
        completions = [v['completions_per_s'] for v in values]
        aql = [r['aql_pending_before_us']['BE'] for r in contained]
        radios[dev] = totals | dict(
            doorbells_per_descriptor=totals['doorbells']/totals['enqueued'] if totals['enqueued'] else None,
            completions_per_s=totals['completed']/elapsed,
            associations={
                'doorbells_vs_completion_rate': variation['association'](ratios,completions),
                'doorbells_vs_prior_BE_pending': variation['association'](ratios,aql)})
    return dict(start_s=start,end_s=end,intervals=contained,elapsed_s=elapsed,
                busy_core_seconds=busy,radios=radios,
                note='Descriptor service, not per-second TCP goodput; non-atomic snapshots and shared workload.')


def describe(path, band):
    run = comparator['read_run'](path,band)
    require(run['identity'].get('load_series_schema')==2,'requires qualified AQL load series')
    prefix=path/f'band-{band}'
    boot,samples,policy=series['parse'](Path(f'{prefix}.ap-load-series.txt').read_text(),with_doorbells=True)
    require(boot==run['boot'] and policy==run['identity']['aql_policy'],'series identity changed')
    rows=[interval(a,b) for a,b in zip(samples,samples[1:])]
    phases={}
    for mode in series['load'].MODES:
        saved=json.loads(Path(f'{prefix}.load-{mode}-series.json').read_text())
        phases[mode]=phase(rows,saved['phase_start_s'],saved['phase_end_s'],run['phases'][mode]['tx_doorbells'])
        require(len(phases[mode]['intervals'])==len(saved['intervals']),'different contained interval inventory')
    return dict(path=str(path),boot=boot,image_sha256=run['image_sha256'],policy=policy,phases=phases)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('capture',type=Path)
    parser.add_argument('--band',required=True,choices=('5','6'))
    args=parser.parse_args()
    print(json.dumps(describe(args.capture.resolve(strict=True),args.band),indent=2,allow_nan=False))


if __name__=='__main__':
    main()
