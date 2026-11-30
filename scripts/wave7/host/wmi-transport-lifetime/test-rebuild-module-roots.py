#!/usr/bin/env python3
"""Replay inherited command records without stale source include paths."""
from pathlib import Path
import runpy
import tempfile

m = runpy.run_path(str(Path(__file__).with_name('rebuild-module-sources.py')))
with tempfile.TemporaryDirectory() as d:
    base = Path(d)
    parent = base / 'parent'
    candidate = base / 'candidate'
    first = base / 'first'
    second = base / 'second'
    kernel = base / 'kernel'
    marker = Path('backport-include/backport/backport.h')
    (parent / marker).parent.mkdir(parents=True)
    (parent / marker).touch()
    commands = [['sccache', 'gcc', '-include', str(root / marker),
                 '-I' + str(root / 'include'), '-include',
                 str(kernel / 'include/linux/kconfig.h')]
                for root in (first, second)]
    roots = m['source_roots'](parent, commands)
    assert set(roots) == set(map(str, (parent, first, second)))
    for root, argv in zip((first, second), commands):
        actual = [m['rebase_path'](arg, roots, candidate) for arg in argv]
        assert actual[3] == str(candidate / marker)
        assert actual[4] == '-I' + str(candidate / 'include')
        assert actual[6] == str(kernel / 'include/linux/kconfig.h')
        assert m['dependency_path'](str(root / 'drivers/wifi/../dp.h'), roots, parent) == 'drivers/dp.h'
        sibling = str(root) + '-other/include'
        assert m['rebase_path'](sibling, roots, candidate) == sibling
        prefix_map = '-fmacro-prefix-map=' + str(root) + '/='
        assert m['rebase_path'](prefix_map, roots, candidate) == '-fmacro-prefix-map=' + str(candidate) + '/='
    assert m['dependency_path'](str(kernel / 'include/linux/kconfig.h'), roots, parent) == str(kernel / 'include/linux/kconfig.h')
    native = base / 'native'
    native_marker = Path('include/linux/kconfig.h')
    (native / native_marker).parent.mkdir(parents=True)
    (native / native_marker).touch()
    roots = m['source_roots'](native, [['sccache', 'gcc', '-include', str(first / native_marker)],
                                     ['sccache', 'gcc', '-include', './include/linux/kconfig.h']])
    assert set(roots) == set(map(str, (native, first)))
    assert m['rebase_path']('-I' + str(first / 'include'), roots, candidate) == '-I' + str(candidate / 'include')
print('REBUILD_MODULE_ROOTS_PASS')
