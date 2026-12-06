#!/usr/bin/env python3
"""Audit Wave7 ARM64 module closure and symbol loader policy against its kernel."""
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


# Kernel 6.18 include/linux/license.h.
GPL_LICENSES = {
    'GPL', 'GPL v2', 'GPL and additional rights', 'Dual BSD/GPL',
    'Dual MIT/GPL', 'Dual MPL/GPL',
}


def builtin_symbols(path):
    symbols = {}
    for line in path.read_text().splitlines():
        # Namespace is an optional fifth tab-separated field.
        fields = line.split()
        require(4 <= len(fields) <= 5, 'invalid kernel symbol record')
        if fields[2] == 'vmlinux':
            require(fields[1] not in symbols, f'duplicate built-in export: {fields[1]}')
            require(fields[3] in {'EXPORT_SYMBOL', 'EXPORT_SYMBOL_GPL'},
                    f'unknown export policy: {fields[3]}')
            symbols[fields[1]] = ('vmlinux', fields[3] == 'EXPORT_SYMBOL_GPL',
                                  fields[4] if len(fields) == 5 else '')
    require(symbols, 'no built-in kernel symbols')
    return symbols


def module_exports(path):
    """Read the actual ARM64 PREL32 kernel export tables.

    OpenWrt may strip or rename __kstrtab_* symbols. Resolve the name and
    namespace through their relocation symbol indices and addends instead.
    The kernel consumes these same three-field records after relocation.
    """
    args = ('llvm-readobj', '--elf-output-style=JSON')
    elf, = json.loads(command(*args, '--sections', '--file-headers', path))
    header = elf['ElfHeader']
    require(header['Type'] == 'Relocatable (0x1)', f'not a relocatable module: {path}')
    require(elf['FileSummary']['Arch'] == 'aarch64', f'not ARM64: {path}')
    sections = {s['Section']['Index']: s['Section'] for s in elf['Sections']}
    names = {s['Name']['Name']: s for s in sections.values()}
    tables = [s for k, s in names.items()
              if k in ('__ksymtab', '__ksymtab_gpl') and s['Size']]
    if not tables:
        return {}
    strings = names.get('__ksymtab_strings')
    require(strings is not None, f'missing kernel export strings: {path}')
    with path.open('rb') as f:
        f.seek(strings['Offset'])
        data = f.read(strings['Size'])
    require(len(data) == strings['Size'], f'truncated kernel export strings: {path}')
    elf, = json.loads(command(*args, '--symbols', '--relocations', '--expand-relocs', path))
    symbols = [s['Symbol'] for s in elf['Symbols']]
    relocations = {}
    table_indices = {s['Index'] for s in tables}
    for r in elf['Relocations']:
        section = sections[r['SectionIndex']]
        target = section['Info']
        if target not in table_indices:
            continue
        require(section['Type']['Name'] == 'SHT_RELA' and
                sections[section['Link']]['Type']['Name'] == 'SHT_SYMTAB' and
                target not in relocations, f'invalid export relocation section: {path}')
        relocations[target] = r['Relocs']

    def string_at(reloc):
        index = reloc['Symbol']['Value']
        require(0 < index < len(symbols), f'invalid export relocation symbol: {path}')
        symbol = symbols[index]
        require(symbol['Section']['Value'] == strings['Index'],
                f'export name/namespace outside string section: {path}')
        offset = symbol['Value'] + reloc['Addend']
        require(0 <= offset < len(data), f'invalid export string offset: {path}')
        end = data.find(b'\0', offset)
        require(end >= 0, f'unterminated export string: {path}')
        return data[offset:end].decode('ascii')

    exports = {}
    for table in tables:
        size = table['Size']
        require(size % 12 == 0, f'invalid PREL32 export table size: {path}')
        relocs = relocations.get(table['Index'], ())
        by_offset = {r['Relocation']['Offset']: r['Relocation'] for r in relocs}
        require(len(relocs) == len(by_offset) and
                by_offset.keys() == set(range(0, size, 4)),
                f'incomplete kernel export relocation table: {path}')
        require(all(r['Type']['Name'] == 'R_AARCH64_PREL32' for r in by_offset.values()),
                f'unexpected kernel export relocation: {path}')
        for offset in range(0, size, 12):
            name = string_at(by_offset[offset + 4])
            namespace = string_at(by_offset[offset + 8])
            require(name and name not in exports, f'duplicate/empty module export {name}: {path}')
            exports[name] = (table['Name']['Name'] == '__ksymtab_gpl', namespace)
    return exports


def namespace_allowed(namespace, name, imported):
    if not namespace or namespace in imported:
        return True
    if not namespace.startswith('module:'):
        return False
    # Match the kernel's comma-separated, tail-glob module namespace rules,
    # including mod_strncmp's hyphen/underscore normalization.
    for pattern in namespace.removeprefix('module:').split(','):
        pattern = pattern.replace('-', '_')
        if pattern.endswith('*'):
            if name.startswith(pattern[:-1]):
                return True
        elif pattern == name:
            return True
    return False


def inspect_modules(new, kernel_symvers, nm, kernel):
    """Prove dependency closure independently of any predecessor image."""
    builtin = builtin_symbols(kernel_symvers)
    provider = builtin.copy()
    modules = {}
    for filename, path in new.items():
        name = command('modinfo', '-F', 'name', path).strip().replace('-', '_')
        require(name == Path(filename).stem.replace('-', '_') and name not in modules,
                f'module identity: {filename}')
        vermagic = command('modinfo', '-F', 'vermagic', path).strip()
        require(vermagic.split()[:1] == [kernel], f'vermagic: {filename}')
        require('modversions' not in vermagic.split(),
                f'module CRC verification not supported for modversions: {filename}')
        depends = set(filter(None, command('modinfo', '-F', 'depends', path).strip().replace('-', '_').split(',')))
        exports = module_exports(path)
        undefined = [line.split() for line in command(nm, '-u', path).splitlines()]
        imports = {x[-1] for x in undefined if x[-2:-1] == ['U']}
        weak = {x[-1] for x in undefined if x[-2:-1] in (['w'], ['v'])}
        licenses = command('modinfo', '-F', 'license', path).splitlines()
        namespaces = set(command('modinfo', '-F', 'import_ns', path).splitlines())
        for symbol, (gpl_only, namespace) in exports.items():
            require(symbol not in provider, f'duplicate symbol {symbol}: {provider.get(symbol)}, {name}')
            provider[symbol] = (name, gpl_only, namespace)
        modules[name] = dict(filename=filename, sha256=digest(path), vermagic=vermagic,
                             depends=sorted(depends), imports=imports, weak=weak, exports=exports,
                             gpl_compatible=bool(licenses and licenses[0] in GPL_LICENSES),
                             namespaces=sorted(namespaces))
    for name, mod in modules.items():
        require(set(mod['depends']) <= modules.keys(), f'missing declared dependency: {name}')
        require(mod['imports'] <= provider.keys(), f'unresolved {name}: {sorted(mod["imports"]-provider.keys())}')
        # An absent weak import is valid. An available weak provider can
        # be resolved by the loader, so require a qualified deterministic
        # load order and apply the same namespace/license policy.
        mod['resolved_weak_imports'] = len(mod['weak'] & provider.keys())
        mod['weak_imports'] = len(mod['weak'])
        mod['resolved'] = mod['imports'] | (mod.pop('weak') & provider.keys())
        actual = {provider[symbol][0] for symbol in mod['resolved']} - {'vmlinux', name}
        require(actual <= set(mod['depends']), f'undeclared dependencies {name}: {sorted(actual-set(mod["depends"]))}')
        for symbol in mod['resolved']:
            _, gpl_only, namespace = provider[symbol]
            require(not gpl_only or mod['gpl_compatible'],
                    f'GPL-only import {symbol}: {name}')
            require(namespace_allowed(namespace, name, mod['namespaces']),
                    f'missing namespace {namespace} for import {symbol}: {name}')
    # A complete dependency inventory must admit a topological load order.
    remaining = set(modules)
    loaded = set()
    while remaining:
        ready = {name for name in remaining if set(modules[name]['depends']) <= loaded}
        require(ready, f'cyclic module dependencies: {sorted(remaining)}')
        for name in ready:
            mod = modules[name]
            owners = {provider[symbol][0] for symbol in mod['resolved']} - {'vmlinux', name}
            mod['proprietary_taint'] = not mod['gpl_compatible'] or any(
                modules[owner]['proprietary_taint'] for owner in owners)
            require(not mod['proprietary_taint'] or not any(
                provider[symbol][1] for symbol in mod['resolved']),
                f'GPL-only imports with proprietary dependency: {name}')
        loaded.update(ready)
        remaining.difference_update(ready)
    for mod in modules.values():
        mod['namespaced_imports'] = sum(bool(provider[symbol][2]) for symbol in mod['resolved'])
        mod['gpl_only_imports'] = sum(provider[symbol][1] for symbol in mod['resolved'])
        mod.pop('resolved')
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
