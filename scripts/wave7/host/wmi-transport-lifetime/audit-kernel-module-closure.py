#!/usr/bin/env python3
"""Audit a complete native module inventory against one kernel's built-in exports."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def command(*args):
    return subprocess.check_output([str(x) for x in args], text=True)


def inventory(root):
    modules = {}
    for suffix in ('gz', 'xz', 'zst'):
        require(not any(root.rglob(f'*.ko.{suffix}')), f'compressed module requires extraction: {root}')
    for path in sorted(root.rglob('*.ko')):
        require(path.is_file() and not path.is_symlink(), f'invalid module: {path}')
        require(path.name not in modules, f'duplicate module: {path.name}')
        modules[path.name] = path
    require(modules, f'empty module inventory: {root}')
    return modules


def builtin_symbols(path):
    symbols = set()
    for line in path.read_text().splitlines():
        fields = line.split()
        require(len(fields) >= 4, 'invalid kernel symbol record')
        if fields[2] == 'vmlinux':
            require(fields[1] not in symbols, f'duplicate built-in export: {fields[1]}')
            symbols.add(fields[1])
    require(symbols, 'no built-in kernel symbols')
    return symbols


def inspect_modules(new, kernel_symvers, nm, kernel):
    """Prove dependency closure independently of any predecessor image."""
    builtin = builtin_symbols(kernel_symvers)
    provider = dict.fromkeys(builtin, 'vmlinux')
    modules = {}
    for filename, path in new.items():
        name = command('modinfo', '-F', 'name', path).strip().replace('-', '_')
        require(name == Path(filename).stem.replace('-', '_') and name not in modules,
                f'module identity: {filename}')
        vermagic = command('modinfo', '-F', 'vermagic', path).strip()
        require(vermagic.split()[:1] == [kernel], f'vermagic: {filename}')
        depends = set(filter(None, command('modinfo', '-F', 'depends', path).strip().replace('-', '_').split(',')))
        exports = {x.split()[-1].removeprefix('__kstrtab_') for x in command(nm, path).splitlines()
                   if x.split() and x.split()[-1].startswith('__kstrtab_')}
        imports = {x.split()[-1] for x in command(nm, '-u', path).splitlines() if x.split()[-2:-1] == ['U']}
        for symbol in exports:
            require(symbol not in provider, f'duplicate symbol {symbol}: {provider.get(symbol)}, {name}')
            provider[symbol] = name
        modules[name] = dict(filename=filename, sha256=digest(path), vermagic=vermagic,
                             depends=sorted(depends), imports=imports, exports=exports)
    for name, mod in modules.items():
        require(set(mod['depends']) <= modules.keys(), f'missing declared dependency: {name}')
        require(mod['imports'] <= provider.keys(), f'unresolved {name}: {sorted(mod["imports"]-provider.keys())}')
        actual = {provider[symbol] for symbol in mod['imports']} - {'vmlinux', name}
        require(actual <= set(mod['depends']), f'undeclared dependencies {name}: {sorted(actual-set(mod["depends"]))}')
    # A complete dependency inventory must admit a topological load order.
    remaining = set(modules)
    loaded = set()
    while remaining:
        ready = {name for name in remaining if set(modules[name]['depends']) <= loaded}
        require(ready, f'cyclic module dependencies: {sorted(remaining)}')
        loaded.update(ready)
        remaining.difference_update(ready)
    for mod in modules.values():
        mod['imports'] = len(mod['imports'])
        mod['exports'] = len(mod['exports'])
    return dict(kernel=kernel, kernel_symvers_sha256=digest(kernel_symvers), builtin_exports=len(builtin),
                module_count=len(modules), modules=modules)


def audit_inventory(candidate, kernel_symvers, nm, kernel, vermagic, required, forbidden):
    """Verify a complete candidate module inventory against one exact kernel."""
    new = inventory(candidate)
    require(required <= new.keys(), f'missing required modules: {sorted(required-new.keys())}')
    require(not forbidden & new.keys(), f'forbidden modules: {sorted(forbidden & new.keys())}')
    require(vermagic.split()[:1] == [kernel], 'expected vermagic does not match kernel release')
    result = inspect_modules(new, kernel_symvers, nm, kernel)
    for mod in result['modules'].values():
        require(mod['vermagic'] == vermagic, f'vermagic: {mod["filename"]}')
    return result


def audit(parent, candidate, kernel_symvers, nm, kernel, additions):
    old, new = inventory(parent), inventory(candidate)
    require(not old.keys()-new.keys() and new.keys()-old.keys() == additions,
            f'module inventory: missing={sorted(old.keys()-new.keys())}, extra={sorted(new.keys()-old.keys())}')
    result = inspect_modules(new, kernel_symvers, nm, kernel)
    previous = {name: command('modinfo', '-F', 'vermagic', path).strip() for name, path in old.items()}
    for mod in result['modules'].values():
        filename = mod['filename']
        if filename in old:
            require(mod['vermagic'] == previous[filename], f'parent vermagic: {filename}')
            mod['parent_sha256'] = digest(old[filename])
        else:
            require(mod['vermagic'] in previous.values(), f'addition vermagic: {filename}')
            mod['parent_sha256'] = None
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('candidate', 'kernel-symvers'):
        parser.add_argument('--' + name, required=True, type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--parent', type=Path, help='attest an unchanged parent inventory plus explicit additions')
    mode.add_argument('--vermagic', help='exact kernel vermagic for a standalone candidate inventory')
    parser.add_argument('--nm', required=True)
    parser.add_argument('--kernel', required=True)
    parser.add_argument('--add-module', action='append', default=[])
    parser.add_argument('--require-module', action='append', default=[])
    parser.add_argument('--forbid-module', action='append', default=[])
    args = parser.parse_args()
    if args.parent is not None:
        if args.require_module or args.forbid_module:
            parser.error('required/forbidden modules apply only to standalone inventory mode')
        result = audit(args.parent, args.candidate, args.kernel_symvers, args.nm,
                       args.kernel, set(args.add_module))
    else:
        if args.add_module:
            parser.error('explicit additions require a parent inventory')
        result = audit_inventory(args.candidate, args.kernel_symvers, args.nm,
                                 args.kernel, args.vermagic, set(args.require_module), set(args.forbid_module))
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == '__main__':
    main()
