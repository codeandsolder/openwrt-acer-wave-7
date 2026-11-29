#!/usr/bin/env python3
"""Verify a profiling-kernel transition without changing the RF/boot contract."""
import argparse
import hashlib
import json
import lzma
from pathlib import Path
import runpy
import tarfile


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_fit(directory, manifest):
    with tarfile.open(directory / manifest['image']) as archive:
        data = archive.extractfile('sysupgrade-acer_wave7/kernel').read()
    require(sha(data) == manifest['fit_sha256'], 'FIT digest mismatch')
    return data


def verify(candidate, parent):
    paths = [candidate, parent]
    manifests = [json.loads((d / 'native-manifest.json').read_text()) for d in paths]
    is_diagnostic = ['kernel_notes_sha256' in m for m in manifests]
    require(sum(is_diagnostic) == 1, 'expected exactly one diagnostic kernel')
    if is_diagnostic[1]:
        paths.reverse()
        manifests.reverse()
    diag, base = manifests
    diagnostic, normal = paths
    require(diag['band_profile'] == base['band_profile'], 'RF profile changed')
    require(diag['kernel'] == base['kernel'], 'kernel release changed')
    require(diag['radio_sha256'] == base['radio_sha256'], 'radio firmware changed')
    policy = lambda m: {k: v for k, v in m['policy_sha256'].items()
                        if k not in ('etc/openwrt_version', 'etc/wave7-role-profile')}
    require(policy(diag) == policy(base), 'AP policy changed')
    require(diag['module_sha256'] == diag['full_module_sha256'], 'incomplete diagnostic modules')
    require(diag['module_sha256'].keys() == base['module_sha256'].keys(), 'module inventory changed')
    report = json.loads((diagnostic / 'report.json').read_text())
    require(report['status'] == 'OFFLINE_VERIFIED' and report['roundtrip_identical'] is True,
            'missing verified pack result')
    require(report['parent_sha256'] == base['image_sha256'], 'wrong diagnostic parent')
    for key in ('image_sha256', 'fit_sha256', 'revision', 'builder_commit', 'module_sha256'):
        require(report[key] == diag[key], f'report mismatch: {key}')
    require(report['replacement_fit_sha'] == diag['fit_sha256'] != base['fit_sha256'],
            'missing diagnostic FIT transition')
    closure = (diagnostic / 'kernel-closure.json').read_bytes()
    require(sha(closure) == report['kernel_closure_sha'], 'closure digest mismatch')
    closure = json.loads(closure)
    require(closure['kernel'] == diag['kernel'] and closure['module_count'] == len(diag['module_sha256']),
            'closure inventory mismatch')
    records = list(closure['modules'].values())
    require(len(records) == closure['module_count'], 'duplicate closure entries')
    for key, field in ((base, 'parent_sha256'), (diag, 'sha256')):
        require({m['filename']: m[field] for m in records} == key['module_sha256'],
                'module closure digest mismatch')
    config = (diagnostic / 'kernel.config').read_bytes()
    require(sha(config) == report['kernel_config_sha'], 'config digest mismatch')
    for key in (b'CONFIG_PERF_EVENTS=y', b'CONFIG_ARM_PMU=y', b'CONFIG_ARM_PMUV3=y'):
        require(key in config.splitlines(), 'missing PMU kernel feature')
    notes = (diagnostic / 'kernel.notes').read_bytes()
    require(sha(notes) == diag['kernel_notes_sha256'] and len(notes) >= 36 and b'GNU\0' in notes,
            'kernel note witness mismatch')
    here = Path(__file__).parent
    band = runpy.run_path(str(here / 'band-profile.py'))
    fit = runpy.run_path(str(here / 'build-profile-fit.py'))
    old_nodes, old = band['properties'](read_fit(normal, base))
    new_nodes, new = band['properties'](read_fit(diagnostic, diag))
    require(old_nodes == new_nodes, 'FIT nodes changed')
    fit['verify_transition'](old, new)
    raw = lzma.decompress(new['/images/kernel-1', 'data'], format=lzma.FORMAT_ALONE)
    require(raw.count(notes) == 1, 'kernel notes not bound to FIT payload')
    print('DIAGNOSTIC_KERNEL_TRANSITION_PASS', diag['image_sha256'])


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('candidate', type=Path)
    p.add_argument('parent', type=Path)
    a = p.parse_args()
    verify(a.candidate, a.parent)
