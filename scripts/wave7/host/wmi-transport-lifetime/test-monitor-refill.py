#!/usr/bin/env python3
"""Exercise real monitor refill, destination retirement and retry functions."""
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
    root = args.source / 'drivers/net/wireless/ath/ath12k'
    mon = (root / 'dp_mon.c').read_text()
    wifi = (root / 'wifi7/dp_mon.c').read_text()
    ring = one((root / 'dp.h').read_text(), r'^struct dp_rxdma_mon_ring \{.*?^\};')
    refill = one(mon, r'^#define ATH12K_MON_REFILL_RETRY_MS.*?^void ath12k_dp_mon_buf_stop\(.*?^\}')
    poll = one(wifi, r'^static int\nath12k_wifi7_dp_mon_srng_process\(.*?^\}')
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <stddef.h>
#include <string.h>
#include <errno.h>
typedef uint8_t u8;
typedef uint32_t u32;
typedef uint64_t u64;
typedef uintptr_t dma_addr_t;
typedef int spinlock_t;
#define unlikely(x) (x)
#define likely(x) (x)
#define WARN_ON_ONCE(x) (x)
#define min(a,b) ((a)<(b)?(a):(b))
#define min_t(t,a,b) min((t)(a),(t)(b))
#define max_t(t,a,b) ((t)(a)>(t)(b)?(t)(a):(t)(b))
#define PTR_ALIGN(p,a) ((__typeof__(p))(((uintptr_t)(p)+(a)-1)&~((uintptr_t)(a)-1)))
#define lower_32_bits(x) ((u32)(x))
#define upper_32_bits(x) ((u32)((u64)(x)>>32))
#define cpu_to_le32(x) (x)
#define cpu_to_le64(x) (x)
#define le32_to_cpu(x) (x)
#define u32_encode_bits(x,m) (((x)<<__builtin_ctz(m))&(m))
#define u32_get_bits(x,m) (((x)&(m))>>__builtin_ctz(m))
#define DP_RXDMA_BUF_COOKIE_BUF_ID 0x3ffffu
#define DP_RX_BUFFER_SIZE 2048
#define DP_RX_BUFFER_ALIGN_SIZE 128
#define NAPI_POLL_WEIGHT 64
#define GFP_ATOMIC 0
#define DMA_FROM_DEVICE 1
#define ATH12K_FLAG_CRASH_FLUSH 0
#define test_bit(n,p) (!!(*(p)&(1ul<<(n))))
#define EXPORT_SYMBOL(x)
#define HAL_MON_DEST_INFO0_EMPTY_DESC (1u<<19)
#define HAL_MON_DEST_INFO0_END_REASON (3u<<16)
#define HAL_MON_DEST_INFO0_END_OFFSET 0xfffu
#define HAL_MON_FLUSH_DETECTED 1
#define HAL_MON_END_OF_PPDU 2
#define HAL_MON_PPDU_TRUNCATED 3
#define HAL_RX_MON_STATUS_PPDU_DONE 1
#define HAL_INVALID_PEERID 65535
#define HAL_AST_IDX_INVALID 65535
#define HAL_RX_RECEPTION_TYPE_SU 0
#define ATH12K_DBG_DATA 0
#define ath12k_warn(...) ((void)0)
#define ath12k_dbg(...) ((void)0)
#define rcu_read_lock() ((void)0)
#define rcu_read_unlock() ((void)0)
#define container_of(p,t,m) ((t *)((char *)(p)-offsetof(t,m)))
struct work_struct {int unused;};
struct delayed_work {struct work_struct work;void (*fn)(struct work_struct *);bool queued;};
#define to_delayed_work(p) container_of(p,struct delayed_work,work)
#define INIT_DELAYED_WORK(w,f) (*(w)=(struct delayed_work){.fn=f})
#define msecs_to_jiffies(x) (x)
struct ath12k_skb_rxcb {dma_addr_t paddr;bool is_end_of_ppdu,pool_mapped,is_frag;};
struct sk_buff {
    unsigned char mem[DP_RX_BUFFER_SIZE+DP_RX_BUFFER_ALIGN_SIZE+1];
    unsigned char *data,*end;
    unsigned len;
    bool mapped;
    struct ath12k_skb_rxcb cb;
    struct sk_buff *next;
};
#define ATH12K_SKB_RXCB(s) (&(s)->cb)
struct sk_buff_head {struct sk_buff *head,*tail;};
struct idr {struct sk_buff *entries[512];};
struct dp_srng {unsigned ring_id;};
struct hal_mon_buf_ring {u32 paddr_lo,paddr_hi;u64 cookie;};
struct hal_mon_dest_desc {u32 cookie,reserved,ppdu_id,info0;};
struct hal_srng {
    spinlock_t lock;
    bool source;
    unsigned capacity,free,hp,publishes,begins,read,available;
    struct hal_mon_buf_ring slots[160];
    struct hal_mon_dest_desc records[16];
};
struct ath12k_base {unsigned long dev_flags;void *dev,*hw_params;struct {struct hal_srng srng_list[2];} hal;};
''' + ring + r'''
struct hal_rx_mon_ppdu_info {bool ppdu_continuation,fc_valid;unsigned peer_id,reception_type,ast_index;};
struct ath12k_mon_data {struct hal_rx_mon_ppdu_info mon_ppdu_info;};
struct ath12k_dp {struct ath12k_base *ab;struct dp_rxdma_mon_ring rxdma_mon_buf_ring;};
struct ath12k_pdev_dp {struct ath12k_dp *dp;struct ath12k_mon_data mon_data;struct dp_srng rxdma_mon_dst_ring[1];unsigned mac_id;};
struct ath12k_dp_link_peer {void *sta;};
struct napi_struct {int unused;};
static unsigned allocs,freed,maps,unmaps,parsed,completed,parse_resets;
static struct sk_buff *last_alloc;
static struct hal_srng *source,*dest;
static unsigned stage,until_fail;
static bool fail(unsigned s){if(stage!=s)return false;if(until_fail){--until_fail;return false;}stage=0;return true;}
static void spin_lock_bh(spinlock_t *l){assert(!*l);if(l==&source->lock)assert(!dest->lock);*l=1;}
static void spin_unlock_bh(spinlock_t *l){assert(*l);*l=0;}
static bool schedule_delayed_work(struct delayed_work *w,unsigned delay){assert(source->lock&&delay);if(w->queued)return false;w->queued=true;return true;}
static void cancel_delayed_work_sync(struct delayed_work *w){assert(!source->lock);w->queued=false;}
static void run_work(struct delayed_work *w){assert(w->queued);w->queued=false;w->fn(&w->work);}
static struct sk_buff *dev_alloc_skb(unsigned n){
    assert(source->lock&&n==DP_RX_BUFFER_SIZE+DP_RX_BUFFER_ALIGN_SIZE);
    if(fail(1))return NULL;
    struct sk_buff *s=calloc(1,sizeof(*s));assert(s);++allocs;
    s->data=s->mem+1;s->end=s->data+n;
    s->cb=(struct ath12k_skb_rxcb){.is_end_of_ppdu=true,.pool_mapped=true,.is_frag=true};
    last_alloc=s;return s;
}
static void skb_reserve(struct sk_buff *s,unsigned n){assert(!s->len&&s->data+n<=s->end);s->data+=n;}
static unsigned skb_tailroom(struct sk_buff *s){return s->end-s->data-s->len;}
static void skb_put(struct sk_buff *s,unsigned n){assert(n<=skb_tailroom(s));s->len+=n;}
static dma_addr_t dma_map_single(void *d,void *p,unsigned n,int dir){
    (void)d;assert(dir==DMA_FROM_DEVICE&&p==last_alloc->data&&!((uintptr_t)p&127));
    assert(n>=DP_RX_BUFFER_SIZE&&!last_alloc->mapped);
    if(fail(2))return UINTPTR_MAX;
    last_alloc->mapped=true;++maps;return (uintptr_t)p;
}
static bool dma_mapping_error(void *d,dma_addr_t p){(void)d;return p==UINTPTR_MAX;}
static void dma_unmap_single(void *d,dma_addr_t p,unsigned n,int dir){
    (void)d;assert(dir==DMA_FROM_DEVICE);
    // All newly mapped failed posts are last_alloc; retired owners use the
    // separate unmap mock below, with the same length and address checks.
    assert(last_alloc&&last_alloc->mapped&&p==(uintptr_t)last_alloc->data&&n==skb_tailroom(last_alloc));
    last_alloc->mapped=false;++unmaps;
}
static void dev_kfree_skb_any(struct sk_buff *s){assert(!s->mapped);if(s==last_alloc)last_alloc=NULL;++freed;free(s);}
static int idr_alloc(struct idr *i,struct sk_buff *s,int start,int end,int gfp){
    (void)gfp;assert(start==0&&end<=512);if(fail(3))return -ENOMEM;
    for(int j=start;j<end;++j)if(!i->entries[j]){i->entries[j]=s;return j;}
    return -ENOSPC;
}
static struct sk_buff *idr_remove(struct idr *i,int id){
    if(id<0||id>=512)return NULL;struct sk_buff *s=i->entries[id];i->entries[id]=NULL;return s;
}
static void ath12k_hal_srng_access_begin(struct ath12k_base *a,struct hal_srng *s){(void)a;assert(s->lock);++s->begins;}
static void ath12k_hal_srng_access_end(struct ath12k_base *a,struct hal_srng *s){(void)a;assert(s->lock);++s->publishes;}
static unsigned ath12k_hal_srng_src_num_free(struct ath12k_base *a,struct hal_srng *s,bool sync){(void)a;assert(s->source&&s->lock&&!sync);return s->free;}
static struct hal_mon_buf_ring *ath12k_hal_srng_src_get_next_entry(struct ath12k_base *a,struct hal_srng *s){
    (void)a;assert(s->source&&s->lock);if(!s->free||fail(4))return NULL;
    unsigned n=s->hp;s->hp=(n+1)%s->capacity;--s->free;return &s->slots[n];
}
static struct hal_mon_dest_desc *ath12k_hal_srng_dst_peek(struct ath12k_base *a,struct hal_srng *s){
    (void)a;assert(!s->source&&s->lock);return s->read<s->available?&s->records[s->read]:NULL;
}
static void ath12k_hal_srng_dst_get_next_entry(struct ath12k_base *a,struct hal_srng *s){(void)a;assert(s->lock&&s->read<s->available);++s->read;}
static void __skb_queue_head_init(struct sk_buff_head *q){*q=(struct sk_buff_head){0};}
static void __skb_queue_tail(struct sk_buff_head *q,struct sk_buff *s){assert(!s->next);if(q->tail)q->tail->next=s;else q->head=s;q->tail=s;}
static struct sk_buff *__skb_dequeue(struct sk_buff_head *q){struct sk_buff *s=q->head;if(s){q->head=s->next;s->next=NULL;if(!q->head)q->tail=NULL;}return s;}
static unsigned ath12k_hw_mac_id_to_pdev_id(void *h,unsigned m){(void)h;return m;}
static unsigned ath12k_hw_mac_id_to_srng_id(void *h,unsigned m){(void)h;return m;}
static void ath12k_dp_unmap_rx_buf(struct ath12k_dp *d,struct sk_buff *s){
    (void)d;assert(s->mapped&&s->cb.paddr==(uintptr_t)s->data&&!s->cb.pool_mapped&&!s->cb.is_frag&&!s->cb.is_end_of_ppdu&&!s->len);
    s->mapped=false;++unmaps;
}
static void ath12k_wifi7_dp_mon_rx_memset_ppdu_info(struct hal_rx_mon_ppdu_info *p){*p=(struct hal_rx_mon_ppdu_info){.peer_id=HAL_INVALID_PEERID};++parse_resets;}
static unsigned ath12k_wifi7_dp_mon_rx_parse_mon_status(struct ath12k_pdev_dp *d,struct ath12k_mon_data *p,struct sk_buff *s,struct napi_struct *n){
    (void)d;(void)n;assert(!source->lock&&!dest->lock&&!s->mapped);++parsed;
    assert(s->len<=DP_RX_BUFFER_SIZE);p->mon_ppdu_info.peer_id=HAL_INVALID_PEERID;
    if(s->cb.is_end_of_ppdu){++completed;return HAL_RX_MON_STATUS_PPDU_DONE;}return 0;
}
static struct ath12k_dp_link_peer *ath12k_dp_link_peer_find_by_peerid(struct ath12k_pdev_dp *d,unsigned id){(void)d;(void)id;return NULL;}
static void ath12k_dp_mon_rx_update_peer_su_stats(struct ath12k_dp_link_peer *p,struct hal_rx_mon_ppdu_info *i){(void)p;(void)i;}
static void ath12k_dp_mon_rx_process_ulofdma(struct hal_rx_mon_ppdu_info *i){(void)i;}
static void ath12k_dp_mon_rx_update_peer_mu_stats(struct ath12k_base *a,struct hal_rx_mon_ppdu_info *i){(void)a;(void)i;}
void ath12k_dp_mon_buf_stop(struct ath12k_base *ab,struct dp_rxdma_mon_ring *buf_ring);
''' + refill + '\n' + poll + r'''
static struct ath12k_base ab;
static struct ath12k_dp dp;
static struct ath12k_pdev_dp pdev;
static struct dp_rxdma_mon_ring *r;
static void setup(unsigned capacity){
    ab=(struct ath12k_base){0};dp=(struct ath12k_dp){.ab=&ab};pdev=(struct ath12k_pdev_dp){.dp=&dp,.rxdma_mon_dst_ring={{.ring_id=1}}};
    source=&ab.hal.srng_list[0];dest=&ab.hal.srng_list[1];source->source=true;
    source->capacity=capacity;source->free=capacity-1;
    r=&dp.rxdma_mon_buf_ring;r->bufs_max=capacity;
    allocs=freed=maps=unmaps=parsed=completed=parse_resets=stage=until_fail=0;last_alloc=NULL;
}
static unsigned owners(void){unsigned n=0;for(unsigned i=0;i<512;++i)if(r->bufs_idr.entries[i])++n;return n;}
static void check(void){
    assert(r->refill_pending+r->refill_posted==r->refill_credits);
    assert(r->refill_batches==source->publishes);
    assert(allocs-freed==owners()&&maps-unmaps==owners());
}
static void clear(void){
    ath12k_dp_mon_buf_stop(&ab,r);assert(!r->refill_active&&!r->refill_ab&&!r->refill_work.queued);
    unsigned a=allocs,b=source->publishes;
    if(r->bufs_max>=2)assert(ath12k_dp_mon_buf_replenish(&ab,r,0)==-ESHUTDOWN);
    assert(a==allocs&&b==source->publishes);
    for(unsigned i=0;i<512;++i)if(r->bufs_idr.entries[i]){
        struct sk_buff *s=idr_remove(&r->bufs_idr,i);ath12k_dp_unmap_rx_buf(&dp,s);dev_kfree_skb_any(s);
    }
    assert(allocs==freed&&maps==unmaps);
}
static void trial(unsigned cap,unsigned retired,unsigned visible,unsigned fault,unsigned after){
    setup(cap);assert(!ath12k_dp_mon_buf_init(&ab,r));assert(owners()==cap-1&&source->free==0);
    for(unsigned i=0;i<retired;++i){struct sk_buff *s=idr_remove(&r->bufs_idr,i);assert(s);ath12k_dp_unmap_rx_buf(&dp,s);dev_kfree_skb_any(s);}
    source->free=visible;stage=fault;until_fail=after;
    unsigned want=min(retired,visible);if(fault&&after<want)want=after;
    int ret=ath12k_dp_mon_buf_replenish(&ab,r,retired);
    assert((ret==0)==(want==retired));
    assert(r->refill_pending==retired-want&&r->refill_posted==cap-1+want);
    assert(r->refill_batches==1+!!want&&r->refill_work.queued==(want<retired));
    if(!visible)assert(allocs==cap-1);
    check();stage=0;source->free=retired-want;
    while(r->refill_work.queued)run_work(&r->refill_work);
    assert(!r->refill_pending&&owners()==cap-1&&source->free==0);check();clear();
}
static void poll_trial(unsigned encoded,unsigned budget){
    setup(16);assert(!ath12k_dp_mon_buf_init(&ab,r));
    unsigned symbols[4],valid=0;
    for(unsigned i=0;i<4;++i){
        unsigned x=encoded%7;encoded/=7;symbols[i]=x;
        struct hal_mon_dest_desc *d=&dest->records[i];
        if(x==0){d->info0=HAL_MON_DEST_INFO0_EMPTY_DESC;d->cookie=0;}
        else if(x==1)d->cookie=511;
        else{
            d->cookie=valid++;d->info0=x==6?DP_RX_BUFFER_SIZE+1:64;
            if(x==3)d->info0|=u32_encode_bits(HAL_MON_END_OF_PPDU,HAL_MON_DEST_INFO0_END_REASON);
            if(x==4)d->info0|=u32_encode_bits(HAL_MON_FLUSH_DETECTED,HAL_MON_DEST_INFO0_END_REASON);
            if(x==5)d->info0|=u32_encode_bits(HAL_MON_PPDU_TRUNCATED,HAL_MON_DEST_INFO0_END_REASON);
        }
    }
    dest->available=4;source->free=valid;
    unsigned used=min(budget,4),retired=0,parses=0,ends=0;
    for(unsigned i=0;i<used;++i){unsigned x=symbols[i];retired+=x>=2;parses+=x==2||x==3||x==6;ends+=x==3;}
    assert((unsigned)ath12k_wifi7_dp_mon_srng_process(&pdev,budget,NULL)==used);
    assert(dest->read==used&&r->refill_credits==15+retired&&r->refill_batches==1+!!retired);
    assert(parsed==parses&&completed==ends&&owners()==15);check();
    // Complete the remaining descriptors in another bounded poll.
    assert((unsigned)ath12k_wifi7_dp_mon_srng_process(&pdev,4,NULL)==4-used);
    assert(dest->read==4&&r->refill_credits==15+valid&&source->free==0&&owners()==15);check();clear();
}
int main(void){
    unsigned cases=0;
    for(unsigned cap=2;cap<=12;++cap)for(unsigned n=0;n<cap;++n)
    for(unsigned v=0;v<=n;++v)for(unsigned f=0;f<=4;++f)
    for(unsigned k=0;k<=v;++k){trial(cap,n,v,f,k);++cases;}
    for(unsigned f=1;f<=4;++f)for(unsigned k=0;k<8;++k){
        setup(9);stage=f;until_fail=k;assert(ath12k_dp_mon_buf_init(&ab,r)<0);
        assert(!r->refill_active&&!r->refill_work.queued&&owners()==k);check();clear();++cases;
    }
    // A retry can drain more than one poll's worth of accumulated debt.
    setup(130);assert(!ath12k_dp_mon_buf_init(&ab,r));
    for(unsigned i=0;i<129;++i){struct sk_buff *s=idr_remove(&r->bufs_idr,i);ath12k_dp_unmap_rx_buf(&dp,s);dev_kfree_skb_any(s);}
    assert(ath12k_dp_mon_buf_replenish(&ab,r,129)==-ENOBUFS);source->free=129;
    run_work(&r->refill_work);assert(r->refill_pending==65);
    run_work(&r->refill_work);assert(r->refill_pending==1);
    run_work(&r->refill_work);assert(!r->refill_pending&&!r->refill_work.queued);check();clear();++cases;
    // A pending retry observes crash-flush before touching an offline ring.
    setup(8);assert(!ath12k_dp_mon_buf_init(&ab,r));
    struct sk_buff *s=idr_remove(&r->bufs_idr,0);ath12k_dp_unmap_rx_buf(&dp,s);dev_kfree_skb_any(s);
    assert(ath12k_dp_mon_buf_replenish(&ab,r,1)==-ENOBUFS);
    source->free=1;ab.dev_flags=1;unsigned a=allocs,b=source->begins;
    run_work(&r->refill_work);assert(allocs==a&&source->begins==b&&!r->refill_work.queued);
    check();clear();++cases;
    for(unsigned code=0;code<2401;++code)for(unsigned budget=0;budget<=5;++budget){poll_trial(code,budget);++cases;}
    printf("MONITOR_REFILL_PASS cases=%u\n",cases);
}
'''
    c = args.output / 'monitor-refill.c'
    exe = args.output / 'monitor-refill'
    c.write_text(code)
    subprocess.run(['/usr/local/bin/sccache', 'cc', '-std=gnu11', '-O2', '-Wall',
                    '-Wextra', '-Werror', '-c', str(c), '-o', str(c.with_suffix('.o'))], check=True)
    subprocess.run(['cc', str(c.with_suffix('.o')), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
