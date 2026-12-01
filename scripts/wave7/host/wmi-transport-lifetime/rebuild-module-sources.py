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
    return shlex.split(re.sub(r'\$\$|\$\(pound\)', lambda m: '$' if m[0] == '$$' else '#', command.strip()))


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


def validate_relative(path):
    if (path.is_absolute() or not path.parts or '..' in path.parts or
            not all(re.fullmatch(r'[A-Za-z0-9_+.@-]+', part) for part in path.parts)):
        raise ValueError(f'invalid module source path: {path}')


def regular_input(root, path):
    validate_relative(path)
    f = root / path
    if not f.is_file() or f.resolve() != f:
        raise ValueError(f'not a regular in-tree input: {path}')
    return f


def refresh_compile_record(tree, target, argv):
    # Recreate actual Kbuild dependencies, including config wildcards.
    # Otherwise a second incremental rebuild can miss a newly added
    # include because it is still looking at the ancestor's .cmd file.
    depfile = target.parent / ('.' + target.name + '.d')
    if not (tree / depfile).is_file():
        raise ValueError(f'compiler did not emit dependency file: {target}')
    fixdep = tree / 'scripts/basic/fixdep'
    if not fixdep.is_file():
        suffix = '/include/linux/kconfig.h'
        candidates = {Path(arg[:-len(suffix)]) / 'scripts/basic/fixdep'
                      for arg in argv if arg.startswith('/') and arg.endswith(suffix)}
        candidates = {p for p in candidates if p.is_file()}
        if len(candidates) != 1:
            raise ValueError(f'cannot identify exact kernel fixdep: {target}')
        fixdep, = candidates
    command = shlex.join(argv).replace('$', '$$').replace('#', '$(pound)')
    data = subprocess.check_output([str(fixdep), str(depfile), str(target), command],
                                   cwd=tree)
    cmdfile = tree / target.parent / ('.' + target.name + '.cmd')
    cmdfile.write_bytes(data)
    if recorded_command(cmdfile) != argv:
        raise ValueError(f'cannot round-trip compiler command: {target}')


def recorded_dependencies(cmdfile, roots, parent):
    deps = set()
    for line in cmdfile.read_text().splitlines():
        line = line.strip()
        if not line.endswith(" " + chr(92)) or line.startswith(('deps_', '$(')):
            continue
        deps.add(dependency_path(line[:-2], roots, parent))
    return deps


def header_closure(parent, objects, roots, headers):
    # Include recorded built-in and host objects too: the module inventory
    # alone cannot prove a shared header is private to selected modules.
    records = {obj: parent / obj.parent / ('.' + obj.name + '.cmd')
               for obj in objects}
    for cmdfile in parent.rglob('.*.o.cmd'):
        rel = cmdfile.relative_to(parent)
        obj = rel.parent / rel.name[1:-4]
        records.setdefault(obj, cmdfile)
    consumers = dict.fromkeys(headers, 0)
    selected = set()
    for obj, cmdfile in records.items():
        deps = recorded_dependencies(cmdfile, roots, parent)
        for header in headers & deps:
            consumers[header] += 1
            selected.add(obj)
    return selected, consumers


def prepare_candidate(parent, tree, patch, sources):
    # A fresh copy-on-write tree has identical source contents by
    # construction. Validate the patch's complete path/mode inventory
    # before applying it, rather than checksum-scanning the entire
    # kernel twice for every one-object change.
    if any(tree.iterdir()):
        raise ValueError('candidate tree must be empty')
    for source in sources:
        regular_input(parent, source)
    apply = ['git', 'apply', '--no-index', '--whitespace=nowarn']
    def inspect(option):
        return subprocess.check_output(apply + [option], input=patch, cwd=parent)
    stats = subprocess.check_output(
        apply + ['--numstat', '-z'], input=patch, cwd=parent)
    entries = [item.split(b'\t', 2) for item in stats.split(b'\0') if item]
    expected = {str(source).encode() for source in sources}
    headers = re.findall(rb'^--- a/(.+)\n\+\+\+ b/(.+)\n', patch, re.M)
    if (len(headers) != len(expected) or
            any(old != new for old, new in headers) or
            {new for _, new in headers} != expected or
            len(entries) != len(expected) or
            any(len(row) != 3 or not row[0].isdigit() or not row[1].isdigit()
                for row in entries) or {row[2] for row in entries} != expected or
            inspect('--summary')):
        raise ValueError('patch must only modify the selected regular C/header files')
    subprocess.run(apply + ['--check'], input=patch, cwd=parent, check=True)
    subprocess.run(['cp', '-a', '--reflink=auto', str(parent) + '/.', str(tree)],
                   check=True)
    subprocess.run(apply, input=patch, cwd=tree, check=True)
    for source in sources:
        before = regular_input(parent, source)
        after = regular_input(tree, source)
        if digest(before) == digest(after) or before.stat().st_mode != after.stat().st_mode:
            raise ValueError(f'expected content-only change: {source}')
    print(f'CANDIDATE_PATCH_PASS files={len(sources)}', flush=True)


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
        validate_relative(path)
    if any(source.suffix not in ('.c','.h') for source in sources) or any(m.suffix for m in modules) or a.jobs < 1:
        raise ValueError('expected C/header source, module without suffix, positive job count')
    parent, tree = a.parent.resolve(), a.tree.resolve()
    if parent == tree or parent in tree.parents or tree in parent.parents:
        raise ValueError('parent and candidate must be disjoint trees')
    if not parent.is_dir() or not tree.is_dir():
        raise ValueError('expected two existing private backports trees')
    for module in modules:
        regular_input(parent, module.with_suffix('.mod'))
    prepare_candidate(parent, tree, a.patch.read_bytes(), sources)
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
    consumers = {}
    if headers:
        header_objects, consumers = header_closure(parent, objects, roots, headers)
        selected.update(header_objects)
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
        if '-c' in argv:
            (tree / target.parent / ('.' + target.name + '.d')).unlink(missing_ok=True)
        subprocess.run(argv, cwd=tree, env=env, check=True)
        if '-c' in argv:
            refresh_compile_record(tree, target, argv)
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
