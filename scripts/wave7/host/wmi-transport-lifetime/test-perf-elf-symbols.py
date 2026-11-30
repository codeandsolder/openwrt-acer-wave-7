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
assert e['.text']==dict(base='0x1000',anchors=2,functions=6,size=256)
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

decode=m['decode_lines']
text='0x0000000000000010\nleaf\nsource.c:7\nparent\ncaller.c:12\n0x0000000000000030\n??\n??:0\n'
assert decode(text,[16,48])[16]==[dict(function='leaf',location='source.c:7'),dict(function='parent',location='caller.c:12')]
for bad,offsets in ((text,[16]),(text+'0x30\nfoo\na:1\n',[16,48]),
                    (text.replace('caller.c:12\n',''),[16,48]),('foo\n'+text,[16,48])):
    try:decode(bad,offsets)
    except ValueError:pass
    else:raise AssertionError('malformed DWARF response accepted')
print('PERF_DWARF_LINES_PASS exact address inventory, all inline frames, unresolved frame')
