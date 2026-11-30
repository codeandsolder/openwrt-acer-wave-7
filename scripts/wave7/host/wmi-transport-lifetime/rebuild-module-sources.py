#!/usr/bin/env python3
"""Rebuild changed translation units and header consumers on an exact parent closure.

Reproduce the exact parent tree by content, then apply only the patch with an exact source allowlist.
All untouched objects are reused from the parent, not a partial rebuild.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import re
import shlex
import subprocess



def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def recorded_command(cmdfile):
    line = cmdfile.read_text().splitlines()[0]
    name, separator, command = line.partition(':=')
    if not separator or not name.strip().startswith(('savedcmd_', 'cmd_')):
        raise ValueError(f'invalid Kbuild command: {cmdfile}')
    return shlex.split(command.strip())


def source_roots(parent, commands):
    # Backports compile against a separate kernel tree. Only its forced
    # backport header identifies the replayed tree; the external kernel's
    # kconfig/compiler headers must keep their original paths.
    marker = Path('backport-include/backport/backport.h')
    if not (parent / marker).is_file():
        marker = Path('include/linux/kconfig.h')
    if not (parent / marker).is_file():
        raise ValueError('unrecognized source tree')
    roots = {str(parent)}
    suffix = '/' + str(marker)
    for argv in commands:
        for arg in argv:
            if arg.startswith('/') and arg.endswith(suffix):
                roots.add(arg[:-len(suffix)])
    return sorted(roots, key=lambda root: (-len(root), root))


def rebase_path(value, roots, destination):
    # Command arguments may embed paths (-I, -include, prefix maps).
    # Match the complete root, never a similarly named sibling directory,
    # and replace all original roots in one pass.
    pattern = '|'.join(re.escape(root) for root in roots)
    return re.sub(r'(?:' + pattern + r')(?=/|=|$)', lambda _: str(destination), value)


def dependency_path(value, roots, parent):
    value = os.path.normpath(rebase_path(value, roots, parent))
    prefix = str(parent) + '/'
    return value[len(prefix):] if value.startswith(prefix) else value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('parent', type=Path)
    parser.add_argument('tree', type=Path)
    parser.add_argument('patch', type=Path)
    parser.add_argument('--source', required=True, type=Path, action='append')
    parser.add_argument('--module', required=True, type=Path, action='append', help='module path without suffix')
    parser.add_argument('--jobs', type=int, default=8)
    parser.add_argument('--openwrt-staging', type=Path, help='exact kernel build toolchain and staging directory')
    a = parser.parse_args()
    sources, modules = set(a.source), set(a.module)
    if len(sources) != len(a.source) or len(modules) != len(a.module):
        raise ValueError('duplicate selected source or module')
    for path in (*sources, *modules):
        if path.is_absolute() or '..' in path.parts or (path.parts[:4] != ('drivers', 'net', 'wireless', 'ath') and path.parts[:2] != ('net', 'mac80211') and path.parts[:5] != ('drivers','net','ethernet','qualcomm','ppe')):
            raise ValueError(f'invalid module source path: {path}')
    if any(source.suffix not in ('.c','.h') for source in sources) or any(m.suffix for m in modules) or a.jobs < 1:
        raise ValueError('expected C/header source, module without suffix, positive job count')
    parent, tree = a.parent.resolve(), a.tree.resolve()
    if parent == tree or parent in tree.parents or tree in parent.parents:
        raise ValueError('parent and candidate must be disjoint trees')
    if not parent.is_dir() or not tree.is_dir():
        raise ValueError('expected two existing private backports trees')
    sync = ['rsync', '-a', '--checksum', '--delete', str(parent) + '/', str(tree) + '/']
    subprocess.run(sync, check=True)
    patch = a.patch.read_bytes()
    patch_sources = re.findall(rb'^\+\+\+ b/(.+)$', patch, re.M)
    if len(patch_sources) != len(sources) or set(patch_sources) != {str(source).encode() for source in sources}:
        raise ValueError('only the selected sources may change')
    subprocess.run(['patch', '--batch', '--fuzz=0', '-p1'], input=patch, cwd=tree, check=True)
    changed = subprocess.check_output(sync[:2] + ['--dry-run', '--itemize-changes', '--no-times', '--omit-dir-times'] + sync[2:], text=True).splitlines()
    if len(changed) != len(sources) or {line.split(maxsplit=1)[1] for line in changed} != {str(source) for source in sources}:
        raise ValueError(f'unexpected input delta: {changed}')
    inventory = {Path(p).with_suffix('') for p in
                 (parent / 'modules.order').read_text().splitlines() if p}
    if not modules <= inventory:
        raise ValueError('selected module missing from parent inventory')
    objects = {Path(p) for m in inventory
               for p in (parent / m.with_suffix('.mod')).read_text().splitlines() if p}
    allowed = {Path(p) for m in modules
               for p in (parent / m.with_suffix('.mod')).read_text().splitlines() if p}
    # Immutable parent copies can inherit command records from several
    # previous source roots. Infer those roots from actual forced headers,
    # not from a guessed directory name or only the most recent copy.
    records = {obj: recorded_command(parent / obj.parent / ('.' + obj.name + '.cmd'))
               for obj in objects}
    roots = source_roots(parent, records.values())
    print(f'REPLAY_ROOTS {roots}', flush=True)
    selected = {source.with_suffix('.o') for source in sources if source.suffix == '.c'}
    headers = {str(source) for source in sources if source.suffix == '.h'}
    consumers = dict.fromkeys(headers, 0)
    if headers:
        # Kbuild records transitive include dependencies. Normalize paths
        # such as wifi7/../dp.h rather than relying on a textual match.
        for obj in objects:
            cmdfile = parent / obj.parent / ('.' + obj.name + '.cmd')
            deps = set()
            for line in cmdfile.read_text().splitlines():
                line = line.strip()
                if not line.endswith(" " + chr(92)) or line.startswith(('deps_', '$(')):
                    continue
                deps.add(dependency_path(line[:-2], roots, parent))
            for header in headers & deps:
                consumers[header] += 1
                selected.add(obj)
        if not all(consumers.values()):
            raise ValueError(f'header has no recorded consumer: {consumers}')
    if not selected or not selected <= allowed:
        raise ValueError(f'changed source/header consumers outside selected modules: {sorted(selected-allowed)}')
    print(f'CLOSURE objects={len(selected)} headers={consumers}', flush=True)
    old_symvers = digest(parent / 'Module.symvers')
    env = os.environ.copy()
    if a.openwrt_staging:
        staging = a.openwrt_staging.resolve()
        toolchains = sorted(staging.glob('toolchain-*/bin'))
        targets = sorted(staging.glob('target-*'))
        if len(toolchains) != 1 or len(targets) != 1:
            raise ValueError('ambiguous OpenWrt toolchain/staging')
        env['PATH'] = str(toolchains[0]) + ':' + env['PATH']
        env['STAGING_DIR'] = str(targets[0])

    def rebuild(target):
        cmdfile = parent / target.parent / ('.' + target.name + '.cmd')
        argv = [rebase_path(arg, roots, tree) for arg in recorded_command(cmdfile)]
        if '-c' in argv and Path(argv[0]).name != 'sccache':
            raise ValueError('compiler must use sccache')
        subprocess.run(argv, cwd=tree, env=env, check=True)
        print(f'PASS {target}', flush=True)

    with ThreadPoolExecutor(max_workers=min(a.jobs,len(selected))) as executor:
        list(executor.map(rebuild, sorted(selected)))
    for m in sorted(modules):
        rebuild(m.with_suffix('.o'))
    rebuild(Path('Module.symvers'))
    for m in sorted(modules):
        rebuild(m.with_suffix('.mod.o'))
        rebuild(m.with_suffix('.ko'))
    if digest(tree / 'Module.symvers') != old_symvers:
        raise ValueError('module ABI changed')
    for obj in objects:
        if obj not in selected and digest(tree / obj) != digest(parent / obj):
            raise ValueError(f'untouched object changed: {obj}')
    for original in parent.rglob('*.ko'):
        rel = original.relative_to(parent)
        if rel.with_suffix('') not in modules and digest(tree / rel) != digest(original):
            raise ValueError(f'untouched module changed: {rel}')
    print('MODULE_SOURCE_CLOSURE_PASS', flush=True)


if __name__ == '__main__':
    main()
