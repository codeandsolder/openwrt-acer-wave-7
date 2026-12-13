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
definitions += '\n' + re.search(r'^struct qcom_ppe_ds_peer_indices \{.*?^\};', public, re.M | re.S)[0]
definitions += '\n' + header[header.index('#define EDMA_DS_MAX_NODES'):header.index('struct edma_context;')]
for file, names in [('edma_rx.h', ['edma_rxfill_desc', 'edma_rxdesc_sec', 'edma_rxdesc_pri']), ('edma_tx.h', ['edma_txcmpl_desc', 'edma_txdesc_sec', 'edma_txdesc_pri'])]:
    source = (ppe / file).read_text()
    for name in names:
        definitions += '\n' + re.search(r'^struct ' + name + r' \{.*?^\};', source, re.M | re.S)[0]
# Use the actual register ABI, not a second hand-written register table.
registers = (ppe / 'ppe_regs.h').read_text()
for line in registers.splitlines():
    if re.match(r'^#define (EDMA_BASE_OFFSET|EDMA_REG_(?:RXFILL|TXCMPL|RXDESC|TXDESC|RX_MOD_TIMER|TX_MOD_TIMER|RX_INT_CTRL|TX_INT_CTRL|TX_INT_MASK)[A-Z0-9_]*(?:\(|\s)|EDMA_(?:TXCMPL_RETMODE_OPAQUE|TX_MOD_TIMER|RX_MOD_TIMER_INIT|RX_NE_INT_EN|TX_NE_INT_EN)\s|PPE_RING_Q_MAP_TBL_[A-Z_]+\s|PPE_UCAST_(?:QUEUE|PRIORITY|HASH)_MAP_TBL_[A-Z_]+\s)', line):
        definitions += '\n' + line
definitions += '\n' + re.search(r'^#define EDMA_TXCMPL_MORE_BIT_MASK[ \t]+.*$', (ppe / 'edma_tx.h').read_text(), re.M)[0]
api = (ppe / 'ppe_api.h').read_text()
for name in ['PPE_QUEUE_ID_MAX', 'PPE_QUEUE_INTERNAL_PRI_NUM', 'PPE_QUEUE_HASH_NUM']:
    definitions += '\n' + re.search(r'^#define ' + name + r'[ \t]+.*$', api, re.M)[0]
config = (ppe / 'ppe_config.h').read_text()
definitions += '\n' + re.search(r'^#define PPE_QUEUE_BASE_CPU_CODE[ \t]+.*$', config, re.M)[0]
source = (ppe / 'edma_ds.c').read_text()
implementation = source[source.index('static DEFINE_MUTEX(edma_ds_provider_lock);'):]
fixture = Path(__file__).with_name('ds-provider-fixture.c').read_text()
out = args.output / 'fixture.c'
out.write_text(fixture.replace('/* DEFINITIONS */', definitions).replace('/* IMPLEMENTATION */', implementation))
obj = args.output / 'fixture.o'
exe = args.output / 'fixture'
subprocess.run(['sccache', 'gcc', '-std=gnu11', '-Wall', '-Wextra', '-Werror', '-Wno-unused-parameter', '-O2', '-c', str(out), '-o', str(obj)], check=True)
subprocess.run(['gcc', str(obj), '-o', str(exe)], check=True)
subprocess.run([str(exe)], check=True)
