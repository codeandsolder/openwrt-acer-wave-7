#!/usr/bin/env python3
"""Exercise the actual Ethernet TSO transaction with fault-injected DMA and TCL."""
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
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('source', type=Path)
    p.add_argument('output', type=Path)
    a = p.parse_args()
    a.output.mkdir(parents=True, exist_ok=True)
    tx = (a.source / 'wifi7/dp_tx.c').read_text()
    common = (a.source / 'dp_tx.c').read_text()
    dp = (a.source / 'dp.h').read_text()
    hal = (a.source / 'wifi7/hal_desc.h').read_text()
    ring_hal = (a.source / 'hal.c').read_text()
    free_entries = one(ring_hal, r'^int ath12k_hal_srng_src_num_free\(.*?^\}')
    next_entry = one(ring_hal, r'^void \*ath12k_hal_srng_src_get_next_entry\(.*?^\}').replace('ath12k_hal_srng_src_get_next_entry(', 'real_next_entry(')
    constants = '\n'.join(re.findall(r'^#define HAL_TX_MSDU_EXT_(?:TSO_|INFO[01]_)[^\n]+', hal, re.M))
    constants += '\n' + '\n'.join(one(dp, rf'^#define {n}\s+\d+$') for n in ('ATH12K_TX_EXT_SIZE', 'ATH12K_TX_EXT_MAX_FRAGS', 'DP_TCL_DATA_RING_SIZE'))
    structs = '\n'.join(one(hal, rf'^struct {n} \{{.*?^\}};') for n in ('hal_tx_msdu_ext_buffer','hal_tx_msdu_ext_desc'))
    structs += '\n' + '\n'.join(one(dp, rf'^struct {n} \{{.*?^\}};') for n in ('ath12k_tx_tso','ath12k_tx_ext','ath12k_tx_desc_info'))
    layout = tx[tx.index('struct ath12k_wifi7_tso_layout {'):tx.index('\nint ath12k_wifi7_dp_tx(')]
    unmap = one(common, r'^void ath12k_dp_tx_tso_unmap\(.*?^\}')
    retire = one(common, r'^bool ath12k_dp_tx_tso_retire\(.*?^\}')
    reserve = one(common, r'^bool ath12k_dp_tx_assign_buffers\(.*?^\}')
    release = one(common, r'^void ath12k_dp_tx_release_txbuf\(.*?^\}')
    buffer = one(tx, r'^static void\s+ath12k_wifi7_hal_tx_ext_set_buffer\(.*?^\}')
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stddef.h>
#include <errno.h>
#include <arpa/inet.h>
#include <linux/if_ether.h>
#include <linux/ip.h>
#include <linux/ipv6.h>
#include <linux/tcp.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t dma_addr_t, netdev_features_t;
typedef uint32_t __le32;
typedef unsigned refcount_t;
typedef int atomic_t;
#define MAX_SKB_FRAGS 17
#define BIT(n) (UINT32_C(1) << (n))
#define GENMASK(h,l) ((UINT32_MAX >> (31-(h))) & (UINT32_MAX << (l)))
#define ALIGN(x,a) (((x)+(a)-1)&~((a)-1))
#define IS_ALIGNED(x,a) (!((x)&((a)-1)))
#define U16_MAX UINT16_MAX
#define DMA_BIT_MASK(n) ((UINT64_C(1)<<(n))-1)
#define DMA_TO_DEVICE 1
#define GFP_ATOMIC 1
#define min(a,b) ((a)<(b)?(a):(b))
#define lower_32_bits(x) ((u32)(x))
#define upper_32_bits(x) ((u32)((uint64_t)(x)>>32))
#define cpu_to_le32(x) (x)
#define le32_encode_bits(v,m) (((u32)(v)<<__builtin_ctz(m))&(m))
#define field(v,m) (((v)&(m))>>__builtin_ctz(m))
#define unlikely(x) (x)
#define WARN_ON_ONCE(x) (x)
#define TCPHDR_FIN 1
#define TCPHDR_PSH 8
#define TCPHDR_CWR 128
#define SKB_GSO_TCPV4 BIT(0)
#define SKB_GSO_TCPV6 BIT(4)
#define SKB_GSO_TCP_ECN BIT(2)
#define SKB_GSO_TCP_FIXEDID BIT(30)
#define __SKB_GSO_TCP_FIXEDID BIT(3)
#define SKB_GSO_TCP_ACCECN BIT(19)
#define NETIF_F_ALL_TSO UINT64_C(0x1f)
#define NETIF_F_GSO_MASK UINT64_C(0xffff)
#define VLAN_HLEN 4
#define CHECKSUM_PARTIAL 3
#define HAL_TCL_DESC_TYPE_EXT_DESC 1
#define ATH12K_FLAG_CRASH_FLUSH 0
struct vlan_hdr { __be16 h_vlan_TCI, h_vlan_encapsulated_proto; };
static bool eth_type_vlan(__be16 p) {return p==htons(ETH_P_8021Q)||p==htons(ETH_P_8021AD);}
static bool ip_is_fragment(const struct iphdr *ip) {return !!(ntohs(ip->frag_off)&0x3fff);}
static bool is_multicast_ether_addr(const u8 *p) {return p[0]&1;}
struct list_head {struct list_head *next,*prev;};
static void init_list(struct list_head *l){l->next=l->prev=l;}
static void list_move_tail(struct list_head *l,struct list_head *h){l->prev->next=l->next;l->next->prev=l->prev;l->next=h;l->prev=h->prev;h->prev->next=l;h->prev=l;}
#define list_first_entry_or_null(h,t,m) ((h)->next==(h)?NULL:(t *)((char *)(h)->next - offsetof(t,m)))
static void spin_lock_bh(int *l){assert(!*l);*l=1;}
static void spin_unlock_bh(int *l){assert(*l);*l=0;}
static void refcount_set(refcount_t *p,unsigned v){*p=v;}
static bool refcount_dec_and_test(refcount_t *p){assert(*p);return !--*p;}
static void atomic_set(atomic_t *p,int v){*p=v;}
static int atomic_read(const atomic_t *p){return *p;}
static void atomic_add(int v,atomic_t *p){*p+=v;}
typedef struct { unsigned len; dma_addr_t addr; } skb_frag_t;
struct skb_shared_info {unsigned nr_frags,gso_type,gso_size,gso_segs;skb_frag_t frags[MAX_SKB_FRAGS];};
struct sk_buff {unsigned len,headlen; int network,transport,checksum;unsigned csum_offset,ip_summed;bool encapsulation,fraglist,vlan;u8 *data;struct skb_shared_info sh;};
#define skb_shinfo(s) (&(s)->sh)
#define skb_headlen(s) ((s)->headlen)
#define skb_frag_size(f) ((f)->len)
#define skb_is_gso(s) ((s)->sh.gso_size!=0)
#define skb_has_frag_list(s) ((s)->fraglist)
#define skb_vlan_tag_present(s) ((s)->vlan)
#define skb_transport_header_was_set(s) ((s)->transport>=0)
#define skb_network_offset(s) ((s)->network)
#define skb_transport_offset(s) ((s)->transport)
#define skb_checksum_start_offset(s) ((s)->checksum)
struct ieee80211_hw {int dummy;};
static bool ath12k_tx_tso=true;
''' + constants + '\n' + structs + r'''
struct ath12k_base {unsigned long dev_flags;};
struct ath12k_hw_params {bool tcl_ring_retry;unsigned max_tx_ring;};
struct hal_tcl_data_cmd {u32 cookie;dma_addr_t addr;};
struct hal_srng {int lock;u32 *ring_base_vaddr,ring_size,entry_size,start,tp;struct {struct {u32 hp,reap_hp,cached_tp,*tp_addr;} src_ring;} u;struct hal_tcl_data_cmd cmds[512];};
#define lockdep_assert_held(p) assert(*(p))
struct ath12k_hal {struct {u8 rbm_id;} tcl_to_wbm_rbm_map[2];struct hal_srng srng_list[2];};
struct ath12k_dp {struct ath12k_base *ab;struct ath12k_hw_params *hw_params;struct ath12k_hal *hal;void *dev,*tx_ext_pool;
 int tx_desc_lock[4];struct list_head tx_desc_free_list[4],tx_desc_used_list[4];
 struct {struct {u8 ring_id;} tcl_data_ring;bool hp_pending;} tx_ring[2];
 struct {struct {unsigned desc_na[2];} tx_err;unsigned tx_enqueued[2],tx_tso_batches[2],tx_tso_segments[2];} device_stats;
};
struct ath12k_pdev_dp {struct ath12k_dp *dp;atomic_t num_tx_pending;};
struct ath12k_link_vif {int link_stats_lock;struct {unsigned tx_encap_type[4],tx_encrypt_type[4],tx_desc_type[4],tx_enqueued;} link_stats;};
struct ath12k_dp_link_vif {u8 pdev_idx;};
struct hal_tx_info {u8 type,ring_id,rbm_id,encap_type,encrypt_type;unsigned data_len;dma_addr_t paddr;u32 desc_id;};
#define test_bit(n,p) (!!(*(p)&BIT(n)))
static unsigned fail_at, step, allocs, maps, unmaps, published, doorbells, ring_failure_at, ring_steps;
static unsigned dma_shift;
static bool injected(void){return ++step==fail_at;}
static void *kzalloc(size_t n,int flags){(void)flags;if(injected())return NULL;void *p=calloc(1,n);assert(p);++allocs;return p;}
static void *kcalloc(size_t n,size_t size,int flags){return kzalloc(n*size,flags);}
static void kfree(void *p){if(p){assert(allocs);--allocs;free(p);}}
struct alloc_record {void *p;dma_addr_t addr;};
static struct alloc_record blocks[1024];
static unsigned nblocks;
static void *dma_pool_zalloc(void *pool,int flags,dma_addr_t *addr){assert(pool);void *p=kzalloc(sizeof(struct ath12k_tx_ext),flags);if(p){assert(nblocks<1024);*addr=nblocks*4096;blocks[nblocks++]=(struct alloc_record){p,*addr};}return p;}
#define dma_pool_alloc dma_pool_zalloc
static void dma_pool_free(void *pool,void *p,dma_addr_t addr){assert(pool&&p);unsigned i=0;while(i<nblocks&&blocks[i].p!=p)i++;assert(i<nblocks&&blocks[i].addr==addr);blocks[i].p=NULL;kfree(p);}
static void *lookup(dma_addr_t addr){for(unsigned i=0;i<nblocks;i++)if(blocks[i].addr==addr&&blocks[i].p)return blocks[i].p;assert(0);return NULL;}
static struct {dma_addr_t addr;unsigned len;bool active;} mapped[32];
static unsigned nmapped;
static dma_addr_t record_map(dma_addr_t addr,unsigned len){if(injected())return UINT64_MAX;assert(nmapped<32);mapped[nmapped].addr=addr;mapped[nmapped].len=len;mapped[nmapped++].active=true;maps++;return addr;}
static dma_addr_t dma_map_single(void *dev,void *p,unsigned n,int dir){assert(dev&&dir==DMA_TO_DEVICE);return record_map(((uintptr_t)p+dma_shift)&7,n);}
static dma_addr_t skb_frag_dma_map(void *dev,skb_frag_t *f,unsigned off,unsigned n,int dir){assert(dev&&dir==DMA_TO_DEVICE&&!off&&f->len==n);return record_map(f->addr,n);}
#define dma_mapping_error(dev,addr) ((addr)==UINT64_MAX)
static void dma_unmap_single(void *dev,dma_addr_t addr,unsigned len,int dir){assert(dev&&dir==DMA_TO_DEVICE);unsigned i=0;while(i<nmapped&&(!mapped[i].active||mapped[i].addr!=addr||mapped[i].len!=len))i++;assert(i<nmapped);mapped[i].active=false;unmaps++;}
#define dma_unmap_page dma_unmap_single
static void ath12k_hal_srng_access_begin(struct ath12k_base *ab,struct hal_srng *ring){assert(ab&&ring->lock);}
''' + free_entries + '\n' + next_entry + r'''
static void *ath12k_hal_srng_src_get_next_entry(struct ath12k_base *ab,struct hal_srng *ring){if(++ring_steps==ring_failure_at)return NULL;return real_next_entry(ab,ring);}
static void ath12k_wifi7_hal_tx_cmd_desc_setup(struct ath12k_base *ab,struct hal_tcl_data_cmd *cmd,struct hal_tx_info *ti){assert(ab&&ti->data_len==72);cmd->cookie=ti->desc_id;cmd->addr=ti->paddr;}
static struct ath12k_pdev_dp *current;
static unsigned expected_count;
static void ath12k_wifi7_tx_publish(struct ath12k_dp *dp,u8 id,struct hal_srng *ring){assert(ring->lock);doorbells++;if(dp->tx_ring[id].hp_pending){assert(current->num_tx_pending==(int)expected_count);published+=((ring->u.src_ring.hp+ring->ring_size-ring->start)%ring->ring_size)/ring->entry_size;dp->tx_ring[id].hp_pending=false;}}
''' + '\n'.join((buffer, unmap, retire, reserve, release, layout)) + r'''
static unsigned cases;
static unsigned rng=1234567;
static unsigned rnd(void){rng^=rng<<13;rng^=rng>>17;rng^=rng<<5;return rng;}
static void reset(void){assert(!allocs);fail_at=step=maps=unmaps=published=doorbells=nblocks=nmapped=ring_failure_at=ring_steps=0;}
static void make_skb(struct sk_buff *s,u8 *bytes,bool ipv6,unsigned vlan,unsigned options,unsigned payload,unsigned headpayload,unsigned mss,unsigned frag_size){
 memset(s,0,sizeof(*s));memset(bytes,0,256);s->data=bytes;s->network=14+vlan*4;s->transport=s->network+(ipv6?40:20+options*4);s->checksum=s->transport;s->csum_offset=offsetof(struct tcphdr,check);s->ip_summed=CHECKSUM_PARTIAL;
 struct ethhdr *e=(void *)bytes;e->h_dest[0]=2;e->h_proto=htons(vlan?ETH_P_8021Q:ipv6?ETH_P_IPV6:ETH_P_IP);
 for(unsigned i=0;i<vlan;i++){struct vlan_hdr *v=(void *)(bytes+14+4*i);v->h_vlan_encapsulated_proto=htons(i+1<vlan?ETH_P_8021Q:ipv6?ETH_P_IPV6:ETH_P_IP);}
 if(ipv6){struct ipv6hdr *ip=(void *)(bytes+s->network);ip->version=6;ip->nexthdr=IPPROTO_TCP;}else{struct iphdr *ip=(void *)(bytes+s->network);ip->version=4;ip->ihl=5+options;ip->protocol=IPPROTO_TCP;ip->id=htons(65534);}
 struct tcphdr *t=(void *)(bytes+s->transport);t->doff=5+options;t->ack=1;t->cwr=1;t->psh=1;t->fin=1;t->seq=htonl(0xfffffff0);
 unsigned hdr=s->transport+t->doff*4;s->headlen=hdr+headpayload;s->len=hdr+payload;s->sh.gso_type=ipv6?SKB_GSO_TCPV6:SKB_GSO_TCPV4;s->sh.gso_size=mss;s->sh.gso_segs=(payload+mss-1)/mss;
 for(unsigned left=payload-headpayload;left;){unsigned n=min(left,frag_size);unsigned i=s->sh.nr_frags++;assert(i<MAX_SKB_FRAGS);s->sh.frags[i]=(skb_frag_t){n,UINT64_C(0x100000000)+i*4096};left-=n;}
}
static void run_transaction(struct sk_buff *s,struct ath12k_wifi7_tso_layout *l,unsigned failure,unsigned cookies,unsigned cap0,unsigned cap1,unsigned ringfail,bool retry,unsigned badmask){
 reset();fail_at=failure;ring_failure_at=ringfail;
 struct ath12k_base ab={0};struct ath12k_hw_params hw={retry,2};struct ath12k_hal hal={0};struct ath12k_dp dp={.ab=&ab,.hw_params=&hw,.hal=&hal,.dev=&ab,.tx_ext_pool=&ab};
 struct ath12k_pdev_dp pdev={.dp=&dp};struct ath12k_link_vif vif={0};struct ath12k_dp_link_vif link={.pdev_idx=2};struct hal_tx_info ti={.encap_type=2,.encrypt_type=1};
 struct ath12k_tx_desc_info d[512]={0};for(unsigned p=0;p<4;p++){init_list(&dp.tx_desc_free_list[p]);init_list(&dp.tx_desc_used_list[p]);}
 for(unsigned i=0;i<cookies;i++){init_list(&d[i].list);list_move_tail(&d[i].list,&dp.tx_desc_free_list[0]);d[i].desc_id=i;}
 for(unsigned i=0;i<2;i++){
  struct hal_srng *r=&hal.srng_list[i];unsigned capacity=i?cap1:cap0;
  r->ring_base_vaddr=(u32 *)r->cmds;r->entry_size=sizeof(r->cmds[0])/sizeof(u32);r->ring_size=512*r->entry_size;
  r->start=(509+rnd()%3)*r->entry_size;r->u.src_ring.hp=r->u.src_ring.reap_hp=r->start;
  r->tp=(r->start+(capacity+1)*r->entry_size)%r->ring_size;r->u.src_ring.tp_addr=&r->tp;r->u.src_ring.cached_tp=r->tp;
 }dp.tx_ring[1].tcl_data_ring.ring_id=1;current=&pdev;expected_count=l->count;
 bool copied=!IS_ALIGNED((uintptr_t)s->data+l->hdr_len,8);
 bool remap=!copied&&dma_shift;
 bool maphead=!(copied||remap)||s->headlen!=l->hdr_len;
 unsigned alloc_steps=3+(copied||remap)+maphead+remap+s->sh.nr_frags+l->count;
 bool range_ok=true;for(unsigned i=0;i<s->sh.nr_frags;i++)range_ok&=s->sh.frags[i].addr<=DMA_BIT_MASK(40)&&s->sh.frags[i].len-1<=DMA_BIT_MASK(40)-s->sh.frags[i].addr;
 bool success=range_ok&&(!failure||failure>alloc_steps)&&cookies>=l->count&&
    (cap0>=l->count||(retry&&cap1>=l->count))&&(!ringfail||ringfail>l->count);
 int ret=ath12k_wifi7_dp_tx_tso(&pdev,&vif,&link,s,&ti,l,0,0);
 assert(!ret==success);
 if(ret){assert(!published&&!pdev.num_tx_pending&&maps==unmaps&&!allocs);for(unsigned i=0;i<2;i++){assert(hal.srng_list[i].u.src_ring.hp==hal.srng_list[i].start);assert(hal.srng_list[i].u.src_ring.reap_hp==hal.srng_list[i].start);}assert(dp.tx_desc_used_list[0].next==&dp.tx_desc_used_list[0]);for(unsigned i=0;i<cookies;i++)assert(!d[i].skb&&!d[i].ext);}
 else{
  assert(published==l->count&&pdev.num_tx_pending==(int)l->count&&maps==s->sh.nr_frags+maphead+remap&&unmaps==remap);
  unsigned ring=cap0>=l->count?0:1;assert(dp.device_stats.tx_tso_batches[ring]==1&&dp.device_stats.tx_tso_segments[ring]==l->count&&vif.link_stats.tx_enqueued==l->count);
  unsigned off=0, left=s->len-l->hdr_len;dma_addr_t shared_hdr=UINT64_MAX;
  for(unsigned i=0;i<l->count;i++){
   struct hal_tcl_data_cmd *cmd=&hal.srng_list[ring].cmds[(hal.srng_list[ring].start/hal.srng_list[ring].entry_size+i)%512];struct ath12k_tx_ext *ext=lookup(cmd->addr);struct hal_tx_msdu_ext_desc *m=(void *)ext->data;unsigned n=min(left,l->mss),flags=0x99;
   if(i&&!l->accecn)flags&=~128u;if(i+1!=l->count)flags&=~9u;
   assert(m->tso_info0==(1u|(flags<<7)|(0x1ffu<<16)));assert(m->tso_info1==(l->l2_len|((l->hdr_len-l->ip_off+n)<<16)));assert(m->tcp_seq==(u32)(0xfffffff0u+off));assert(m->tso_info3==(u16)(l->ip_id+(l->fixed_id?0:i)));assert(!m->rsvd0[0]&&!m->rsvd0[1]);
   assert(d[cmd->cookie].skb==s&&d[cmd->cookie].ext==ext&&d[cmd->cookie].mac_id==2);
   dma_addr_t hdr=m->buf[0].info0|((dma_addr_t)(m->buf[0].info1&255)<<32);assert(IS_ALIGNED(hdr+l->hdr_len,8));if(i)assert(shared_hdr==hdr);else shared_hdr=hdr;
   assert(field(m->buf[0].info1,HAL_TX_MSDU_EXT_INFO1_BUF_LEN)==l->hdr_len);
   /* Independently locate every byte range in the original mapping list. */
   unsigned sum=0;for(unsigned j=1;j<=5;j++){
    unsigned got=field(m->buf[j].info1,HAL_TX_MSDU_EXT_INFO1_BUF_LEN);
    dma_addr_t addr=m->buf[j].info0|((dma_addr_t)(m->buf[j].info1&255)<<32);
    if(sum==n){assert(!got&&!addr);continue;}
    unsigned absolute=l->hdr_len+off+sum,piece=0,size=s->headlen;
    while(absolute>=size){absolute-=size;assert(piece<s->sh.nr_frags);size=s->sh.frags[piece++].len;}
    assert(got==min(n-sum,size-absolute));assert(addr==mapped[piece-!maphead+remap].addr+absolute);sum+=got;
   }
   assert(sum==n);off+=n;left-=n;
  }
  assert(!left);
  struct ath12k_tx_tso *owner=d[0].ext->tso;
  if(owner->header){unsigned pad=ALIGN(l->hdr_len,8)-l->hdr_len;assert(shared_hdr==owner->header_dma+pad);assert(!memcmp((u8 *)owner->header+pad,s->data,l->hdr_len));}
  else assert(shared_hdr==owner->head_dma);
  unsigned order[512];for(unsigned i=0;i<l->count;i++)order[i]=i;for(unsigned i=l->count;i>1;i--){unsigned j=rnd()%i,tmp=order[i-1];order[i-1]=order[j];order[j]=tmp;}
  bool expected=true;for(unsigned i=0;i<l->count;i++){unsigned k=order[i];bool ok=!(badmask&BIT(k%32)),batch_ok=false;expected&=ok;assert(ath12k_dp_tx_tso_retire(&dp,s,d[k].ext,ok,&batch_ok)==(i+1==l->count));--pdev.num_tx_pending;if(i+1<l->count)assert(unmaps==remap);else assert(batch_ok==expected&&unmaps==maps&&!allocs);}
  assert(!pdev.num_tx_pending);
 }
 cases++;
}
int main(void){
 _Static_assert(sizeof(struct hal_tx_msdu_ext_desc)==72,"descriptor size");_Static_assert(offsetof(struct hal_tx_msdu_ext_desc,buf)==24,"buffer offset");
 _Alignas(8) u8 bytes[512];struct sk_buff s;struct ath12k_wifi7_tso_layout l;
 for(unsigned ip=0;ip<2;ip++)for(unsigned vl=0;vl<3;vl++)for(unsigned opt=0;opt<=3;opt++)for(unsigned align=0;align<8;align++)for(unsigned hp=0;hp<=64;hp+=16)for(unsigned fixed=0;fixed<2;fixed++)for(unsigned ace=0;ace<2;ace++){
  make_skb(&s,bytes+align,ip,vl,opt,4310,hp,1460,1200);if(fixed&&!ip)s.sh.gso_type|=SKB_GSO_TCP_FIXEDID;if(ace)s.sh.gso_type|=SKB_GSO_TCP_ACCECN;
  assert(ath12k_wifi7_tso_layout(&s,&l));assert(l.count==3&&l.seq==0xfffffff0u&&l.flags==0x99&&l.fixed_id==(ip||fixed)&&l.accecn==!!ace);
  run_transaction(&s,&l,0,8,8,8,0,true,rnd()&7);
 }
 for(unsigned align=0;align<8;align++){
  make_skb(&s,bytes+align,false,0,0,4310,64,1460,1200);assert(ath12k_wifi7_tso_layout(&s,&l));
  for(unsigned fail=1;fail<=20;fail++)run_transaction(&s,&l,fail,8,8,8,0,true,0);
  for(unsigned cookie=0;cookie<=5;cookie++)for(unsigned cap0=0;cap0<=5;cap0++)for(unsigned cap1=0;cap1<=5;cap1++)for(unsigned retry=0;retry<2;retry++)for(unsigned rf=0;rf<=3;rf++)run_transaction(&s,&l,0,cookie,cap0,cap1,rf,retry,0);
 }
 /* IOMMU/bounce alignment can differ from virtual alignment. */
 for(dma_shift=1;dma_shift<8;dma_shift++)for(unsigned align=0;align<8;align++)for(unsigned hp=0;hp<=64;hp+=64){
  make_skb(&s,bytes+align,false,0,0,4310,hp,1460,1200);assert(ath12k_wifi7_tso_layout(&s,&l));
  for(unsigned failure=0;failure<=20;failure++)run_transaction(&s,&l,failure,8,8,8,0,true,0);
 }
 dma_shift=0;
 /* Exercise randomized geometry independently of the fixed test packet. */
 for(unsigned i=0;i<2000;i++){
  unsigned size=1+rnd()%20000,mss=1+rnd()%1460,frag_size=1+size/12+rnd()%2000,head=rnd()%min(size+1,64u);
  make_skb(&s,bytes+(rnd()%8),rnd()&1,rnd()%3,rnd()%4,size,head,mss,frag_size);
  bool expected=s.sh.gso_segs<DP_TCL_DATA_RING_SIZE;
  unsigned hdr=s.transport+((struct tcphdr *)(s.data+s.transport))->doff*4;
  for(unsigned off=0;off<size&&expected;off+=mss){unsigned len=min(size-off,mss),start=hdr+off,end=start+len,at=0,slices=0;
   for(unsigned j=0;j<=s.sh.nr_frags;j++){unsigned sz=j?s.sh.frags[j-1].len:s.headlen;if(at<end&&at+sz>start)slices++;at+=sz;}
   expected=slices<=ATH12K_TX_EXT_MAX_FRAGS;
  }
  assert(ath12k_wifi7_tso_layout(&s,&l)==expected);
  if(expected)run_transaction(&s,&l,0,511,511,511,0,true,rnd());
 }
 /* Entire ring capacity, wraparound, and physical address zero/overflow. */
 make_skb(&s,bytes,false,0,0,511,0,1,511);assert(ath12k_wifi7_tso_layout(&s,&l));assert(l.count==511);s.sh.frags[0].addr=0;
 run_transaction(&s,&l,0,511,511,511,0,true,0);
 s.sh.frags[0].addr=DMA_BIT_MASK(40)-10;run_transaction(&s,&l,0,511,511,511,0,true,0);
 s.sh.frags[0].addr=DMA_BIT_MASK(40)+1;run_transaction(&s,&l,0,511,511,511,0,true,0);
 make_skb(&s,bytes,false,0,0,512,0,1,512);assert(!ath12k_wifi7_tso_layout(&s,&l));
 /* Geometry that needs six payload slices must never reach DMA. */
 make_skb(&s,bytes,false,0,0,1500,0,1500,250);assert(!ath12k_wifi7_tso_layout(&s,&l));
 assert(ath12k_wifi7_encap_features_check(NULL,&s,NETIF_F_ALL_TSO|BIT(20))==BIT(20));
 make_skb(&s,bytes,false,0,0,1500,0,1500,500);assert(ath12k_wifi7_tso_layout(&s,&l));assert(ath12k_wifi7_encap_features_check(NULL,&s,NETIF_F_ALL_TSO)==NETIF_F_ALL_TSO);ath12k_tx_tso=false;assert(!ath12k_wifi7_encap_features_check(NULL,&s,NETIF_F_ALL_TSO));ath12k_tx_tso=true;
 s.vlan=true;assert(!ath12k_wifi7_tso_layout(&s,&l));s.vlan=false;s.encapsulation=true;assert(!ath12k_wifi7_tso_layout(&s,&l));s.encapsulation=false;s.fraglist=true;assert(!ath12k_wifi7_tso_layout(&s,&l));s.fraglist=false;s.sh.gso_segs++;assert(!ath12k_wifi7_tso_layout(&s,&l));
 printf("TX_TSO_TRANSACTION_PASS cases=%u\n",cases);
}
'''
    c = a.output / 'tx-tso.c'
    obj = a.output / 'tx-tso.o'
    exe = a.output / 'tx-tso'
    c.write_text(code)
    subprocess.run(['/usr/local/bin/sccache', 'cc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror', '-Wno-sign-compare', '-Wno-unused-parameter', '-Wno-misleading-indentation', '-c', str(c), '-o', str(obj)], check=True)
    subprocess.run(['cc', str(obj), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
