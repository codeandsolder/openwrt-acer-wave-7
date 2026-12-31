#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Attest the independently built NAND and RAM native RF descriptions."""
from pathlib import Path
import runpy
import struct
import sys


def verify_recovery_irqs(nodes, props):
    """Check original direct IRQ candidates independently of MSI routing."""
    def need(condition, reason):
        if not condition:
            raise ValueError(reason)

    def cells(node, name):
        data = props[node, name]
        need(len(data) % 4 == 0, f'{node}: invalid {name} extent')
        return tuple(v for v, in struct.iter_unpack('>I', data))

    def active(node):
        while node:
            if props.get((node, 'status'), b'okay\0') not in (b'okay\0', b'ok\0'):
                return False
            node = node.rpartition('/')[0]
        return True

    def unique(compatible):
        matches = [node for node in nodes if active(node)
                   and compatible.encode() in
                   props.get((node, 'compatible'), b'').split(b'\0')]
        need(len(matches) == 1, f'expected one active {compatible}')
        return matches[0]

    gic = unique('qcom,msm-qgic2')
    need((gic, 'interrupt-controller') in props
         and cells(gic, '#interrupt-cells') == (3,), 'wrong GIC binding')
    parent = cells(gic, 'phandle')
    need(len(parent) == 1 and parent[0] != 0, 'invalid GIC phandle')
    ipq = unique('qcom,ipq5332-wifi')
    qcn = unique('qcom,qcn6432-wifi')
    reset = {419, 410}
    for node, spi in ((ipq, 419), (qcn, 410)):
        # Both canonical descriptions use interrupts-extended so the
        # phandle is explicit, never inferred from an inherited parent.
        need((node, 'interrupts') not in props,
             f'{node}: ambiguous direct interrupt binding')
        raw = cells(node, 'interrupts-extended')
        names = props[node, 'interrupt-names'].split(b'\0')
        need(names[-1] == b'' and all(names[:-1])
             and len(set(names[:-1])) == len(names) - 1
             and len(raw) == 4 * (len(names) - 1),
             f'{node}: interrupt names/specifier mismatch')
        routes = list(zip(names[:-1], zip(raw[0::4], raw[1::4], raw[2::4], raw[3::4])))
        need(all(p == parent[0] and kind == 0
                 for _, (p, kind, _, _) in routes),
             f'{node}: non-GIC direct SPI')
        need([(name, spec) for name, spec in routes
              if name == b'umac-reset' or spec[2] in reset]
             == [(b'umac-reset', (parent[0], 0, spi, 1))],
             f'{node}: missing, wrong or aliased recovery SPI')

    msi = cells(qcn, 'msi-parent')
    frame = gic + '/v2m@0'
    need(frame in nodes and active(frame)
         and props.get((frame, 'compatible')) == b'arm,gic-v2m-frame\0'
         and (frame, 'msi-controller') in props
         and msi == cells(frame, 'phandle') and len(msi) == 1
         and msi != parent, 'QCN6432 MSI parent is not its original separate frame')


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ('5g', '6g'):
        sys.exit('usage: verify-wave7-native-rf.py 5g|6g DTB...')
    band = sys.argv[1]
    helper = runpy.run_path(str(Path(__file__).with_name(
        'wmi-transport-lifetime') / 'band-profile.py'))
    for path in sys.argv[2:]:
        data = Path(path).read_bytes()
        helper['verify_rf_dtb'](data, band + '80')
        verify_recovery_irqs(*helper['properties'](data))
    print(f'Wave7 native RF {band}: {len(sys.argv)-2} exact DTBs select matching RF path and independent recovery IRQs')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, OSError) as exc:
        sys.exit(f'Wave7 native RF: {exc}')
