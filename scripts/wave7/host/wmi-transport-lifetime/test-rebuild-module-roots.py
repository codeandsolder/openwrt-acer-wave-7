#!/usr/bin/env python3
"""Replay inherited command records without stale source include paths."""
from pathlib import Path
import runpy
import subprocess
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

# Membership, not a hardcoded subsystem list, defines the accepted
# source scope. A candidate may never patch a symlink outside its tree.
with tempfile.TemporaryDirectory() as d:
    base = Path(d)
    source = Path('drivers/net/dsa/realtek/rtl8365mb_main.c')
    (base / source).parent.mkdir(parents=True)
    (base / source).touch()
    assert m['regular_input'](base, source) == base / source
    for bad in (Path('/etc/passwd'), Path('../escape'), Path('with space.c'), Path('.')):
        try:
            m['validate_relative'](bad)
        except ValueError:
            pass
        else:
            raise AssertionError(f'accepted {bad}')
    (base / 'linked.c').symlink_to(base / source)
    try:
        m['regular_input'](base, Path('linked.c'))
    except ValueError:
        pass
    else:
        raise AssertionError('accepted symlink')
    cmd = base / '.example.o.cmd'
    argv = ['sccache', 'gcc', '-DNAME="quoted"', '-DVALUE=$x#y', 'a.c']
    import shlex
    cmd.write_text('savedcmd_example.o := ' + shlex.join(argv).replace('$', '$$').replace('#', '$(pound)') + '\n')
    assert m['recorded_command'](cmd) == argv
print('REBUILD_MODULE_INPUTS_PASS')

# A header shared with a built-in object is not a module-only change.
with tempfile.TemporaryDirectory() as d:
    base = Path(d)
    old = base / 'ancestor'
    parent = base / 'source'
    parent.mkdir()
    module = Path('drivers/module.o')
    builtin = Path('drivers/builtin.o')
    (parent / 'drivers').mkdir()
    for obj in (module, builtin):
        cmd = parent / obj.parent / ('.' + obj.name + '.cmd')
        cmd.write_text('savedcmd_' + str(obj) + ' := sccache gcc\n'
                       + 'deps_' + str(obj) + ' := ' + chr(92) + '\n'
                       + '  ' + str(old / 'include/shared.h') + ' ' + chr(92) + '\n')
    selected, counts = m['header_closure'](parent, {module}, [str(parent), str(old)], {'include/shared.h'})
    assert selected == {module, builtin} and counts == {'include/shared.h': 2}
print('REBUILD_MODULE_SHARED_HEADER_PASS')

# The clone and patch transaction admits only an exact content-only delta.
# It must not change its parent even when the candidate is a reflink.
with tempfile.TemporaryDirectory() as d:
    base = Path(d)
    parent = base / 'parent'
    parent.mkdir()
    a = Path('driver.c')
    (parent / a).write_text('old\n')
    (parent / 'other.h').write_text('untouched\n')
    patch = b'--- a/driver.c\n+++ b/driver.c\n@@ -1 +1 @@\n-old\n+new\n'
    candidate = base / 'candidate'
    candidate.mkdir()
    m['prepare_candidate'](parent, candidate, patch, {a})
    assert (candidate / a).read_text() == 'new\n'
    assert (parent / a).read_text() == 'old\n'
    assert (candidate / 'other.h').read_bytes() == (parent / 'other.h').read_bytes()
    bad_patches = (
        (patch, {Path('other.h')}),
        (patch.replace(b'--- a/driver.c', b'--- a/other.h'), {a}),
        (patch + b'--- a/other.h\n+++ b/other.h\n@@ -1 +1 @@\n-untouched\n+changed\n', {a}),
        (b'diff --git a/driver.c b/driver.c\nold mode 100644\nnew mode 100755\n', {a}),
        (b'--- a/driver.c\n+++ /dev/null\n@@ -1 +0,0 @@\n-old\n', {a}),
    )
    for i, (delta, allowed) in enumerate(bad_patches):
        tree = base / ('bad' + str(i))
        tree.mkdir()
        try:
            m['prepare_candidate'](parent, tree, delta, allowed)
        except (ValueError, subprocess.CalledProcessError):
            assert not list(tree.iterdir())
        else:
            raise AssertionError('unexpected patch accepted')
    try:
        m['prepare_candidate'](parent, candidate, patch, {a})
    except ValueError:
        pass
    else:
        raise AssertionError('nonempty candidate accepted')
print('REBUILD_MODULE_CLONE_PASS')
