#!/usr/bin/env python3
"""Exercise the actual DMA dispatch and bounce decision implementations."""
import argparse
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('kernel', type=Path)
parser.add_argument('output', type=Path)
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=False)

def function(file, name):
    source = (args.kernel / file).read_text()
    return re.search(r'^(?:static inline )?dma_addr_t ' + name + r'\(.*?^\}', source, re.M | re.S)[0]

flag = re.search(r'^#define DMA_ATTR_INTERNAL_NO_BOUNCE .*$', (args.kernel / 'include/linux/dma-map-ops.h').read_text(), re.M)[0]
implementation = '\n\n'.join([flag, function('kernel/dma/direct.h', 'dma_direct_map_phys'), function('drivers/iommu/dma-iommu.c', 'iommu_dma_map_phys'), *(function('kernel/dma/mapping.c', name) for name in ('dma_map_phys', 'dma_map_page_attrs', 'dma_map_page_no_bounce'))])
fixture = Path(__file__).with_name('dma-no-bounce-fixture.c').read_text()
source = args.output / 'fixture.c'
source.write_text(fixture.replace('/* IMPLEMENTATION */', implementation))
obj = args.output / 'fixture.o'
exe = args.output / 'fixture'
subprocess.run(['sccache', 'gcc', '-std=gnu11', '-Wall', '-Wextra', '-Werror', '-Wno-unused-parameter', '-O2', '-c', str(source), '-o', str(obj)], check=True)
subprocess.run(['gcc', str(obj), '-o', str(exe)], check=True)
subprocess.run([str(exe)], check=True)
