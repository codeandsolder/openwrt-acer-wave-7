#!/usr/bin/env python3
"""Exercise the actual six-buffer HAL encoder, eligibility and DMA ownership."""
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
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    root = args.source
    tx = (root / 'wifi7/dp_tx.c').read_text()
    common = (root / 'dp_tx.c').read_text()
    desc = (root / 'wifi7/hal_desc.h').read_text()
    core = (root / 'dp.h').read_text()
    defines = '\n'.join(re.findall(r'^#define HAL_TX_MSDU_EXT_INFO[01]_[^\n]+', desc, re.M))
    defines += '\n' + one(core, r'^#define ATH12K_TX_EXT_MAX_FRAGS [0-9]+$')
    structs = '\n'.join(one(desc, rf'^struct {name} \{{.*?^\}};') for name in
                        ('hal_tx_msdu_ext_buffer', 'hal_tx_msdu_ext_desc'))
    ext_cb = one(core, r'^struct ath12k_tx_ext \{.*?^\};')
    defines += '\n' + one(core, r'^#define ATH12K_TX_EXT_SIZE [0-9]+$')
    helpers = '\n'.join(one(tx, rf'^static (?:void|bool)\s+{name}\(.*?^\}}') for name in
                        ('ath12k_wifi7_hal_tx_ext_set_buffer',
                         'ath12k_wifi7_hal_tx_cmd_ext_desc_setup',
                         'ath12k_wifi7_tx_sg_eligible'))
    helpers += '\n' + '\n'.join(one(common, rf'^void {name}\(.*?^\}}') for name in
                                  ('ath12k_dp_tx_unmap',))
    prepare = one(tx, r'^\tif \(msdu_ext_desc \|\| sg\) \{.*?^\t\}')
    metadata = one(tx, r'^static void\s+ath12k_wifi7_dp_prepare_htt_metadata\(.*?^\}')
    defines += '\n' + '\n'.join(re.findall(r'^#define HAL_TX_MSDU_METADATA_INFO0_[^\n]+', desc, re.M))
    structs += '\n' + one(desc, r'^struct hal_tx_msdu_metadata \{.*?^\} __packed;')
    submit = one(tx, r'^int ath12k_wifi7_dp_tx\(.*?^\}')
    assert submit.index('skb_linearize(skb)') < submit.index('ath12k_dp_tx_assign_buffer(')
    assert submit.index('dma_pool_zalloc(') < submit.index('skb_frag_dma_map(') < submit.index('tcl_ring_sel:')
    assert submit.index('ti.paddr = ext->paddr;') < submit.index('tcl_ring_sel:')
    assert submit.index('tx_desc->ext = ext;') < submit.index('atomic_inc(&dp_pdev->num_tx_pending);')
    assert 'ath12k_dp_tx_unmap(dp, skb, ext);' in submit
    assert 'ath12k_dp_tx_unmap(dp, skb, tx_desc_info->ext);' in (root / 'dp.c').read_text()
    assert 'ath12k_dp_tx_unmap(dp, skb, params->ext);' in tx
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stddef.h>
#include <errno.h>
typedef uint32_t __le32;
typedef uint8_t u8;
typedef uint64_t dma_addr_t;
#define BIT(n) (1u << (n))
#define GENMASK(h,l) ((UINT32_MAX >> (31-(h))) & (UINT32_MAX << (l)))
#define BUILD_BUG_ON(x) _Static_assert(!(x), "layout")
#define lower_32_bits(x) ((uint32_t)(x))
#define upper_32_bits(x) ((uint32_t)((uint64_t)(x) >> 32))
#define DMA_TO_DEVICE 1
#define U16_MAX UINT16_MAX
#define ETH_HLEN 14
#define __packed __attribute__((packed))
#define ALIGN(x,a) (((x)+(a)-1)&~((a)-1))
#define HTT_META_DATA_ALIGNMENT 8
#define GFP_ATOMIC 1
#define HAL_TCL_DESC_TYPE_EXT_DESC 1
#define ATH12K_FLAG_RAW_MODE 0
#define ATH12K_SKB_HW_80211_ENCAP BIT(1)
#define HAL_TCL_ENCAP_TYPE_ETHERNET 2
#define test_bit(bit,ptr) (!!(*(ptr)&BIT(bit)))
static uint32_t le32_encode_bits(uint32_t v,uint32_t m){return (v<<__builtin_ctz(m))&m;}
''' + defines + '\n' + structs + '\n' + ext_cb + r'''
struct ath12k_skb_cb { dma_addr_t paddr; unsigned flags; };
typedef struct { unsigned len; dma_addr_t addr; } skb_frag_t;
struct skb_shared_info { unsigned nr_frags; skb_frag_t frags[8]; };
struct sk_buff {
    unsigned len, headlen;
    bool frag_list;
    struct skb_shared_info shinfo;
    struct ath12k_skb_cb cb;
};
#define skb_shinfo(s) (&(s)->shinfo)
#define skb_headlen(s) ((s)->headlen)
#define skb_has_frag_list(s) ((s)->frag_list)
#define skb_frag_size(f) ((f)->len)
#define ATH12K_SKB_CB(s) (&(s)->cb)
struct ath12k_hw_params { bool supports_tx_sg; unsigned iova_mask; };
struct ath12k_base { unsigned dev_flags; };
struct ath12k_dp { struct ath12k_hw_params *hw_params; struct ath12k_base *ab; void *dev, *tx_ext_pool; };
struct ath12k_dp_vif { unsigned tx_encap_type; };
struct hal_tx_info { dma_addr_t paddr; unsigned data_len, encap_type, encrypt_type, type; };
static struct sk_buff *payload;
static unsigned maps, fail_at, page_unmaps, head_unmaps, frees, allocations;
static bool pool_ok;
static dma_addr_t pool_dma;
static struct ath12k_tx_ext block;
static void *dma_pool_zalloc(void *pool,int flags,dma_addr_t *addr){
    assert(pool&&flags==GFP_ATOMIC);allocations++;
    if(!pool_ok)return NULL;
    *addr=pool_dma;memset(&block,0,sizeof(block));return &block;
}
static void dma_pool_free(void *pool,void *vaddr,dma_addr_t addr){
    assert(pool&&vaddr==&block&&addr==pool_dma&&!frees);frees++;
}
static dma_addr_t skb_frag_dma_map(void *dev, skb_frag_t *frag,unsigned off,unsigned len,int dir) {
    assert(dev&&dir==DMA_TO_DEVICE&&!off&&len==frag->len);
    assert(frag==&payload->shinfo.frags[maps]);
    return maps++==fail_at?UINT64_MAX:frag->addr;
}
#define dma_mapping_error(dev,addr) ((void)(dev),(addr)==UINT64_MAX)
static void dma_unmap_page(void *dev,dma_addr_t addr,unsigned len,int dir) {
    assert(dev&&dir==DMA_TO_DEVICE&&page_unmaps<payload->shinfo.nr_frags);
    skb_frag_t *f=&payload->shinfo.frags[page_unmaps++];
    assert(addr==f->addr&&len==f->len&&!frees);
}
static void dma_unmap_single(void *dev,dma_addr_t addr,unsigned len,int dir) {
    assert(dev&&dir==DMA_TO_DEVICE&&!frees);
    assert(len==payload->headlen&&addr==payload->cb.paddr);++head_unmaps;
}
''' + helpers + '\n' + metadata + r'''
static int map_and_retire(struct ath12k_dp *dp,struct sk_buff *skb,
                          bool sg,bool add_htt_metadata,bool ring_ok)
{
    struct ath12k_tx_ext *ext=NULL;
    struct hal_tx_info ti={.paddr=skb->cb.paddr,.data_len=skb->headlen,.encap_type=2,.encrypt_type=7};
    struct hal_tx_msdu_ext_desc *msg;
    bool msdu_ext_desc=!sg;
    int ret=0;
''' + prepare + r'''
    assert(ti.paddr==pool_dma&&ti.type==HAL_TCL_DESC_TYPE_EXT_DESC);
    assert(ti.data_len==sizeof(*msg)+(add_htt_metadata?32:0));
    if(!ring_ok){ret=-ENOMEM;goto fail_unmap_dma;}
fail_unmap_dma:
    ath12k_dp_tx_unmap(dp,skb,ext);
    return ret;
}
int main(void)
{
    _Static_assert(sizeof(struct hal_tx_msdu_ext_desc)==72,"size");
    _Static_assert(offsetof(struct hal_tx_msdu_ext_desc,buf)==24,"offset");
    _Static_assert(sizeof(struct hal_tx_msdu_ext_buffer)==8,"stride");
    struct ath12k_hw_params hw={0};
    struct ath12k_base ab={0};
    struct ath12k_dp dp={.hw_params=&hw,.ab=&ab,.dev=&dp,.tx_ext_pool=&dp};
    struct ath12k_dp_vif vif={0};
    unsigned eligibility=0,mapping=0,encoding=0;
    for(unsigned flags=0;flags<64;flags++)
    for(unsigned nr=0;nr<=7;nr++)
    for(unsigned head=0;head<4;head++)
    for(unsigned frag=0;frag<4;frag++){
        unsigned heads[]={0,13,14,65536}, lens[]={0,1,65535,65536};
        struct sk_buff s={.headlen=heads[head],.frag_list=!!(flags&16),.shinfo={.nr_frags=nr}};
        for(unsigned i=0;i<nr;i++)s.shinfo.frags[i].len=lens[frag];
        hw.supports_tx_sg=!!(flags&1);hw.iova_mask=!!(flags&2);
        ab.dev_flags=(flags&4)?BIT(ATH12K_FLAG_RAW_MODE):0;
        s.cb.flags=(flags&8)?ATH12K_SKB_HW_80211_ENCAP:0;
        vif.tx_encap_type=(flags&32)?2:1;
        bool expected=flags==41&&nr&&nr<=5&&head==2&&(frag==1||frag==2);
        assert(ath12k_wifi7_tx_sg_eligible(&dp,&vif,&s)==expected);
        ++eligibility;
    }
    for(unsigned high=0;high<256;high++)
    for(unsigned len=1;len<=65535;len+=257)
    for(unsigned override=0;override<2;override++){
        struct hal_tx_msdu_ext_desc d={0};
        struct hal_tx_info ti={.paddr=((uint64_t)high<<32)|UINT32_C(0xa9876543),.data_len=len,.encap_type=2,.encrypt_type=7};
        ath12k_wifi7_hal_tx_cmd_ext_desc_setup(&d,&ti,override);
        assert(d.buf[0].info0==UINT32_C(0xa9876543));
        assert(d.buf[0].info1==(high|(len<<16)|(override?0x3d00:0)));
        for(unsigned i=1;i<=5;i++)assert(!d.buf[i].info0&&!d.buf[i].info1);
        ++encoding;
    }
    for(unsigned nr=1;nr<=5;nr++)
    for(unsigned zero=0;zero<=nr+1;zero++)
    for(unsigned fail=0;fail<=nr;fail++)
    for(unsigned ext_ok=0;ext_ok<2;ext_ok++)
    for(unsigned ring_ok=0;ring_ok<2;ring_ok++){
        struct sk_buff data={.headlen=64,.cb={.paddr=zero==0?0:0x1000},.shinfo={.nr_frags=nr}};
        pool_dma=zero==nr+1?0:0x2000;
        for(unsigned i=0;i<nr;i++){
            data.shinfo.frags[i]=(skb_frag_t){.len=1514+i,.addr=zero==i+1?0:((uint64_t)(0x80+i)<<32)|(0x3000+i*4096)};
        }
        payload=&data;maps=page_unmaps=head_unmaps=frees=allocations=0;fail_at=fail;pool_ok=ext_ok;
        memset(&block,0,sizeof(block));
        bool success=fail==nr&&ext_ok&&ring_ok;
        assert((map_and_retire(&dp,&data,true,false,ring_ok)==0)==success);
        assert(allocations==1&&maps==(ext_ok?(fail<nr?fail+1:nr):0)&&page_unmaps==(ext_ok?fail:0)&&head_unmaps==1&&frees==ext_ok);
        for(unsigned i=0;i<(ext_ok?fail:0);i++){
            skb_frag_t *f=&data.shinfo.frags[i];
            assert(((struct hal_tx_msdu_ext_desc *)block.data)->buf[i+1].info0==lower_32_bits(f->addr));
            assert(((struct hal_tx_msdu_ext_desc *)block.data)->buf[i+1].info1==(upper_32_bits(f->addr)|(f->len<<16)));
        }
        for(unsigned i=ext_ok?fail:0;i<5;i++)assert(!((struct hal_tx_msdu_ext_desc *)block.data)->buf[i+1].info0&&!((struct hal_tx_msdu_ext_desc *)block.data)->buf[i+1].info1);
        ++mapping;
    }
    for(unsigned meta=0;meta<2;meta++)
    for(unsigned alloc=0;alloc<2;alloc++)
    for(unsigned ring=0;ring<2;ring++)
    for(unsigned zero=0;zero<2;zero++){
        struct sk_buff data={.headlen=64,.cb={.paddr=zero?0:0x1000}};
        pool_dma=zero?0x2000:0;pool_ok=alloc;
        payload=&data;maps=page_unmaps=head_unmaps=frees=allocations=0;
        memset(&block,0,sizeof(block));
        assert((map_and_retire(&dp,&data,false,meta,ring)==0)==(alloc&&ring));
        assert(allocations==1&&maps==0&&page_unmaps==0&&head_unmaps==1&&frees==alloc);
        if(alloc){
            assert(((struct hal_tx_msdu_ext_desc *)block.data)->buf[0].info0==lower_32_bits(data.cb.paddr));
            assert(((struct hal_tx_msdu_ext_desc *)block.data)->buf[0].info1==(64u<<16|0x3d00));
            struct hal_tx_msdu_metadata *m=(void *)(block.data+72);
            assert(m->info0==(meta?HAL_TX_MSDU_METADATA_INFO0_ENCRYPT_FLAG|HAL_TX_MSDU_METADATA_INFO0_HOST_TX_DESC_POOL:0));
            for(unsigned i=76;i<104;i++)assert(!block.data[i]);
        }
        mapping++;
    }
    printf("TX_SG_PASS eligibility=%u encoding=%u mapping=%u\n",eligibility,encoding,mapping);
}
'''
    c = args.output / 'tx-sg.c'
    obj = args.output / 'tx-sg.o'
    exe = args.output / 'tx-sg'
    c.write_text(code)
    subprocess.run(['/usr/local/bin/sccache', 'cc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
                    '-c', str(c), '-o', str(obj)], check=True)
    subprocess.run(['cc', str(obj), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
