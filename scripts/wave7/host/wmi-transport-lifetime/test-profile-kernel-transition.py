#!/usr/bin/env python3
"""Exercise the actual sealed artifacts and reject tampered diagnostic evidence."""
import argparse
import json
from pathlib import Path
import runpy
import tempfile

verify = runpy.run_path(str(Path(__file__).with_name('verify-profile-kernel-transition.py')))['verify']
p = argparse.ArgumentParser(description=__doc__)
p.add_argument('diagnostic', type=Path)
p.add_argument('parent', type=Path)
a = p.parse_args()
verify(a.diagnostic, a.parent)
verify(a.parent, a.diagnostic)

def mutate(directory, filename, change):
    src = directory / filename
    data = src.read_bytes()
    src.unlink()
    src.write_bytes(change(data))

def rewrite(data, key, value):
    obj = json.loads(data)
    obj[key] = value
    return json.dumps(obj).encode()

cases = [
    ('report.json', lambda d: rewrite(d,'parent_sha256','0'*64)),
    ('report.json', lambda d: rewrite(d,'roundtrip_identical',False)),
    ('report.json', lambda d: rewrite(d,'fit_sha256','0'*64)),
    ('kernel-closure.json', lambda d: d+b'\n'),
    ('kernel.config', lambda d: d.replace(b'CONFIG_PERF_EVENTS=y',b'CONFIG_PERF_EVENTS=n')),
    ('kernel.notes', lambda d: d+b'\0'),
    ('native-manifest.json', lambda d: rewrite(d,'band_profile','5g160')),
    ('native-manifest.json', lambda d: rewrite(d,'kernel_notes_sha256','0'*64)),
    ('native-manifest.json', lambda d: rewrite(d,'full_module_sha256',{})),
    ('native-manifest.json', lambda d: rewrite(d,'policy_sha256',{})),
]
for file, change in cases:
    with tempfile.TemporaryDirectory(prefix='profile-transition-') as tmp:
        root=Path(tmp)
        for f in a.diagnostic.iterdir():
            if f.is_file(): (root/f.name).symlink_to(f.resolve())
        mutate(root,file,change)
        try:
            verify(root,a.parent)
        except ValueError:
            pass
        else:
            raise AssertionError(f'accepted mutated {file}')
print(f'DIAGNOSTIC_KERNEL_TRANSITION_TEST_PASS valid=2 rejected={len(cases)}')
