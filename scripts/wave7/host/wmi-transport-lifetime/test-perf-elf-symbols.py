#!/usr/bin/env python3
from pathlib import Path
import runpy

m=runpy.run_path(str(Path(__file__).with_name('perf-elf-symbols.py')))
relocate=m['relocate']
sections='  [10] .text PROGBITS 0000000000000000 000698 000100 00 AX 0 0 32\n'
symbols='\n'.join(['1: 0000000000000000 16 FUNC GLOBAL DEFAULT 10 visible',
                   '2: 0000000000000010 32 FUNC LOCAL DEFAULT 10 hidden',
                   '3: 0000000000000030 16 FUNC GLOBAL DEFAULT 10 end',
                   '4: 0000000000000030 16 FUNC GLOBAL DEFAULT 10 alias',
                   '5: 0000000000000050 32 FUNC LOCAL DEFAULT 10 overlap',
                   '6: 0000000000000060 16 FUNC LOCAL DEFAULT 10 nested'])
boot='1000 T visible\t[test]\n1030 T end\t[test]\n'
f,e=relocate(sections,symbols,boot,'[test]')
assert e['.text']==dict(base='0x1000',anchors=2,functions=6)
assert f(0x100f)=='visible' and f(0x1010)=='hidden' and f(0x102f)=='hidden'
assert f(0x1030)=='alias|end'
assert f(0x1040) is None and f(0x1050)=='overlap' and f(0x1060) is None
assert f(0x1070) is None
for bs,syms in ((boot.replace('1030','1034'),symbols),(boot.splitlines()[0],symbols),
                (boot,symbols.replace('16 FUNC GLOBAL DEFAULT 10 visible','512 FUNC GLOBAL DEFAULT 10 visible'))):
    try:relocate(sections,syms,bs,'[test]')
    except ValueError:pass
    else:raise AssertionError('invalid module mapping accepted')
print('PERF_ELF_SYMBOLS_PASS exact ranges, local symbols, aliases, gaps, ambiguous overlaps and relocation')
