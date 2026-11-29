#!/usr/bin/env python3
"""Compile the real EDMA TX ownership implementation against a fake DMA device."""
import argparse
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("kernel", type=Path)
parser.add_argument("output", type=Path)
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
ppe = args.kernel / "drivers/net/ethernet/qualcomm/ppe"
source = (ppe / "edma_tx.c").read_text()
header = (ppe / "edma_tx.h").read_text()
config = (ppe / "edma_cfg_tx.c").read_text()
device = (ppe / "edma.c").read_text()
assert "virt_to_phys" not in source
assert "EDMA_REG_TXDESC_CONS_IDX" not in source
assert "edma_tx_drain(txdesc_ring);" in config
assert "edma_tx_complete(" not in config
assert "txdesc_ring = &edma_ctx->tx_rings[i];" not in config.split("void edma_cfg_tx_rings_disable", 1)[1].split("\n}", 1)[0]
destroy = device.split("void edma_destroy(", 1)[1].split("\n}", 1)[0]
assert destroy.index("edma_cfg_tx_rings_disable") < destroy.index("edma_hw_reset()") < destroy.index("edma_cfg_tx_rings_cleanup")
# No duplicate test implementation: compile the full driver translation unit.
def without_includes(text):
    return re.sub(r"^#include .*\n", "", text, flags=re.M)

fixture = Path(__file__).with_name("fixture.c").read_text()
code = fixture.replace("/* DRIVER HEADER */", without_includes(header))
code = code.replace("/* DRIVER SOURCE */", without_includes(source))
out = args.output.resolve()
(out / "fixture.c").write_text(code)
for endian, flags in (("le", []), ("be", ["-DSIMULATE_BIG_ENDIAN"])):
    obj = out / f"fixture-{endian}.o"
    exe = out / f"fixture-{endian}"
    subprocess.run(["sccache", "gcc", "-std=gnu11", "-O2", "-Wall", "-Wextra",
                    "-Werror", *flags, "-c", str(out / "fixture.c"), "-o", str(obj)], check=True)
    subprocess.run(["gcc", str(obj), "-o", str(exe)], check=True)
    print(f"Descriptor encoding: {endian}", flush=True)
    subprocess.run([str(exe)], check=True)
