#!/usr/bin/env python3
"""Exercise explicit additions and dependency closure with synthetic ELF witnesses."""
import copy
import json
import runpy
import subprocess
from pathlib import Path
import tempfile

helpers = runpy.run_path(str(Path(__file__).with_name('audit-kernel-module-closure.py')))
audit, audit_inventory = helpers['audit'], helpers['audit_inventory']


def test_linked_kernel():
    """Link real ARM64 export records, then qualify the actual image bytes."""
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        source = root/'kernel.s'
        source.write_text(r"""
.section .text,"ax"
.globl _text
_text:
ret
.section __ksymtab,"a"
.balign 4
.long _text - .
.long public - .
.long empty - .
.section __ksymtab_gpl,"a"
.balign 4
.long _text - .
.long restricted - .
.long namespace - .
.section __ksymtab_strings,"aMS",%progbits,1
public: .asciz "public"
restricted: .asciz "restricted"
empty: .asciz ""
namespace: .asciz "TEST"
""")
        linker = root/'kernel.ld'
        linker.write_text("""
ENTRY(_text)
SECTIONS {
    . = 0x10000;
    .text : { *(.text) }
    __ksymtab : {
        __start___ksymtab = .;
        *(__ksymtab)
        __stop___ksymtab = .;
    }
    __ksymtab_gpl : {
        __start___ksymtab_gpl = .;
        *(__ksymtab_gpl)
        __stop___ksymtab_gpl = .;
    }
    __ksymtab_strings : { *(__ksymtab_strings) }
}
""")
        original_source = source.read_text()

        def link_variant(stem, text):
            elf, binary, obj = root/stem, root/(stem+'.bin'), root/(stem+'.o')
            source.write_text(text)
            subprocess.run(['llvm-mc', '-triple=aarch64', '-filetype=obj',
                            '-o', obj, source], check=True)
            subprocess.run(['ld.lld', '-T', linker, '-o', elf, obj], check=True)
            subprocess.run(['llvm-objcopy', '-O', 'binary', elf, binary], check=True)
            return elf, binary

        elf, binary = link_variant('normal', original_source)
        symvers = root/'Module.symvers'
        correct = ('0x00000000\tpublic\tvmlinux\tEXPORT_SYMBOL\n'
                   '0x00000000\trestricted\tvmlinux\tEXPORT_SYMBOL_GPL\tTEST\n')
        symvers.write_text(correct)
        verify = helpers['verify_linked_images']

        def reject(reason, call, *args):
            try:
                call(*args)
            except ValueError as exc:
                assert reason in str(exc), exc
            else:
                raise AssertionError(f'accepted {reason}')

        for stale in (correct.replace('TEST', 'OTHER'),
                      correct.replace('EXPORT_SYMBOL_GPL', 'EXPORT_SYMBOL'),
                      correct.splitlines()[0] + '\n',
                      correct + '0x00000000\textra\tvmlinux\tEXPORT_SYMBOL\n'):
            symvers.write_text(stale)
            reject('linked kernel exports differ from Module.symvers',
                   verify, symvers, [(elf, binary)])
        symvers.write_text(correct)
        original = binary.read_bytes()
        binary.write_bytes(original.replace(b'TEST\0', b'FAIL\0'))
        reject('linked export section differs from boot image',
               verify, symvers, [(elf, binary)])
        binary.write_bytes(original[:-1])
        reject('linked export section outside kernel image',
               verify, symvers, [(elf, binary)])
        binary.write_bytes(original)
        # Re-link with an invalid name displacement; both ELF and image
        # agree, but the encoded table is not consumable by the loader.
        invalid = link_variant('invalid', original_source.replace(
            '.long public - .', '.long 0x7fffffff'))
        reject('linked export string outside section', verify, symvers, [invalid])

        # The same real ARM64 module must load against both kernel export
        # sets. An unrelated RAM export is harmless; losing a required
        # export or changing its namespace must fail the loader audit.
        modules = root/'modules'
        modules.mkdir()
        source.write_text(r"""
.section .text,"ax"
.globl init_module
init_module:
bl public
bl restricted
ret
.section .modinfo,"a"
.asciz "name=consumer"
.asciz "vermagic=6.18.64 SMP"
.asciz "license=GPL"
.asciz "import_ns=TEST"
""")
        subprocess.run(['llvm-mc', '-triple=aarch64', '-filetype=obj',
                        '-o', modules/'consumer.ko', source], check=True)
        extra = link_variant('extra', original_source + r"""
.section __ksymtab_strings,"aMS",%progbits,1
extra: .asciz "unused"
.section __ksymtab,"a"
.long _text - .
.long extra - .
.long empty - .
""")
        missing = link_variant('missing', original_source.replace(
            'public: .asciz "public"', 'public: .asciz "other"'))
        namespace = link_variant('namespace', original_source.replace(
            'namespace: .asciz "TEST"', 'namespace: .asciz "OTHER"'))

        def run(builtin):
            return audit_inventory(modules, symvers, 'llvm-nm', '6.18.64',
                                   '6.18.64 SMP', {'consumer.ko'}, set(), builtin)

        variants = helpers['audit_linked_variants']
        result = variants(run, symvers, [(elf, binary), extra])
        assert [x['builtin_exports'] for x in result['linked_kernels']] == [2, 3]
        assert all(x['verified_modules'] == 1 for x in result['linked_kernels'])
        assert not result['linked_kernels'][1]['matches_module_symvers']
        reject('unresolved consumer', variants, run, symvers, [(elf, binary), missing])
        reject('missing namespace OTHER', variants, run, symvers, [(elf, binary), namespace])


def test_provider():
    """Compare actual ARM64 provider records, owner and required ABI."""
    with tempfile.TemporaryDirectory() as work:
        kernel = Path(work)
        release = kernel/'include/config/kernel.release'
        release.parent.mkdir(parents=True)
        release.write_text('6.18.64\n')
        owner = 'drivers/example/provider'
        module = kernel/(owner+'.ko')
        module.parent.mkdir(parents=True)
        source = kernel/'provider.s'
        original = r"""
.section .text,"ax"
.globl exported
exported:
ret
.section __ksymtab_gpl,"a"
.balign 4
.long exported - .
.long public - .
.long empty - .
.section __ksymtab,"a"
.balign 4
.long exported - .
.long other - .
.long ns - .
.section __ksymtab_strings,"aMS",%progbits,1
public: .asciz "exported"
empty: .asciz ""
other: .asciz "namespaced"
ns: .asciz "TEST"
.section .modinfo,"a"
.asciz "name=provider"
.asciz "vermagic=6.18.64 SMP"
.asciz "license=GPL"
"""
        def assemble(text):
            source.write_text(text)
            subprocess.run(['llvm-mc', '-triple=aarch64', '-filetype=obj',
                            '-o', module, source], check=True)

        def common(version, extra=''):
            source.write_text('.section .modinfo,"a"\n'
                              f'.asciz "vermagic={version}"\n' + extra)
            subprocess.run(['llvm-mc', '-triple=aarch64', '-filetype=obj',
                            '-o', kernel/'.module-common.o', source], check=True)

        common('6.18.64 SMP')
        assemble(original)
        symvers = kernel/'Module.symvers'
        correct = (f'0x00000000\texported\t{owner}\tEXPORT_SYMBOL_GPL\n'
                   f'0x00000000\tnamespaced\t{owner}\tEXPORT_SYMBOL\tTEST\n'
                   '0x00000000\tunrelated\tother/provider\tEXPORT_SYMBOL\n')
        symvers.write_text(correct)
        verify = helpers['verify_module_provider']

        def reject(reason, call_owner=owner, required=('exported',)):
            try:
                verify(symvers, kernel, call_owner, required)
            except ValueError as exc:
                assert reason in str(exc), exc
            else:
                raise AssertionError(f'accepted {reason}')

        result = verify(symvers, kernel, owner, ['exported'])
        assert result['all_exports'] == {'exported': (True, ''),
                                         'namespaced': (False, 'TEST')}
        assert result['qualified_gpl_exports'] == ['exported']
        for stale in (correct.replace('EXPORT_SYMBOL_GPL', 'EXPORT_SYMBOL'),
                      correct.replace('TEST', 'OTHER'),
                      correct.replace(owner, 'different/provider'),
                      correct + f'0x00000000\textra\t{owner}\tEXPORT_SYMBOL\n'):
            symvers.write_text(stale)
            reject('linked module exports differ from Module.symvers')
        symvers.write_text(correct + correct.splitlines()[0] + '\n')
        reject('duplicate')
        symvers.write_text(correct)
        reject('missing required provider exports', required=['missing'])
        reject('unnamespaced GPL-only', required=['namespaced'])
        reject('invalid Kbuild module owner', '../provider')
        reject('invalid Kbuild module owner', owner+'.ko')
        assemble(original.replace('name=provider', 'name=wrong'))
        reject('wrong module identity')
        assemble(original.replace('6.18.64 SMP', '6.18.63 SMP'))
        reject('vermagic')
        assemble(original.replace('6.18.64 SMP', '6.18.64 SMP mod_unload'))
        reject('vermagic')
        common('6.18.64 SMP modversions')
        assemble(original.replace('6.18.64 SMP', '6.18.64 SMP modversions'))
        reject('module CRC verification not supported')
        common('6.18.64 SMP', '.asciz "vermagic=6.18.64 SMP"\n')
        assemble(original)
        reject('duplicate common vermagic')
        common('6.18.64 SMP')
        assemble(original.replace('.asciz "TEST"', '.asciz "FAIL"'))
        reject('linked module exports differ from Module.symvers')
        assemble(original)
        saved = kernel/'original.ko'
        module.rename(saved)
        module.symlink_to(saved)
        reject('missing regular Kbuild module')


def test_exports():
    """Kernel export relocations survive local symbol stripping/renaming."""
    with tempfile.TemporaryDirectory() as work:
        path = Path(work)/'fixture.ko'
        data = b'public\0private\0TEST\0'
        path.write_bytes(b'header'+data)
        def section(index, name, size, offset=0, kind='SHT_PROGBITS', info=0, link=0):
            return {'Section': {'Index':index, 'Name':{'Name':name}, 'Size':size,
                                'Offset':offset, 'Type':{'Name':kind}, 'Info':info, 'Link':link}}
        header = {'ElfHeader':{'Type':'Relocatable (0x1)'},
                  'FileSummary':{'Arch':'aarch64'},
                  'Sections':[section(1,'__ksymtab',12), section(2,'__ksymtab_gpl',12),
                              section(3,'__ksymtab_strings',len(data),6),
                              section(4,'.symtab',100,kind='SHT_SYMTAB'),
                              section(5,'.rela__ksymtab',72,kind='SHT_RELA',info=1,link=4),
                              section(6,'.rela__ksymtab_gpl',72,kind='SHT_RELA',info=2,link=4)]}
        def symbol(index, value):
            return {'Symbol':{'Name':{'Name':'_renamed'},'Section':{'Value':index},'Value':value}}
        def relocation(offset, index, addend=0):
            return {'Relocation':{'Offset':offset,'Symbol':{'Value':index},
                                  'Addend':addend,'Type':{'Name':'R_AARCH64_PREL32'}}}
        records = {'Symbols':[symbol(0,0), symbol(3,0), symbol(3,15), symbol(9,0)],
                   'Relocations':[{'SectionIndex':5,'Relocs':[relocation(0,3),
                                      relocation(4,1), relocation(8,1,6)]},
                                  {'SectionIndex':6,'Relocs':[relocation(0,3),
                                      relocation(4,1,7), relocation(8,2)]}]}
        f = helpers['module_exports']
        def parse(h, r):
            f.__globals__['command'] = lambda *args: json.dumps([h if '--sections' in args else r])
            return f(path)
        assert parse(header, records) == {'public':(False,''), 'private':(True,'TEST')}
        for mode in ('missing', 'wrong_section', 'bad_type', 'bad_addend', 'duplicate'):
            broken = copy.deepcopy(records)
            relocs = broken['Relocations'][0]['Relocs']
            if mode == 'missing':
                relocs.pop()
            elif mode == 'wrong_section':
                relocs[1]['Relocation']['Symbol']['Value'] = 3
            elif mode == 'bad_type':
                relocs[1]['Relocation']['Type']['Name'] = 'R_AARCH64_ABS64'
            elif mode == 'bad_addend':
                relocs[1]['Relocation']['Addend'] = len(data)
            else:
                relocs.append(copy.deepcopy(relocs[0]))
            try: parse(header, broken)
            except ValueError: pass
            else: raise AssertionError(f'accepted corrupt export relocations: {mode}')


def test():
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        old, new = root/'old', root/'new'
        old.mkdir()
        new.mkdir()
        (old/'base.ko').write_bytes(b'old')
        (new/'base.ko').write_bytes(b'base')
        (new/'added.ko').write_bytes(b'added')
        symvers = root/'Module.symvers'
        symvers.write_text('0x00000000\tcore\tvmlinux\tEXPORT_SYMBOL\n')
        metadata = {'base.ko': {'name':'base','vermagic':'6.18.64 SMP','depends':'',
                                'license':'GPL','import_ns':''},
                    'added.ko': {'name':'added','vermagic':'6.18.64 SMP','depends':'base',
                                 'license':'GPL','import_ns':''}}
        exports = {'base.ko': {'provided': (True, 'TEST')}, 'added.ko': {}}
        metadata['added.ko']['import_ns'] = 'TEST'
        undefined = {'base.ko':' U core\n','added.ko':' U provided\n'}
        def command(*args):
            name = Path(args[-1]).name
            if args[0]=='modinfo':
                return metadata[name][args[2]]
            assert args[0]=='nm'
            assert '-u' in args
            return undefined[name]
        audit.__globals__['command'] = command
        audit.__globals__['module_exports'] = lambda path: exports[path.name]
        def run(additions):
            return audit(old,new,symvers,'nm','6.18.64',additions)
        r=run({'added.ko'})
        assert r['module_count']==2 and r['modules']['added']['parent_sha256'] is None
        def reject(additions):
            try: run(additions)
            except ValueError: pass
            else: raise AssertionError('invalid module closure accepted')
        reject(set())
        reject({'added.ko','missing.ko'})
        metadata['added.ko']['vermagic']='6.18.64'
        reject({'added.ko'})
        metadata['added.ko']['vermagic']='6.18.64 SMP'
        metadata['added.ko']['depends']=''
        reject({'added.ko'})
        metadata['added.ko']['depends']='base'
        undefined['added.ko']=' U missing\n'
        reject({'added.ko'})
        undefined['added.ko']=' U provided\n'
        def standalone(required=None, forbidden=None, vermagic='6.18.64 SMP'):
            return audit_inventory(new, symvers, 'nm', '6.18.64', vermagic,
                                   required or set(), forbidden or set())
        def reject_standalone(**kwargs):
            try: standalone(**kwargs)
            except ValueError: pass
            else: raise AssertionError('invalid standalone inventory accepted')
        result = standalone(required={'added.ko'}, forbidden={'legacy.ko'})
        assert result['module_count']==2 and result['modules']['added']['vermagic']=='6.18.64 SMP'
        assert 'parent_sha256' not in result['modules']['added']
        reject_standalone(required={'legacy.ko'})
        reject_standalone(forbidden={'base.ko'})
        reject_standalone(vermagic='6.18.64 SMP mod_unload')
        reject_standalone(vermagic='6.18.55 SMP')
        # Absent weak references are allowed. A present weak provider
        # participates in the same loader policy and dependency ordering.
        undefined['added.ko']=' U provided\n w missing\n'
        assert standalone()['modules']['added']['weak_imports'] == 1
        assert standalone()['modules']['added']['resolved_weak_imports'] == 0
        undefined['added.ko']=' w provided\n'
        assert standalone()['modules']['added']['resolved_weak_imports'] == 1
        metadata['added.ko']['depends']=''
        reject_standalone()
        metadata['added.ko']['depends']='base'
        undefined['added.ko']=' U provided\n'
        metadata['added.ko']['vermagic']='6.18.64 SMP modversions'
        reject_standalone(vermagic='6.18.64 SMP modversions')
        metadata['added.ko']['vermagic']='6.18.64 SMP'
        metadata['added.ko']['import_ns']=''
        reject_standalone()
        metadata['added.ko']['import_ns']='TEST'
        metadata['added.ko']['license']='Proprietary'
        reject_standalone()
        metadata['added.ko']['license']='GPL'
        exports['base.ko']['provided'] = (True, 'module:other,add*')
        assert standalone()['modules']['added']['namespaced_imports'] == 1
        exports['base.ko']['provided'] = (True, 'module:add')
        reject_standalone()
        exports['base.ko']['provided'] = (True, 'TEST')
        # GPL consumer may not import GPL-only symbols while inheriting
        # proprietary taint from another provider.
        exports['base.ko']['provided'] = (False, '')
        metadata['base.ko']['license']='Proprietary'
        symvers.write_text('0x00000000\tcore\tvmlinux\tEXPORT_SYMBOL_GPL\n')
        undefined['base.ko']=''
        undefined['added.ko']=' U provided\n U core\n'
        reject_standalone()
        symvers.write_text('0x00000000\tcore\tvmlinux\tEXPORT_SYMBOL\n')
        undefined['base.ko']=' U core\n'
        undefined['added.ko']=' U provided\n'
        metadata['base.ko']['license']='GPL'
        exports['base.ko']['provided'] = (True, 'TEST')
        metadata['added.ko']['name']='legacy'
        reject_standalone(forbidden={'legacy.ko'})
        metadata['added.ko']['name']='added'
        (new/'hidden.ko.zst').write_bytes(b'compressed')
        reject_standalone()
        (new/'hidden.ko.zst').unlink()
        (new/'base.ko').unlink()
        reject({'added.ko'})
        reject_standalone()
        metadata['added.ko']['depends']=''
        undefined['added.ko']=' U core\n'
        # A standalone image can intentionally omit predecessor modules.
        assert standalone(required={'added.ko'}, forbidden={'base.ko'})['module_count']==1
    print('KERNEL_MODULE_CLOSURE_SELFTEST_PASS')


if __name__=='__main__':
    test_linked_kernel()
    test_provider()
    test_exports()
    test()
