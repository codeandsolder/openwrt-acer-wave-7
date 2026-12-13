#!/usr/bin/env python3
"""Audit Wave7 ARM64 module closure and symbol loader policy against its kernel."""
import argparse
import hashlib
import json
import struct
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


def symvers_exports(path, owner):
    """Read one exact Kbuild owner's export policy, without normalizing paths."""
    symbols = {}
    for line in path.read_text().splitlines():
        # Namespace is an optional fifth tab-separated field.
        fields = line.split()
        require(4 <= len(fields) <= 5, 'invalid kernel symbol record')
        if fields[2] == owner:
            require(fields[1] not in symbols, f'duplicate {owner} export: {fields[1]}')
            require(fields[3] in {'EXPORT_SYMBOL', 'EXPORT_SYMBOL_GPL'},
                    f'unknown export policy: {fields[3]}')
            symbols[fields[1]] = (fields[3] == 'EXPORT_SYMBOL_GPL',
                                  fields[4] if len(fields) == 5 else '')
    return symbols


def builtin_symbols(path):
    symbols = symvers_exports(path, 'vmlinux')
    require(symbols, 'no built-in kernel symbols')
    return {name: ('vmlinux', *policy) for name, policy in symbols.items()}


def linked_builtin_symbols(path, image):
    """Decode the actual linked ARM64 PREL32 export and namespace tables.

    Module.symvers is build metadata, not necessarily the table the two
    final boot kernels contain. Check the ELF sections against the actual
    flat image bytes and the linker-defined export table boundaries.
    """
    args = ('llvm-readobj', '--elf-output-style=JSON')
    elf, = json.loads(command(*args, '--sections', '--file-headers', path))
    header = elf['ElfHeader']
    require(header['Type'] in ('Executable (0x2)', 'SharedObject (0x3)') and
            elf['FileSummary']['Arch'] == 'aarch64' and
            header['Ident']['DataEncoding']['Name'] == 'LittleEndian',
            f'not a linked little-endian ARM64 kernel: {path}')
    names = {}
    relevant = {'__ksymtab', '__ksymtab_gpl', '__ksymtab_strings'}
    for item in elf['Sections']:
        section = item['Section']
        name = section['Name']['Name']
        if name in relevant:
            require(name not in names and section['Type']['Name'] == 'SHT_PROGBITS' and
                    section['Flags']['Value'] & 2,
                    f'invalid linked export section {name}: {path}')
            names[name] = section
    require('__ksymtab_strings' in names, f'linked export strings absent: {path}')

    wanted = {'_text'} | {prefix + name for name in ('__ksymtab', '__ksymtab_gpl')
                          for prefix in ('__start_', '__stop_')}
    symbols = {}
    for line in command('llvm-nm', '--defined-only', '--format=posix', path).splitlines():
        fields = line.split()
        if fields and fields[0] in wanted:
            name = fields[0]
            require(name not in symbols and len(fields) >= 3,
                    f'invalid/duplicate linker symbol {name}: {path}')
            symbols[name] = int(fields[2], 16)
    require(symbols.keys() == wanted, f'missing linked export boundaries: {path}')

    def section_bytes(section):
        size = section['Size']
        offset = section['Address'] - symbols['_text']
        require(0 <= offset <= image.stat().st_size and
                0 <= size <= image.stat().st_size - offset and
                0 <= section['Offset'] <= path.stat().st_size and
                size <= path.stat().st_size - section['Offset'],
                f'linked export section outside kernel image: {path}')
        with path.open('rb') as f:
            f.seek(section['Offset'])
            data = f.read(size)
        with image.open('rb') as f:
            f.seek(offset)
            require(len(data) == size and f.read(size) == data,
                    f'linked export section differs from boot image: {image}')
        return data

    strings = names['__ksymtab_strings']
    data = section_bytes(strings)

    def string_at(address):
        offset = address - strings['Address']
        require(0 <= offset < len(data), f'linked export string outside section: {path}')
        end = data.find(b'\0', offset)
        require(end >= 0, f'unterminated linked export string: {path}')
        return data[offset:end].decode('ascii')

    exports = {}
    for name in ('__ksymtab', '__ksymtab_gpl'):
        start, stop = (symbols[prefix + name] for prefix in ('__start_', '__stop_'))
        section = names.get(name)
        if section is None:
            require(start == stop, f'linked export table absent: {path}')
            continue
        require(section['Address'] == start and section['Size'] == stop - start and
                section['Size'] % 12 == 0,
                f'invalid linked PREL32 table boundaries: {path}')
        for index, (_, name_offset, namespace_offset) in enumerate(
                struct.iter_unpack('<iii', section_bytes(section))):
            address = start + index * 12
            symbol = string_at(address + 4 + name_offset)
            namespace = string_at(address + 8 + namespace_offset)
            require(symbol and symbol not in exports,
                    f'duplicate/empty linked export {symbol}: {path}')
            exports[symbol] = ('vmlinux', name == '__ksymtab_gpl', namespace)
    require(exports, f'empty linked kernel export table: {path}')
    return exports


def verify_linked_images(symvers, pairs):
    expected = builtin_symbols(symvers)
    linked = []
    for index, (path, image) in enumerate(pairs):
        actual = linked_builtin_symbols(path, image)
        if index == 0:
            # The first image is the normal package-build kernel. Its
            # metadata must match the actual export table exactly.
            missing = expected.keys() - actual.keys()
            extra = actual.keys() - expected.keys()
            changed = {name for name in expected.keys() & actual.keys()
                       if expected[name] != actual[name]}
            require(not (missing or extra or changed),
                    f'linked kernel exports differ from Module.symvers: {path}; '
                    f'missing={sorted(missing)[:20]} extra={sorted(extra)[:20]} '
                    f'policy={sorted(changed)[:20]}')
        linked.append((actual, dict(elf_sha256=digest(path), image_sha256=digest(image),
                                   builtin_exports=len(actual),
                                   matches_module_symvers=actual == expected)))
    return linked


def audit_linked_variants(audit_candidate, symvers, pairs):
    if not pairs:
        return audit_candidate(None)
    linked = verify_linked_images(symvers, pairs)
    # The RAM kernel may contain additional built-in exports, or other
    # differences irrelevant to the installed modules. Use its actual
    # loader policy rather than requiring identical metadata. Read and
    # audit the module inventory again only for distinct export tables.
    first, _ = linked[0]
    result = audit_candidate(first)
    verified = [first]
    receipts = []
    for actual, receipt in linked:
        if actual not in verified:
            alternate = audit_candidate(actual)
            require({name: mod['sha256'] for name, mod in alternate['modules'].items()} ==
                    {name: mod['sha256'] for name, mod in result['modules'].items()},
                    'module inventory changed during linked kernel audit')
            verified.append(actual)
        receipt['verified_modules'] = result['module_count']
        receipts.append(receipt)
    result['linked_kernels'] = receipts
    return result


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


def kbuild_vermagic(kernel):
    """Read the actual common object linked into every Kbuild module."""
    path = kernel / '.module-common.o'
    require(path.is_file() and not path.is_symlink(),
            f'missing regular Kbuild common object: {path}')
    elf, = json.loads(command('llvm-readobj', '--elf-output-style=JSON',
                              '--sections', '--file-headers', path))
    require(elf['ElfHeader']['Type'] == 'Relocatable (0x1)' and
            elf['FileSummary']['Arch'] == 'aarch64',
            f'not an ARM64 Kbuild common object: {path}')
    sections = [item['Section'] for item in elf['Sections']
                if item['Section']['Name']['Name'] == '.modinfo']
    require(len(sections) == 1, f'missing or duplicate common .modinfo: {path}')
    section, = sections
    require(section['Type']['Name'] == 'SHT_PROGBITS' and
            0 <= section['Offset'] <= path.stat().st_size and
            0 < section['Size'] <= path.stat().st_size - section['Offset'],
            f'invalid common .modinfo: {path}')
    with path.open('rb') as f:
        f.seek(section['Offset'])
        data = f.read(section['Size'])
    require(len(data) == section['Size'] and data.endswith(b'\0'),
            f'truncated common .modinfo: {path}')
    versions = [field.removeprefix(b'vermagic=').decode('ascii').strip()
                for field in data.split(b'\0') if field.startswith(b'vermagic=')]
    require(len(versions) == 1 and versions[0],
            f'missing or duplicate common vermagic: {path}')
    return versions[0]


def verify_module_provider(symvers, kernel, owner, required_gpl=()):
    """Compare the real unstripped Kbuild provider and its exact metadata."""
    relative = Path(owner)
    require(not relative.is_absolute() and '..' not in relative.parts
            and relative.parts and relative.as_posix() == owner
            and not owner.endswith('.ko') and owner != 'vmlinux',
            f'invalid Kbuild module owner: {owner}')
    path = kernel / (owner + '.ko')
    require(path.is_file() and not path.is_symlink(),
            f'missing regular Kbuild module: {path}')
    name = command('modinfo', '-F', 'name', path).strip().replace('-', '_')
    require(name == relative.name.replace('-', '_'), f'wrong module identity: {path}')
    vermagic = command('modinfo', '-F', 'vermagic', path).strip()
    release = (kernel / 'include/config/kernel.release').read_text().strip()
    common_vermagic = kbuild_vermagic(kernel)
    require(release and common_vermagic.split()[:1] == [release] and
            vermagic == common_vermagic, f'vermagic: {path}')
    require('modversions' not in vermagic.split(),
            f'module CRC verification not supported for modversions: {path}')
    expected = symvers_exports(symvers, owner)
    actual = module_exports(path)
    require(expected and actual == expected,
            f'linked module exports differ from Module.symvers: {owner}; '
            f'missing={sorted(expected.keys()-actual.keys())} '
            f'extra={sorted(actual.keys()-expected.keys())} '
            f'policy={sorted(k for k in actual.keys() & expected.keys() if actual[k] != expected[k])}')
    required_gpl = set(required_gpl)
    require(required_gpl <= actual.keys(),
            f'missing required provider exports: {sorted(required_gpl-actual.keys())}')
    require(all(actual[symbol] == (True, '') for symbol in required_gpl),
            'required provider exports must be unnamespaced GPL-only')
    return dict(provider=owner, provider_sha256=digest(path), vermagic=vermagic,
                common_object_sha256=digest(kernel / '.module-common.o'),
                all_exports=actual, qualified_gpl_exports=sorted(required_gpl))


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


def inspect_modules(new, kernel_symvers, nm, kernel, builtin=None):
    """Prove dependency closure independently of any predecessor image."""
    if builtin is None:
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


def audit_inventory(candidate, kernel_symvers, nm, kernel, vermagic, required, forbidden, builtin=None):
    """Verify a complete candidate module inventory against one exact kernel."""
    new = inventory(candidate)
    require(required <= new.keys(), f'missing required modules: {sorted(required-new.keys())}')
    require(not forbidden & new.keys(), f'forbidden modules: {sorted(forbidden & new.keys())}')
    require(vermagic.split()[:1] == [kernel], 'expected vermagic does not match kernel release')
    result = inspect_modules(new, kernel_symvers, nm, kernel, builtin)
    for mod in result['modules'].values():
        require(mod['vermagic'] == vermagic, f'vermagic: {mod["filename"]}')
    return result


def audit(parent, candidate, kernel_symvers, nm, kernel, additions, builtin=None):
    old, new = inventory(parent), inventory(candidate)
    require(not old.keys()-new.keys() and new.keys()-old.keys() == additions,
            f'module inventory: missing={sorted(old.keys()-new.keys())}, extra={sorted(new.keys()-old.keys())}')
    result = inspect_modules(new, kernel_symvers, nm, kernel, builtin)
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
    parser.add_argument('--linked-image', nargs=2, metavar=('ELF', 'IMAGE'), type=Path,
                        action='append', default=[],
                        help='verify actual linked export tables and flat bytes; normal kernel first')
    parser.add_argument('--add-module', action='append', default=[])
    parser.add_argument('--require-module', action='append', default=[])
    parser.add_argument('--forbid-module', action='append', default=[])
    args = parser.parse_args()
    if args.parent is not None:
        if args.require_module or args.forbid_module:
            parser.error('required/forbidden modules apply only to standalone inventory mode')

        def audit_candidate(builtin):
            return audit(args.parent, args.candidate, args.kernel_symvers, args.nm,
                         args.kernel, set(args.add_module), builtin)
    else:
        if args.add_module:
            parser.error('explicit additions require a parent inventory')

        def audit_candidate(builtin):
            return audit_inventory(args.candidate, args.kernel_symvers, args.nm,
                                   args.kernel, args.vermagic, set(args.require_module),
                                   set(args.forbid_module), builtin)
    result = audit_linked_variants(audit_candidate, args.kernel_symvers, args.linked_image)
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == '__main__':
    main()
