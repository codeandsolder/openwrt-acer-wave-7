#!/usr/bin/env python3
"""Verify the actual FIT transition between two immutable RF trial images."""
import argparse
import json
from pathlib import Path
import runpy
import tarfile

band = runpy.run_path(str(Path(__file__).with_name('band-profile.py')))


def image_fit(directory):
    manifest = json.loads((directory / 'native-manifest.json').read_text())
    profile = manifest.get('band_profile')
    band['require'](profile is None or profile in band['PROFILES'],
                    'invalid RF profile')
    name = manifest['image']
    band['require'](Path(name).name == name, 'invalid image name')
    with tarfile.open(directory / name) as tf:
        member = tf.getmember('sysupgrade-acer_wave7/kernel')
        band['require'](member.isfile(), 'FIT must be regular')
        fit = tf.extractfile(member).read()
    band['require'](band['sha'](fit) == manifest['fit_sha256'], 'FIT digest')
    return profile, fit


def verify(candidate, parent):
    old_profile, old = image_fit(parent)
    new_profile, new = image_fit(candidate)
    band['require'](old_profile != new_profile, 'not an RF transition')
    band['verify_fit'](old, new, new_profile, old_profile)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('parent', type=Path)
    args = parser.parse_args()
    verify(args.candidate, args.parent)
    print('RF_FIT_TRANSITION_PASS')
