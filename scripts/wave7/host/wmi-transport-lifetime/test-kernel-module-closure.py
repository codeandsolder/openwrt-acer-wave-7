#!/usr/bin/env python3
"""Exercise explicit additions and dependency closure with synthetic ELF witnesses."""
import runpy
from pathlib import Path
import tempfile

audit = runpy.run_path(str(Path(__file__).with_name('audit-kernel-module-closure.py')))['audit']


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
        metadata = {'base.ko': {'name':'base','vermagic':'6.18.64 SMP','depends':''},
                    'added.ko': {'name':'added','vermagic':'6.18.64 SMP','depends':'base'}}
        undefined = {'base.ko':' U core\n','added.ko':' U provided\n'}
        def command(*args):
            name = Path(args[-1]).name
            if args[0]=='modinfo':
                return metadata[name][args[2]]
            assert args[0]=='nm'
            return undefined[name] if '-u' in args else ('0000 r __kstrtab_provided\n' if name=='base.ko' else '')
        audit.__globals__['command'] = command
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
        (new/'base.ko').unlink()
        reject({'added.ko'})
    print('KERNEL_MODULE_CLOSURE_SELFTEST_PASS')


if __name__=='__main__':
    test()
