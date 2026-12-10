#!/usr/bin/env python3
"""Exercise the actual EDMA lease/array implementation with fault injection."""
import argparse
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('ppe_source', type=Path)
parser.add_argument('output', type=Path)
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=False)
ppe = args.ppe_source.resolve()
public = (ppe.parents[4] / 'include/linux/soc/qcom/ppe_ds.h').read_text()
header = (ppe / 'edma_ds.h').read_text()
definitions = public[public.index('struct qcom_ppe_ds_lease;'):public.index('/*\n * Acquire exactly')]
definitions += header[header.index('#define EDMA_DS_MAX_NODES'):header.index('struct edma_context;')]
for file, names in [('edma_rx.h', ['edma_rxfill_desc', 'edma_rxdesc_sec']), ('edma_tx.h', ['edma_txcmpl_desc', 'edma_txdesc_sec'])]:
    source = (ppe / file).read_text()
    for name in names:
        definitions += '\n' + re.search(r'^struct ' + name + r' \{.*?^\};', source, re.M | re.S)[0]
source = (ppe / 'edma_ds.c').read_text()
implementation = source[source.index('static DEFINE_MUTEX(edma_ds_provider_lock);'):]
fixture = Path(__file__).with_name('ds-provider-fixture.c').read_text()
out = args.output / 'fixture.c'
out.write_text(fixture.replace('/* DEFINITIONS */', definitions).replace('/* IMPLEMENTATION */', implementation))
obj = args.output / 'fixture.o'
exe = args.output / 'fixture'
subprocess.run(['/usr/local/libexec/sccache-client', '/usr/bin/cc', '-std=gnu11', '-Wall', '-Wextra', '-Werror', '-Wno-unused-parameter', '-O2', '-c', str(out), '-o', str(obj)], check=True)
subprocess.run(['/usr/bin/cc', str(obj), '-o', str(exe)], check=True)
subprocess.run([str(exe)], check=True)
