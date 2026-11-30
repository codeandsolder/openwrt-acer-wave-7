#!/usr/bin/env python3
"""Replay actual PPE RSS programming and readback against a register-map fixture."""
import argparse
import importlib.util
from pathlib import Path
import re
import subprocess


def one(text, pattern):
    matches = re.findall(pattern, text, re.M | re.S)
    if len(matches) != 1:
        raise ValueError(f'expected unique source: {pattern}')
    return matches[0]


def fn(text, name):
    return one(text, rf'^(?:static )?(?:int|void) {name}\([^;]*?\)\n\{{.*?^\}}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    a = parser.parse_args()
    ppe = a.source / 'drivers/net/ethernet/qualcomm/ppe'
    regs = (ppe/'ppe_regs.h').read_text()
    cfg_h = (ppe/'ppe_config.h').read_text()
    cfg = (ppe/'ppe_config.c').read_text()
    edma = (ppe/'edma_cfg_rx.c').read_text()
    edma_h = (ppe/'edma_cfg_rx.h').read_text()
    rx_h = (ppe/'edma_rx.h').read_text()
    macros = re.findall(r'^#define (?:PPE_RSS_HASH_\w+|PPE_UCAST_HASH_MAP_TBL_\w+|EDMA_RX_RING_ID_QUEUE[0-3]_MASK|EDMA_BASE_OFFSET)[ \t]+[^\n]+$', regs, re.M)
    macros += re.findall(r'^#define (?:PPE_RSS_HASH_\w+|PPE_QUEUE_HASH_NUM)[ \t]+[^\n]+$', cfg_h, re.M)
    macros += re.findall(r'^#define EDMA_(?:RX_QUEUE_START|MAX_PRI_PER_CORE|MAX_CORE|RX_RING_ID_MASK)[ \t]+[^\n]+$', rx_h, re.M)
    macros += re.findall(r'^#define EDMA_(?:QID2RID_NUM_PER_REG|QID2RID_TABLE_MEM\(q\))[ \t]+[^\n]+$', edma_h, re.M)
    macros += [one(edma, r'^#define EDMA_QUEUE_OFFSET[^\n]+'),
               one(edma, r'^#define EDMA_CPU_PORT_QUEUE_MAX[^\n]+\n[^\n]+')]
    body = '\n'.join(macros)
    body += '\n'+one(cfg_h,r'^struct ppe_rss_hash_cfg \{.*?^\};')
    body += '\n'+one(rx_h,r'^struct edma_rxdesc_stats \{.*?^\};')
    body += r'''
struct edma_rxdesc_ring { struct edma_rxdesc_stats rxdesc_stats; u32 ring_id; };
struct edma_ring_info { u32 ring_start,num_rings; };
struct edma_hw_info { struct edma_ring_info *rx; };
struct edma_context {
    struct ppe_device *ppe_dev;
    struct edma_hw_info *hw_info;
    struct edma_rxdesc_ring *rx_rings;
};
static struct edma_context *edma_ctx;
static unsigned edma_cfg_rx_rps_bitmap_cores=15;
enum { PPE_QUEUE_OFFSET_BY_HASH, PPE_RES_MCAST };
typedef struct {unsigned bits[1];} cpumask_t;
#define for_each_cpu(cpu,mask) for((cpu)=0;(cpu)<4;(cpu)++) if((mask)->bits[0]&BIT(cpu))
static unsigned num_possible_cpus(void){return 4;}
static int ppe_edma_queue_resource_get(struct ppe_device *dev,int type,u32 *start,u32 *end){
    assert(dev&&type==PPE_RES_MCAST);*start=256;*end=263;return 0;
}
'''
    for name in ('ppe_rss_hash_ipv4_config','ppe_rss_hash_ipv6_config',
                 'ppe_rss_hash_config_set','ppe_rss_hash_init','ppe_queue_ucast_offset_hash_set'):
        body += '\n'+fn(cfg,name)
    body += r'''
static int ppe_edma_queue_offset_config(struct ppe_device *dev,int type,u32 hash,u32 off){
    assert(type==PPE_QUEUE_OFFSET_BY_HASH);
    return ppe_queue_ucast_offset_hash_set(dev,0,hash,off);
}
'''
    for name in ('edma_cfg_rx_qid_to_rx_desc_ring_mapping','edma_cfg_rx_rps_hash_map'):
        body += '\n'+fn(edma,name)
    body += '\n'+fn((ppe/'ppe_debugfs.c').read_text(),'ppe_lab_rss_show')
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdarg.h>
#include <errno.h>
#include <string.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef unsigned long long u64;
#define BIT(n) (1u<<(n))
#define GENMASK(h,l) ((UINT32_MAX<<(l))&(UINT32_MAX>>(31-(h))))
#define FIELD_PREP(mask,val) ((u32)((val)<<__builtin_ctz(mask))&(mask))
#define ARRAY_SIZE(x) (sizeof(x)/sizeof((x)[0]))
#define READ_ONCE(v) (v)
#define pr_debug(...) ((void)0)
#define pr_err(...) ((void)0)
struct u64_stats_sync { unsigned unused; };
static unsigned u64_stats_fetch_begin(const struct u64_stats_sync *s){(void)s;return 0;}
static bool u64_stats_fetch_retry(const struct u64_stats_sync *s,unsigned start){(void)s;assert(start==0);return false;}
struct reg {u32 addr,val;};
struct regmap {struct reg values[320];unsigned count,reads,writes;int read_fail,write_fail;};
struct ppe_device {struct regmap *regmap;};
struct seq_file {void *private;bool emit;unsigned lines;};
static void seq_printf(struct seq_file *seq,const char *fmt,...){
    seq->lines++;
    if(seq->emit){va_list args;va_start(args,fmt);vprintf(fmt,args);va_end(args);}
}
static int regmap_write(struct regmap *m,u32 addr,u32 val){
    if((int)m->writes++==m->write_fail)return -EIO;
    for(unsigned i=0;i<m->count;i++)if(m->values[i].addr==addr){m->values[i].val=val;return 0;}
    assert(m->count<ARRAY_SIZE(m->values));
    m->values[m->count++]=(struct reg){addr,val};return 0;
}
static int regmap_update_bits(struct regmap *m,u32 addr,u32 mask,u32 val){
    // Reserved high bits must not leak into the readback witness.
    u32 old=0x80000000;
    for(unsigned i=0;i<m->count;i++)if(m->values[i].addr==addr)old=m->values[i].val;
    return regmap_write(m,addr,(old&~mask)|(val&mask));
}
static int regmap_read(struct regmap *m,u32 addr,u32 *val){
    if((int)m->reads++==m->read_fail)return -EIO;
    for(unsigned i=0;i<m->count;i++)if(m->values[i].addr==addr){*val=m->values[i].val;return 0;}
    return -EINVAL;
}
''' + body + r'''
int main(void){
    struct regmap m={.read_fail=-1,.write_fail=-1};
    struct ppe_device dev={.regmap=&m};
    struct edma_ring_info info={.ring_start=12,.num_rings=4};
    struct edma_hw_info hw={.rx=&info};
    struct edma_rxdesc_ring rings[4]={0};
    static struct edma_context ctx;
    ctx=(struct edma_context){.ppe_dev=&dev,.hw_info=&hw,.rx_rings=rings};
    struct seq_file seq={.private=&dev,.emit=true};
    edma_ctx=&ctx;
    for(unsigned i=0;i<4;i++){
        rings[i].ring_id=12+i;
        rings[i].rxdesc_stats.lab_descriptors=UINT64_C(0x100000000)+i;
        rings[i].rxdesc_stats.lab_reaps=UINT64_C(0x10000000)+i;
    }
    assert(ppe_rss_hash_init(&dev)==0);
    unsigned seed_writes=m.writes;
    assert(seed_writes==30);
    assert(edma_cfg_rx_rps_hash_map()==0);
    edma_cfg_rx_qid_to_rx_desc_ring_mapping();
    assert(ppe_lab_rss_show(&seq,NULL)==0);
    assert(seq.lines==298&&m.reads==294);
    seq.emit=false;
    for(int fail=0;fail<294;fail++){
        m.reads=0;m.read_fail=fail;seq.lines=0;
        assert(ppe_lab_rss_show(&seq,NULL)==-EIO);
        assert(m.reads==(unsigned)(fail+1)&&seq.lines==(unsigned)fail);
    }
    edma_ctx=NULL;seq.lines=0;
    assert(ppe_lab_rss_show(&seq,NULL)==-ENODEV&&seq.lines==0);
    edma_ctx=&ctx;
    for(unsigned fail=0;fail<seed_writes;fail++){
        m.count=0;m.writes=0;m.write_fail=(int)fail;
        assert(ppe_rss_hash_init(&dev)==-EIO);
        assert(m.writes==fail+1);
    }
    return 0;
}
'''
    a.output.mkdir(parents=True,exist_ok=True)
    src,obj,exe=(a.output/name for name in ('fixture.c','fixture.o','fixture'))
    src.write_text(code)
    subprocess.run(['/usr/local/bin/sccache','cc','-std=gnu11','-O2','-Wall','-Wextra',
                    '-Werror','-Wno-unused-parameter','-Wno-sign-compare','-c',str(src),'-o',str(obj)],check=True)
    subprocess.run(['cc',str(obj),'-o',str(exe)],check=True)
    lines=subprocess.check_output([str(exe)],text=True).splitlines()
    spec=importlib.util.spec_from_file_location('ppe',Path(__file__).with_name('ppe-rss.py'))
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    got=module.parse(lines)
    assert got['identity']['seed']=='106fa778'
    for i in range(4):
        assert got['rings'][12+i]==dict(descriptors=0x100000000+i,reaps=0x10000000+i)
    print('PPE_RSS_SOURCE_PASS actual register program/readback, 294 read failures, 30 seed write failures')


if __name__=='__main__':
    main()
