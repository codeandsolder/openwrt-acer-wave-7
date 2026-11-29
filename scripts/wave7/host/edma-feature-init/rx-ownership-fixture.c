/* SPDX-License-Identifier: GPL-2.0-only */
#include <assert.h>
#include <errno.h>
#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint32_t u32;
typedef uint16_t u16;
typedef uint64_t dma_addr_t;
#define U32_MAX UINT32_MAX
#define PAGE_SIZE 4096U
#define NET_SKB_PAD 64U
#define NET_IP_ALIGN 2U
#define MAX_SKB_FRAGS 17
#define GFP_ATOMIC 0
#define DMA_FROM_DEVICE 1
#define likely(x) (x)
#define unlikely(x) (x)
#define READ_ONCE(v) (v)
#define WRITE_ONCE(v,x) ((v)=(x))
#define timer_container_of(var,timer,field) ((typeof(var))((char *)(timer)-offsetof(typeof(*var),field)))
#define EDMA_BASE_OFFSET 0x1000
#define EDMA_REG_RXDESC_INT_STAT(id) (0x100+(id)*4)
#define EDMA_REG_RXDESC_INT_MASK(id) (0x200+(id)*4)
#define EDMA_RXDESC_RING_INT_STATUS_MASK 1U
#define EDMA_REG_RXFILL_PROD_IDX(id) (0x20+(id)*4)
/* DEFINITIONS */

struct device { int node; };
struct regmap { unsigned unused; };
struct ppe_device { struct device *dev; struct regmap *regmap; };
struct { struct ppe_device *ppe_dev; struct { u32 intr_mask_rx; } intr_info; } ctx, *edma_ctx=&ctx;
struct page { dma_addr_t dma; bool allocated, mapped; };
struct sk_buff {
	struct page *head;
	u32 reserve, size;
	void *data;
	dma_addr_t dma;
	bool mapped, freed;
	struct { unsigned nr_frags; } sh;
};
struct edma_rxfill_desc { dma_addr_t addr; struct sk_buff *skb; u32 len; };
struct edma_rxfill_stats { unsigned alloc_failed, page_alloc_failed, syncp; };
struct timer_list { unsigned long expires; };
struct napi_struct { bool unused; };
struct edma_rxfill_ring {
	u32 buf_len, alloc_size, count, refill_debt, prod_idx, ring_id;
	struct timer_list refill_timer;
	struct edma_rxdesc_ring *retry_rxdesc;
	bool page_mode, shared;
	int lock;
	struct edma_rxfill_stats rxfill_stats;
	struct edma_rxfill_desc *desc;
};
struct edma_rxdesc_ring {
	struct napi_struct napi;
	u32 ring_id;
	struct edma_rxfill_ring *rxfill;
	struct sk_buff *head, *last;
	u32 data_offset;
	bool drop_chain;
};

static struct page pages[EDMA_RX_RING_SIZE];
static struct sk_buff skbs[EDMA_RX_RING_SIZE];
static struct device dev;
static struct regmap regmap;
static struct ppe_device ppe={.dev=&dev,.regmap=&regmap};
static unsigned allocs, page_allocs, page_frees, frees, maps, unmaps, writes, prod;
static unsigned limit, page_limit, map_limit, cases, locks;
static unsigned irq_schedules, polls, completed, timers;
static unsigned long jiffies;
static bool complete_result;
static struct edma_rxdesc_ring *scheduled;

static void reset(void)
{
	memset(pages,0,sizeof(pages));
	memset(skbs,0,sizeof(skbs));
	allocs=page_allocs=page_frees=frees=maps=unmaps=writes=prod=locks=0;
	limit=page_limit=map_limit=EDMA_RX_RING_SIZE;
	irq_schedules=polls=completed=timers=0;
	complete_result=true;scheduled=NULL;jiffies=100;
	ctx.ppe_dev=&ppe;
}
static struct sk_buff *dev_alloc_skb(u32 size)
{
    if(allocs>=limit)return NULL;
    struct sk_buff *skb=&skbs[allocs++];
    skb->size=size;
    skb->data=skb;
    return skb;
}
static void skb_reserve(struct sk_buff *s,u32 n) { s->reserve+=n; }
static struct page *alloc_page(int gfp)
{
    assert(gfp==GFP_ATOMIC);
    if(page_allocs>=page_limit)return NULL;
    struct page *pg=&pages[page_allocs++];
    pg->allocated=true;
    return pg;
}
static dma_addr_t dma_map_single(struct device *d,void *data,u32 len,int dir)
{
    struct sk_buff *skb=data;
    assert(d==&dev&&dir==DMA_FROM_DEVICE&&len==skb->size-skb->reserve);
    if(maps>=map_limit)return UINT64_MAX;
    skb->mapped=true;
    return skb->dma=maps++;
}
static dma_addr_t dma_map_page(struct device *d,struct page *pg,int off,u32 len,int dir)
{
    assert(d==&dev&&pg->allocated&&!off&&len==PAGE_SIZE&&dir==DMA_FROM_DEVICE);
    if(maps>=map_limit)return UINT64_MAX;
    pg->mapped=true;
    return pg->dma=maps++;
}
static bool dma_mapping_error(struct device *d,dma_addr_t addr)
{ assert(d==&dev);return addr==UINT64_MAX; }
static void __free_page(struct page *pg)
{ assert(pg->allocated&&!pg->mapped);pg->allocated=false;++page_frees; }
static void skb_fill_page_desc(struct sk_buff *skb,int i,struct page *pg,int off,u32 size)
{ assert(!i&&!off&&size==PAGE_SIZE&&pg->mapped);skb->head=pg; }
static void dma_unmap_single(struct device *d,dma_addr_t a,u32 size,int dir)
{
    assert(d==&dev&&dir==DMA_FROM_DEVICE);
    for(unsigned i=0;i<allocs;++i)if(skbs[i].mapped&&skbs[i].dma==a){
        assert(size==skbs[i].size-skbs[i].reserve);
        skbs[i].mapped=false;++unmaps;return;
    }
    assert(false);
}
static void dma_unmap_page(struct device *d,dma_addr_t a,u32 size,int dir)
{
    assert(d==&dev&&size==PAGE_SIZE&&dir==DMA_FROM_DEVICE);
    for(unsigned i=0;i<page_allocs;++i)if(pages[i].mapped&&pages[i].dma==a){
        pages[i].mapped=false;++unmaps;return;
    }
    assert(false);
}
static void dev_kfree_skb_any(struct sk_buff *s)
{
    if(!s)return;
    assert(!s->freed&&!s->mapped);
    if(s->head)__free_page(s->head);
    s->freed=true;++frees;
}
static void spin_lock_bh(int *l) { assert(!*l);*l=1;locks++; }
static void spin_unlock_bh(int *l) { assert(*l);*l=0; }
static void regmap_write(struct regmap *r,u32 reg,u32 value)
{ assert(r==&regmap && reg>=EDMA_BASE_OFFSET);writes++;prod=value; }
#define u64_stats_update_begin(x) ((void)(x))
#define u64_stats_update_end(x) ((void)(x))
#define skb_shinfo(s) (&(s)->sh)
#define EDMA_RXFILL_DESC(r,i) (&(r)->desc[i])
#define EDMA_RXFILL_BUFFER_ADDR_SET(d,a) ((d)->addr=(a))
#define EDMA_RXFILL_OPAQUE_LO_SET(d,s) ((d)->skb=(s))
#define EDMA_RXFILL_OPAQUE_HI_SET(d,s) ((void)(d),(void)(s))
#define EDMA_RXFILL_PACKET_LEN_SET(d,n) ((d)->len=(n))
#define EDMA_RXFILL_ENDIAN_SET(d) ((void)(d))
#define dsb(x) ((void)0)
#define dev_dbg(...) ((void)0)
static void edma_rx_handle_irq(int irq, void *owner)
{
	assert(!irq && owner);
	irq_schedules++;
	scheduled=owner;
}
static void timer_reduce(struct timer_list *t,unsigned long expires)
{
	assert(expires==jiffies+1);
	timers++;
	t->expires=expires;
}
static void regmap_read(struct regmap *r,u32 reg,u32 *value)
{
	assert(r==&regmap && reg>=EDMA_BASE_OFFSET);
	*value=0;
}
static int edma_rx_reap(struct edma_rxdesc_ring *r,int budget)
{
	assert(r && budget>0);
	polls++;
	return 0;
}
static bool napi_complete_done(struct napi_struct *napi,int work)
{
	assert(napi && work==0);
	completed++;
	return complete_result;
}
/* IMPLEMENTATION */

int main(void)
{
	struct edma_rxfill_ring ring={.count=EDMA_RX_RING_SIZE,.buf_len=1854,.alloc_size=1984};
	/* Exercise ring producer publication and exact refill debt after every
	 * partial allocation, including ring wrap and shared producer locking.
	 */
	static struct edma_rxfill_desc desc[EDMA_RX_RING_SIZE];
	for(unsigned page=0;page<2;page++)
	for(unsigned failure=0;failure<2+page;failure++)
	for(unsigned shared=0;shared<2;shared++)
	for(unsigned start=0;start<EDMA_RX_RING_SIZE;start+=31)
	for(unsigned fail=0;fail<=32;fail++) {
		reset();memset(desc,0,sizeof(desc));ring=(struct edma_rxfill_ring){
			.count=EDMA_RX_RING_SIZE,.buf_len=page?PAGE_SIZE:1854,
			.alloc_size=1984,.prod_idx=start,.desc=desc,.shared=shared,.page_mode=page};
		if(failure==0)limit=fail;
		else if(failure==1)map_limit=fail;
		else page_limit=fail;
		assert(edma_rx_alloc_buffer_list(&ring,32)==(int)fail);
		assert(ring.refill_debt==32-fail && ring.prod_idx==((start+fail)&EDMA_RX_RING_SIZE_MASK));
		assert(writes==!!fail && locks==shared);
		limit=page_limit=map_limit=EDMA_RX_RING_SIZE;
		assert(edma_rx_alloc_buffer_list(&ring,32)==(int)(64-fail));
		assert(!ring.refill_debt && ring.prod_idx==((start+64)&EDMA_RX_RING_SIZE_MASK));
		assert(writes==1+!!fail && prod==ring.prod_idx && locks==2*shared && !ring.lock);
		for(unsigned i=0;i<64;i++) {
			struct edma_rxfill_desc *d=&desc[(start+i)&EDMA_RX_RING_SIZE_MASK];
			assert(d->skb&&!d->skb->freed&&d->len==ring.buf_len&&d->addr==i);
			edma_rx_release_dma(&ring,d->addr);
			dev_kfree_skb_any(d->skb);
		}
		assert(maps==64&&unmaps==64&&frees==allocs&&page_frees==page_allocs);
		cases++;
	}
	/* A completely drained ring recovers even when reap returns zero.
	 * Exercise the real NAPI and retry functions with no RX interrupts.
	 */
	for(unsigned shared=0;shared<2;shared++)
	for(unsigned debt=0;debt<=EDMA_RX_RING_SIZE-1;debt+=1)
	for(unsigned available=0;available<2;available++)
	for(unsigned done=0;done<2;done++) {
		reset();
		ring=(struct edma_rxfill_ring){
			.count=EDMA_RX_RING_SIZE,.buf_len=1854,
			.alloc_size=1984,.desc=desc,
			.shared=shared,.refill_debt=debt};
		struct edma_rxdesc_ring rx={.rxfill=&ring};
		ring.retry_rxdesc=&rx;
		complete_result=done;
		limit=available?debt:0;
		assert(!edma_rx_napi_poll(&rx.napi,0));
		assert(!polls && !completed && !allocs && !timers && !writes);
		assert(!edma_rx_napi_poll(&rx.napi,64));
		assert(polls==1 && completed==1 && allocs==limit);
		assert(ring.refill_debt==(available?0:debt));
		assert(timers==(!available && debt));
		assert(writes==((available && debt)?1U:0U)+done);
		edma_rx_refill_retry(&ring.refill_timer);
		assert(irq_schedules==(!available && debt));
		assert(scheduled==((!available && debt)?&rx:NULL));
		cases++;
	}
	ring.buf_len=1854;
	for(unsigned page=0;page<2;page++)
	for(unsigned head=0;head<2;head++)
	for(unsigned dropping=0;dropping<2;dropping++)
	for(unsigned frags=0;frags<=MAX_SKB_FRAGS+1;frags++)
	for(u32 len=0;len<=1855;len++) {
		struct sk_buff h={.sh.nr_frags=frags};
		ring.page_mode=page;
		struct edma_rxdesc_ring rx={.rxfill=&ring,.head=head?&h:NULL,.drop_chain=dropping};
		assert(edma_rx_segment_valid(&rx,len)==(!dropping && len && len<=1854 &&
		       (!page || !head || frags<MAX_SKB_FRAGS)));
		cases++;
	}
	for(unsigned more=0;more<2;more++)
	for(unsigned head=0;head<2;head++) {
		reset();
		struct sk_buff h={}, tail={};
		struct edma_rxdesc_ring rx={.head=head?&h:NULL,.last=&tail,.data_offset=123};
		edma_rx_drop_chain(&rx,&tail,more);
		assert(tail.freed && h.freed==head && frees==1+head &&
		       !rx.head && !rx.last && !rx.data_offset && rx.drop_chain==more);
		cases++;
	}
	printf("EDMA_RX_OWNERSHIP_PASS cases=%u\n",cases);
}
