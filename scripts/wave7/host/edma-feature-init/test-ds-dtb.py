#!/usr/bin/env python3
"""Verify the exact Wave 7 EDMA DS resource and GIC interrupt DTB delta."""
import argparse
from pathlib import Path
import struct

EDMA = "/soc@0/ethernet@3a000000/ethernet-dma"
RESOURCES = (1, 1, 1, 1, 32, 8, 2, 2, 2, 2, 40, 8)
NAMES = ("txcmpl_1", "rxdesc_1", "rxfill_1",
         "txcmpl_2", "rxdesc_2", "rxfill_2")
SPIS = (160, 128, 152, 161, 129, 153)


def cells(data):
    return struct.unpack(">" + "I" * (len(data) // 4), data)


def fdt(path):
    data = path.read_bytes()
    magic, total, start, strings, _, _, _, _, strsize, size = struct.unpack_from(">10I", data)
    assert magic == 0xd00dfeed and total == len(data)
    assert start + size <= total and strings + strsize <= total
    table = data[strings:strings + strsize]
    nodes, stack = {}, []
    pos = start
    while pos < start + size:
        token, = struct.unpack_from(">I", data, pos)
        pos += 4
        if token == 1:  # FDT_BEGIN_NODE
            end = data.index(b"\0", pos, start + size)
            stack.append(data[pos:end].decode())
            pos = (end + 4) & ~3
            name = "/".join(stack) or "/"
            assert name not in nodes
            nodes[name] = {}
        elif token == 2:  # FDT_END_NODE
            stack.pop()
        elif token == 3:  # FDT_PROP
            length, offset = struct.unpack_from(">II", data, pos)
            pos += 8
            name = table[offset:table.index(b"\0", offset)].decode()
            props = nodes["/".join(stack) or "/"]
            assert name not in props and pos + length <= start + size
            props[name] = data[pos:pos + length]
            pos = (pos + length + 3) & ~3
        elif token == 4:  # FDT_NOP
            continue
        elif token == 9:  # FDT_END
            assert not stack
            return nodes
        else:
            raise ValueError(f"unknown token {token}")
    raise ValueError("missing FDT_END")


def interrupt_owners(nodes):
    handles = {cells(props["phandle"])[0]: path for path, props in nodes.items()
               if "phandle" in props}

    def parent(path):
        while True:
            if "interrupt-parent" in nodes[path]:
                return cells(nodes[path]["interrupt-parent"])[0]
            if path == "/":
                raise ValueError("no interrupt parent")
            path = path.rsplit("/", 1)[0] or "/"

    def specifiers(values, handle=None):
        pos = 0
        while pos < len(values):
            if handle is None:
                h = values[pos]
                pos += 1
            else:
                h = handle
            controller = handles[h]
            props = nodes[controller]
            n, = cells(props["#interrupt-cells"])
            spec = values[pos:pos+n]
            assert n and len(spec) == n
            pos += n
            if (n == 3 and (b"arm,gic" in props.get("compatible", b"") or
                          b"qcom,msm-qgic2\0" in props.get("compatible", b""))
                    and spec[0] == 0):
                yield spec[1], spec[2]

    result = {spi: [] for spi in SPIS}
    for path, props in nodes.items():
        if "interrupts-extended" in props:
            specs = specifiers(cells(props["interrupts-extended"]))
        elif "interrupts" in props:
            specs = specifiers(cells(props["interrupts"]), parent(path))
        else:
            continue
        for spi, flags in specs:
            if spi in result:
                result[spi].append((path, flags))
    return result


def verify(before, after):
    assert before.keys() == after.keys(), "unexpected node delta"
    old, new = before[EDMA], after[EDMA]
    assert set(new) == set(old) | {"qcom,ppeds-map"}
    assert "qcom,ppeds-map" not in old
    assert cells(new["qcom,ppeds-map"]) == RESOURCES
    old_names = old["interrupt-names"].rstrip(b"\0").decode().split("\0")
    new_names = new["interrupt-names"].rstrip(b"\0").decode().split("\0")
    assert new_names == old_names + list(NAMES)
    assert len(set(new_names)) == len(new_names)
    expected_interrupts = cells(old["interrupts"]) + tuple(
        value for spi in SPIS for value in (0, spi, 4))
    assert cells(new["interrupts"]) == expected_interrupts
    for path, props in before.items():
        if path != EDMA:
            assert after[path] == props, f"unexpected property delta {path}"
    for key in old.keys() - {"interrupts", "interrupt-names"}:
        assert old[key] == new[key], f"unexpected EDMA property delta {key}"
    assert all(not owners for owners in interrupt_owners(before).values())
    assert all(owners == [(EDMA, 4)] for owners in interrupt_owners(after).values())
    print("WAVE7_DS_DTB_PASS nodes=2 interrupts=6 conflicts=0 delta=3")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    verify(fdt(args.baseline), fdt(args.candidate))


if __name__ == "__main__":
    main()
