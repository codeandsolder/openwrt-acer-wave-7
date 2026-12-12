#!/usr/bin/env python3
"""Exercise the actual PPE flow command engine with original register semantics."""
import argparse
from pathlib import Path
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("ppe_source", type=Path)
parser.add_argument("output", type=Path)
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=False)
header = (args.ppe_source / "ppe_flow_engine.h").read_text()
header += "\n" + (args.ppe_source / "ppe_flow_engine_private.h").read_text()
source = "\n".join((args.ppe_source / name).read_text()
                   for name in ("ppe_flow_engine.c", "ppe_host_owner.c", "ppe_indexed_owner.c", "ppe_flow_owner.c", "ppe_masked_journal.c"))
fixture = Path(__file__).with_name("flow-engine-fixture.c").read_text()
fixture = fixture.replace("/* INDEXED_OWNER_TESTS */",
                          Path(__file__).with_name("indexed-owner-tests.c").read_text())
fixture = fixture.replace("/* L3_OWNER_TESTS */",
                          Path(__file__).with_name("l3-owner-tests.c").read_text())
fixture = fixture.replace("/* FLOW_OWNER_TESTS */",
                          Path(__file__).with_name("flow-owner-tests.c").read_text())
header = "\n".join(line for line in header.splitlines() if not line.startswith("#include "))
source = "\n".join(line for line in source.splitlines() if not line.startswith("#include "))
out = args.output / "fixture.c"
out.write_text(fixture.replace("/* ENGINE_HEADER */", header).replace("/* ENGINE_IMPLEMENTATION */", source))
obj = args.output / "fixture.o"
exe = args.output / "fixture"
subprocess.run(["sccache", "gcc", "-std=gnu11", "-Wall", "-Wextra", "-Werror",
                "-Wno-unused-parameter", "-O2", "-c", str(out), "-o", str(obj)], check=True)
subprocess.run(["gcc", str(obj), "-o", str(exe)], check=True)
subprocess.run([str(exe)], check=True)
