#!/usr/bin/env python3
"""Check exact named EDMA IRQ affinity, independent of Linux IRQ numbering."""
import importlib.util
from pathlib import Path
spec = importlib.util.spec_from_file_location('compare', Path(__file__).with_name('compare-load.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
p = m.load.parse_edma_affinity
names = [f'txcmpl_{i}' for i in range(4,16)] + [f'rxdesc_{i}' for i in range(12,16)]
def fixture(offset):
    irqs = {f'{offset+i}:GIC-0 {200+i} Level {name}': (0,0,0,0)
            for i,name in enumerate(names)}
    lines = [f'{offset+i} {name} 0-3 {i%4}' for i,name in enumerate(names)]
    return irqs,lines
irqs,lines = fixture(37)
expected = p(lines,irqs,range(4))
assert expected['rxdesc_15'] == dict(configured=[0,1,2,3],effective=[3])
other,changed = fixture(101)
assert p(changed,other,range(4)) == expected
assert p([lines[0].replace('0-3 0','0,1,2,3 0'),*lines[1:]],irqs,range(4)) == expected
for bad in (lines[:-1], lines+[lines[0]], [lines[0].replace('37 ','99 '),*lines[1:]],
            [lines[0].replace('0-3 0','1-3 0'),*lines[1:]],
            [lines[0].replace('0-3 0','0-4 0'),*lines[1:]],
            [lines[0].replace('0-3 0','0,0,1-3 0'),*lines[1:]]):
    try: p(bad,irqs,range(4))
    except ValueError: pass
    else: raise AssertionError('invalid EDMA affinity accepted')
print('EDMA_AFFINITY_PASS 16 named IRQs; numbering-independent identity; 6 negative cases')
