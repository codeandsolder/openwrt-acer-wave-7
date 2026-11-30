#!/usr/bin/env python3
"""Reuse only the immediately preceding, fully qualified restored control."""
import argparse
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import re
import runpy

root = Path(__file__).parent
summary = runpy.run_path(str(root/'module-ab-summary.py'))
require = summary['require']
MAX_AGE = timedelta(minutes=5)


def controls(prior, parent_run, candidate, plan, band, now, read_run):
    require(prior.parent.name == 'harness-verification' and
            prior.parents[2] == parent_run.parents[2] == candidate.parent and
            prior.parents[1] not in (candidate,parent_run.parents[1]),
            'prior contrast directory identity')
    require((prior/'restored-run.txt').read_text().strip() == str(parent_run) and
            (parent_run/'status').read_text().strip() == 'SOAK_PASS',
            'prior restored run is not current predecessor')
    require(json.loads((prior/'contrast-plan.json').read_text()) == plan and
            plan['a_mode'] == plan['b_mode'] == '--single-link' and
            re.fullmatch(r'[0-9a-f]{64}',plan['reo_seed']) and
            re.fullmatch(r'[0-9a-f]{8}',plan['ppe_seed']),
            'reuse requires identical dual-seeded non-TSO plan')
    markers = re.findall(r'^PROFILED_MODULE_AB_COMPLETE (.+)$',
                         (prior/'wrapper.log').read_text(), re.M)
    require(len(markers) == 1, 'previous contrast incomplete')
    completed = datetime.fromisoformat(markers[0])
    require(completed.tzinfo is not None and timedelta(0) <= now-completed <= MAX_AGE,
            'previous restored control too old or future-dated')
    previous_candidate = prior.parents[1]
    old_candidate_run = Path((prior/'candidate-run.txt').read_text().strip())
    require(old_candidate_run.parent == previous_candidate/'runs',
            'previous candidate run provenance')
    profiles = {'default':('default',),'irq':('spread',),'both':('default','spread')}[plan['loads']]
    reused = {}
    for profile in profiles:
        _, runs = summary['collect'](prior,profile)
        require(Path(runs['a2']['path']).parent == parent_run and
                Path(runs['b']['path']).parent == old_candidate_run and
                Path(runs['a']['path']).parents[1] == parent_run.parent,
                'prior control capture provenance')
        require((prior/f'summary-{profile}.json').is_file(), 'prior summary missing')
        # Re-read all sealed captures under the current comparator. Do
        # not rely on an old JSON report or a copied status marker alone.
        for run in runs.values():
            path = Path(run['path'])
            require(path.resolve(strict=True) == path and summary['canonical_capture'](read_run(path,band)) == run,
                    'prior sealed capture changed')
        reused[profile] = runs['a2']['path']
    return dict(prior=str(prior), predecessor=str(parent_run),
                completed=completed.isoformat(), verified_at=now.isoformat(),
                controls=reused)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('prior',type=Path)
    parser.add_argument('parent_run',type=Path)
    parser.add_argument('candidate',type=Path)
    parser.add_argument('plan',type=Path)
    parser.add_argument('band',choices=('5','6'))
    args=parser.parse_args()
    read_run=runpy.run_path(str(root/'compare-load.py'))['read_run']
    print(json.dumps(controls(args.prior.resolve(strict=True),args.parent_run.resolve(strict=True),
                              args.candidate.resolve(strict=True),json.loads(args.plan.read_text()),
                              args.band,datetime.now(timezone.utc),read_run),indent=2))


if __name__=='__main__':
    main()
