#!/usr/bin/env python3
"""Resolve one validated TCP flow plan before touching the lab."""
import argparse
import json
from pathlib import Path
import runpy

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('plan')
args = parser.parse_args()
plans = runpy.run_path(str(Path(__file__).with_name('load-result.py')))['flow_plans']()
if args.plan not in plans:
    parser.error('unknown flow plan')
print(json.dumps(plans[args.plan], separators=(',', ':')))
