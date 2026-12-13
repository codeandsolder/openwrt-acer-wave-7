#!/usr/bin/env python3
"""Exercise the actual native EDMA direct-switch resource admission functions."""
import argparse
from pathlib import Path
import re
import subprocess


def function(source, name):
    return re.search(r"^int " + name + r"\([^;]*?\)\n\{.*?^\}", source, re.M | re.S)[0]


def structure(source, name):
    return re.search(r"^struct " + name + r" \{.*?^\};", source, re.M | re.S)[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ppe_source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    ds = (args.ppe_source / "edma_ds.c").read_text()
    header = (args.ppe_source / "edma_ds.h").read_text()
    edma = (args.ppe_source / "edma.h").read_text()
    public = (args.ppe_source.parents[4] / "include/linux/soc/qcom/ppe_ds.h").read_text()
    definitions = public[public.index("enum qcom_ppe_ds_ring_id"):public.index("/* Private EDMA allocations")]
    definitions += header[header.index("#define EDMA_DS_MAX_NODES"):header.index("struct edma_context;")]
    definitions += "\n".join(structure(edma, name) for name in (
        "edma_ring_info", "edma_hw_info", "edma_intr_info"))
    functions = "\n".join(function(ds, name) for name in (
        "edma_ds_validate", "edma_ds_validate_irqs"))
    fixture = Path(__file__).with_name("ds-resources-fixture.c").read_text()
    source = args.output / "fixture.c"
    source.write_text(fixture.replace("/* DEFINITIONS */", definitions)
                      .replace("/* IMPLEMENTATION */", functions))
    obj = args.output / "fixture.o"
    exe = args.output / "fixture"
    subprocess.run(["sccache", "gcc", "-std=gnu11", "-Wall", "-Wextra", "-Werror",
                    "-O2", "-c", str(source), "-o", str(obj)], check=True)
    subprocess.run(["gcc", str(obj), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == "__main__":
    main()
