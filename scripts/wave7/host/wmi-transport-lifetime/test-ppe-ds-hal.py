#!/usr/bin/env python3
"""Validate actual direct-switch HAL configuration and descriptor ABI."""
import argparse
from pathlib import Path
import re
import subprocess


def one(text, pattern):
    matches = re.findall(pattern, text, re.M | re.S)
    if len(matches) != 1:
        raise ValueError(f'expected one match for {pattern}, got {len(matches)}')
    return matches[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--fw-api', type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    base = args.source / 'drivers/net/wireless/ath/ath12k'
    common = (base / 'hal.h').read_text()
    desc = (base / 'wifi7/hal_desc.h').read_text()
    regs = (base / 'wifi7/hal.h').read_text()
    src = (base / 'wifi7/hal_qcn9274.c').read_text()
    cfg = one(src, r'^static void ath12k_hal_srng_ppe_config\(.*?^\}')
    shadow = one((base / 'hal.c').read_text(), r'^void ath12k_hal_srng_shadow_config\(.*?^\}')
    assert 'ring_type == HAL_REO2PPE ||' in shadow
    assert 'ring_type == HAL_PPE2TCL)' in shadow
    max_entries = one((base / 'hal.c').read_text(), r'^int ath12k_hal_srng_get_max_entries\(.*?^\}')
    definitions = []
    for name in ('hal_ring_type', 'hal_srng_ring_id', 'hal_srng_mac_type', 'hal_srng_dir'):
        definitions.append(one(common, rf'^enum {name} \{{.*?^\}};'))
    for name in ('ath12k_hw_regs', 'hal_srng_config', 'ath12k_buffer_addr'):
        definitions.append(one(common, rf'^struct {name} \{{.*?^\}}(?: __packed)?;'))
    for name in ('rx_mpdu_desc', 'rx_msdu_desc', 'hal_reo_dest_ring', 'hal_tcl_entrance_from_ppe_ring'):
        definitions.append(one(desc, rf'^struct {name} \{{.*?^\}}(?: __packed)?;'))
    for name in ('HAL_SEQ_WCSS_UMAC_REO_REG', 'HAL_SEQ_WCSS_UMAC_TCL_REG',
                 'HAL_IPQ5332_CE_WFSS_REG_BASE', 'HAL_IPQ5424_CE_WFSS_REG_BASE',
                 'HAL_REO2PPE_HP', 'HAL_TCL_PPE2TCL1_RING_HP',
                 'HAL_REO_REO2SW1_RING_BASE_MSB_RING_SIZE', 'HAL_SW2TCL1_RING_BASE_MSB_RING_SIZE'):
        definitions.append(one(regs, rf'^#define {name}\s+[^\n]+$'))
    # Compare every non-reserved mask against independently pinned firmware headers.
    masks = re.findall(r'^#define (HAL_PPE2TCL_INFO([0-4])_(\w+))\s+([^\n]+)$', desc, re.M)
    offsets = (4, 16, 20, 24, 28)
    checks = []
    for chip in ('qcn6432', 'qca5424'):
        fw = (args.fw_api / chip / 'tcl_entrance_from_ppe_ring.h').read_text()
        reo = (args.fw_api / chip / 'reo_destination_ring.h').read_text()
        assert re.search(r'^#define NUM_OF_DWORDS_TCL_ENTRANCE_FROM_PPE_RING\s+8\s*$', fw, re.M)
        assert re.search(r'^#define NUM_OF_DWORDS_REO_DESTINATION_RING\s+8\s*$', reo, re.M)
        vendor_names = set(re.findall(r'^#define TCL_ENTRANCE_FROM_PPE_RING_(\w+)_MASK\s+', fw, re.M))
        expected = vendor_names - {'BUFFER_ADDR_LO', 'OPAQUE_LO', 'OPAQUE_HI', 'RESERVED_1A', 'RESERVED_1B'}
        actual = set()
        for macro, i, name, value in masks:
            name = 'BUFFER_ADDR_HI' if name == 'ADDR_HI' else name
            actual.add(name)
            mask = one(fw, rf'^#define TCL_ENTRANCE_FROM_PPE_RING_{name}_MASK\s+(0x[0-9a-fA-F]+)\s*$')
            off = one(fw, rf'^#define TCL_ENTRANCE_FROM_PPE_RING_{name}_OFFSET\s+(0x[0-9a-fA-F]+)\s*$')
            assert int(off, 16) == offsets[int(i)], (chip, name, off)
            checks.append(f'_Static_assert(({value}) == {mask}U, "{chip} {macro}");')
        assert expected == actual, (chip, expected ^ actual)
    chips = ('qcn9274_v1', 'qcn9274_v2', 'ipq5332', 'qcn6432', 'ipq5424')
    for chip in chips:
        definitions.append(one(src, rf'^const struct ath12k_hw_regs {chip}_regs = \{{.*?^\}};'))
    # Firmware-independent test stubs, actual config and capacity code.
    c = args.output / 'ppe-ds-hal.c'
    c.write_text(r'''
#include <assert.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <errno.h>
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint32_t __le32;
#define __packed __attribute__((packed))
#define BIT(n) (1U << (n))
#define GENMASK(h,l) ((UINT32_MAX >> (31-(h))) & (UINT32_MAX << (l)))
#define HAL_SRNG_NUM_REG_GRP 2
#define WARN_ON(x) (x)
''' + '\n'.join(definitions) + r'''
struct ath12k_hal { const struct ath12k_hw_regs *regs; struct hal_srng_config *srng_config; };
struct ath12k_base { struct ath12k_hal hal; };
''' + cfg + '\n' + max_entries + '\n' + '\n'.join(checks) + r'''
int main(void) {
    _Static_assert(sizeof(struct hal_tcl_entrance_from_ppe_ring) == 32, "TX stride");
    _Static_assert(sizeof(struct hal_reo_dest_ring) == 32, "RX stride");
    _Static_assert(offsetof(struct hal_tcl_entrance_from_ppe_ring, info0) == 4, "info0");
    _Static_assert(offsetof(struct hal_tcl_entrance_from_ppe_ring, opaque_lo) == 8, "opaque_lo");
    _Static_assert(offsetof(struct hal_tcl_entrance_from_ppe_ring, opaque_hi) == 12, "opaque_hi");
    _Static_assert(offsetof(struct hal_tcl_entrance_from_ppe_ring, info1) == 16, "info1");
    _Static_assert(offsetof(struct hal_tcl_entrance_from_ppe_ring, info2) == 20, "info2");
    _Static_assert(offsetof(struct hal_tcl_entrance_from_ppe_ring, info3) == 24, "info3");
    _Static_assert(offsetof(struct hal_tcl_entrance_from_ppe_ring, info4) == 28, "info4");
    const struct { const struct ath12k_hw_regs *r; u32 tcl; } cases[] = {
        {&qcn9274_v1_regs,0}, {&qcn9274_v2_regs,0xc48}, {&ipq5332_regs,0},
        {&qcn6432_regs,0xc58}, {&ipq5424_regs,0xc58},
    };
    for (unsigned i=0;i<sizeof(cases)/sizeof(*cases);i++) {
        struct hal_srng_config rings[HAL_MAX_RING_TYPES]={0};
        struct ath12k_base ab={.hal={.regs=cases[i].r,.srng_config=rings}};
        ath12k_hal_srng_ppe_config(&ab.hal);
        const struct hal_srng_config *reo=&rings[HAL_REO2PPE],*tcl=&rings[HAL_PPE2TCL];
        if (!cases[i].tcl) {
            assert(!reo->max_rings && !tcl->max_rings);
            assert(ath12k_hal_srng_get_max_entries(&ab,HAL_REO2PPE)==-EOPNOTSUPP);
            assert(ath12k_hal_srng_get_max_entries(&ab,HAL_PPE2TCL)==-EOPNOTSUPP);
            continue;
        }
        assert(reo->start_ring_id==10 && tcl->start_ring_id==30);
        assert(reo->max_rings==1 && tcl->max_rings==1);
        assert(reo->entry_size==8 && tcl->entry_size==8);
        assert(reo->mac_type==ATH12K_HAL_SRNG_UMAC && tcl->mac_type==ATH12K_HAL_SRNG_UMAC);
        assert(reo->ring_dir==HAL_SRNG_DIR_DST && tcl->ring_dir==HAL_SRNG_DIR_SRC);
        assert(reo->reg_start[0]==0xa38938 && reo->reg_start[1]==0xa3b090);
        assert(tcl->reg_start[0]==0xa44000+cases[i].tcl && tcl->reg_start[1]==0xa46038);
        assert(ath12k_hal_srng_get_max_entries(&ab,HAL_REO2PPE)==0xfffff/8);
        assert(ath12k_hal_srng_get_max_entries(&ab,HAL_PPE2TCL)==0xfffff/8);
        for(unsigned j=0;j<HAL_MAX_RING_TYPES;j++)
            if(j!=HAL_REO2PPE && j!=HAL_PPE2TCL) assert(!rings[j].max_rings && !rings[j].entry_size);
    }
    puts("PPE_DS_HAL_PASS chips=5 firmware_abi=2");
}
''')
    obj = c.with_suffix('.o')
    exe = c.with_suffix('')
    subprocess.run(['/usr/local/bin/sccache', '/usr/bin/cc', '-std=gnu11',
                    '-O2', '-Wall', '-Wextra', '-Werror', '-c', str(c),
                    '-o', str(obj)], check=True)
    subprocess.run(['/usr/bin/cc', str(obj), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
