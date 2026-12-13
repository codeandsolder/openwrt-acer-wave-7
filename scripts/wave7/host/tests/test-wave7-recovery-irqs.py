#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Compiled FDT regression: dedicated recovery IRQs are not MSI vectors."""
from pathlib import Path
import runpy
import subprocess
import tempfile

host = Path(__file__).resolve().parents[1]
verify = runpy.run_path(str(host / 'verify-wave7-native-rf.py'))['verify_recovery_irqs']
properties = runpy.run_path(str(host / 'wmi-transport-lifetime/band-profile.py'))['properties']

# This fixture deliberately includes shared non-recovery direct IRQs,
# another disabled candidate and a second MSI frame.
source = '''
/dts-v1/;
/ {
    #address-cells = <1>;
    #size-cells = <1>;
    gic: interrupt-controller@b000000 {
        compatible = "qcom,msm-qgic2";
        reg = <0xb000000 0x1000>;
        interrupt-controller;
        #interrupt-cells = <3>;
        #address-cells = <1>;
        #size-cells = <1>;
        msi: v2m@0 {
            compatible = "arm,gic-v2m-frame";
            reg = <0 0xffd>;
            msi-controller;
        };
        other: v2m@1000 {
            compatible = "arm,gic-v2m-frame";
            reg = <0x1000 0xffd>;
            msi-controller;
        };
    };
    ipq: wifi@c000000 {
        compatible = "qcom,ipq5332-wifi";
        reg = <0xc000000 0x1000000>;
        interrupts-extended = <&gic 0 488 1>, <&gic 0 488 1>, <&gic 0 419 1>;
        interrupt-names = "rx0", "rx1", "umac-reset";
    };
    qcn: wifi {
        compatible = "qcom,qcn6432-wifi";
        msi-parent = <&msi>;
        interrupts-extended = <&gic 0 410 1>;
        interrupt-names = "umac-reset";
        status = "okay";
    };
    unused {
        compatible = "qcom,qcn6432-wifi";
        status = "disabled";
    };
};
'''

def checked(data):
    verify(*properties(data))

def compile_dtb(src, work):
    dts = work / 'board.dts'
    dtb = work / 'board.dtb'
    dts.write_text(src)
    subprocess.run(['dtc', '-q', '-I', 'dts', '-O', 'dtb', '-o', str(dtb), str(dts)],
                   check=True)
    return dtb.read_bytes()

with tempfile.TemporaryDirectory(prefix='wave7-recovery-irqs-') as name:
    work = Path(name)
    checked(compile_dtb(source, work))
    mutations = {
        'missing QCN route': ('interrupts-extended = <&gic 0 410 1>;', ''),
        'wrong QCN SPI': ('<&gic 0 410 1>', '<&gic 0 411 1>'),
        'wrong edge': ('<&gic 0 410 1>', '<&gic 0 410 4>'),
        'wrong interrupt name': ('interrupt-names = "umac-reset";', 'interrupt-names = "ce0";'),
        'cross-radio alias': ('<&gic 0 488 1>', '<&gic 0 410 1>'),
        'duplicate recovery SPI': ('<&gic 0 488 1>', '<&gic 0 419 1>'),
        'wrong MSI frame': ('msi-parent = <&msi>', 'msi-parent = <&other>'),
        'MSI/direct alias': ('msi-parent = <&msi>', 'msi-parent = <&gic>'),
        'ambiguous active device': ('status = "disabled"', 'status = "okay"'),
        'disabled original device': ('status = "okay"', 'status = "disabled"'),
        'ambiguous interrupt binding': ('interrupts-extended = <&gic 0 410 1>;',
            'interrupts-extended = <&gic 0 410 1>; interrupts = <0 410 1>;'),
        'duplicate name': ('"rx0", "rx1"', '"rx0", "rx0"'),
    }
    for label, (old, new) in mutations.items():
        assert old in source
        try:
            checked(compile_dtb(source.replace(old, new), work))
        except (ValueError, KeyError):
            pass
        else:
            raise AssertionError(f'accepted {label}')
print(f'Wave7 direct recovery IRQ FDT regression: {len(mutations)} invalid routes rejected')
