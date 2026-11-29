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
#define PP_FLAG_DMA_MAP 1
#define PP_FLAG_DMA_SYNC_DEV 2
#define SKB_HEAD_ALIGN(x) (((x) + 63) / 64 * 64 + 320)
#define SKB_WITH_OVERHEAD(x) ((x) - 320)
#define SKB_TRUESIZE(x) ((x) + 320 + 256)
#define likely(x) (x)
#define unlikely(x) (x)
#define min(a,b) ((a)<(b)?(a):(b))
#define IS_ERR(p) ((uintptr_t)(p) > UINTPTR_MAX - 4095)
#define PTR_ERR(p) ((intptr_t)(p))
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
struct page { dma_addr_t dma; bool allocated; };
struct page_pool { int unused; };
struct sk_buff {
	struct page *head;
	u32 truesize, reserve, size;
	bool recycle, freed;
	struct { unsigned nr_frags; } sh;
};
struct page_pool_params {
	u32 flags, pool_size, nid, dma_dir, offset, max_len, order;
	struct device *dev;
};
struct edma_rxfill_desc { dma_addr_t addr; struct sk_buff *skb; u32 len; };
struct edma_rxfill_stats { unsigned alloc_failed, page_alloc_failed, syncp; };
struct timer_list { unsigned long expires; };
struct napi_struct { bool unused; };
struct edma_rxfill_ring {
	struct page_pool *pool;
	u32 pool_size, skb_size, buf_len, alloc_size, count, refill_debt, prod_idx, ring_id;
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
static struct page_pool pool;
static struct device dev;
static struct regmap regmap;
static struct ppe_device ppe={.dev=&dev,.regmap=&regmap};
static struct page_pool_params created;
static unsigned allocs, page_puts, builds, napi_builds, frees, syncs, unmaps, writes, prod, synced;
static unsigned limit, cases, locks;
static unsigned irq_schedules, polls, completed, timers;
static unsigned long jiffies;
static bool complete_result;
static struct edma_rxdesc_ring *scheduled;
static bool fail_build, fail_pool, softirq;
static dma_addr_t base;
static void reset(void)
{
	memset(pages,0,sizeof(pages));
	memset(skbs,0,sizeof(skbs));
	allocs=page_puts=builds=napi_builds=frees=syncs=unmaps=writes=prod=synced=locks=0;
	limit=EDMA_RX_RING_SIZE;
	irq_schedules=polls=completed=timers=0;
	complete_result=true;scheduled=NULL;jiffies=100;
	fail_build=fail_pool=softirq=false;
	base=0;
	ctx.ppe_dev=&ppe;
}
static struct page *page_pool_dev_alloc_pages(struct page_pool *p)
{
	assert(p==&pool);
	if (allocs>=limit) return NULL;
	struct page *pg=&pages[allocs++];
	pg->allocated=true;
	pg->dma=base;
	return pg;
}
static dma_addr_t page_pool_get_dma_addr(struct page *p) { return p->dma; }
static void *page_address(struct page *p) { return p; }
static struct sk_buff *build_skb(void *addr, u32 size)
{
	builds++;
	if (fail_build) return NULL;
	struct page *p=addr;
	struct sk_buff *skb=&skbs[p-pages];
	skb->head=p;
	skb->size=size;
	return skb;
}
static struct sk_buff *napi_build_skb(void *addr,u32 size)
{
	napi_builds++;
	return build_skb(addr,size);
}
static void skb_reserve(struct sk_buff *s,u32 n) { s->reserve+=n; }
static void skb_mark_for_recycle(struct sk_buff *s) { s->recycle=true; }
static void page_pool_put_full_page(struct page_pool *p,struct page *pg,bool direct)
{
	assert(p==&pool && pg->allocated && !direct);
	pg->allocated=false;
	page_puts++;
}
static struct page *virt_to_head_page(void *p) { return p; }
static void page_pool_dma_sync_for_cpu(struct page_pool *p,struct page *pg,u32 off,u32 len)
{
	assert(p==&pool && pg->allocated && off==0);
	syncs++;
	synced=len;
}
static void dma_unmap_page(struct device *d,dma_addr_t a,u32 size,int dir)
{
	(void)a;
	assert(d==&dev && size==PAGE_SIZE && dir==DMA_FROM_DEVICE);
	unmaps++;
}
static void dev_kfree_skb_any(struct sk_buff *s)
{
	if (!s) return;
	assert(!s->freed);
	s->freed=true;
	frees++;
}
static struct sk_buff *dev_alloc_skb(u32 size) { (void)size; return NULL; }
static struct page *alloc_page(int gfp) { (void)gfp; return NULL; }
static dma_addr_t dma_map_page(struct device *d,struct page *p,int off,u32 len,int dir)
{ (void)d;(void)p;(void)off;(void)len;(void)dir;return UINT64_MAX; }
static bool dma_mapping_error(struct device *d,dma_addr_t addr) { (void)d;return addr==UINT64_MAX; }
static void __free_page(struct page *p) { (void)p; }
static void skb_fill_page_desc(struct sk_buff *s,int i,struct page *p,int off,u32 size)
{ (void)s;(void)i;(void)p;(void)off;(void)size; }
static void spin_lock_bh(int *l) { assert(!*l);*l=1;locks++; }
static void spin_unlock_bh(int *l) { assert(*l);*l=0; }
static void regmap_write(struct regmap *r,u32 reg,u32 value)
{ assert(r==&regmap && reg>=EDMA_BASE_OFFSET);writes++;prod=value; }
static bool in_serving_softirq(void) { return softirq; }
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
static int dev_to_node(struct device *d) { return d->node; }
static u32 get_order(u32 n)
{ u32 order=0;while ((PAGE_SIZE<<order)<n) order++;return order; }
static struct page_pool *page_pool_create(const struct page_pool_params *p)
{ created=*p;return fail_pool?(void *)(intptr_t)-ENOMEM:&pool; }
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
	struct edma_rxfill_ring ring={.count=EDMA_RX_RING_SIZE,.pool=&pool,
		.buf_len=1854,.alloc_size=1984,.pool_size=4096,.skb_size=2368};
	/* Exact hardware DMA address range, including zero and crossing 4 GiB. */
	for (u32 len=1;len<=65535;len++) {
		ring.buf_len=len;
		for(unsigned i=0;i<5;i++) {
			reset();
			dma_addr_t high=(dma_addr_t)U32_MAX-EDMA_RX_POOL_HEADROOM-len+1;
			const dma_addr_t addresses[]={0,high,high+1,UINT64_C(1)<<32,UINT64_MAX};
			base=addresses[i];
			dma_addr_t addr=UINT64_MAX;
			struct sk_buff *s=edma_rx_pool_skb(&ring,&addr,i&1);
			assert(!!s==(i<2));
			if(s) {
				assert(addr==base+EDMA_RX_POOL_HEADROOM && s->recycle);
				assert(s->reserve==EDMA_RX_POOL_HEADROOM && s->size==ring.skb_size);
				assert(s->truesize==SKB_TRUESIZE(SKB_WITH_OVERHEAD(ring.pool_size)));
				assert(napi_builds==(i&1) && page_puts==0);
			} else assert(page_puts==1 && !builds && addr==UINT64_MAX);
			cases++;
		}
	}
	ring.buf_len=1854;
	for(unsigned napi=0;napi<2;napi++) {
		reset();limit=0;
		dma_addr_t addr=123;
		assert(!edma_rx_pool_skb(&ring,&addr,napi) && !page_puts && !builds && addr==123);
		reset();fail_build=true;
		assert(!edma_rx_pool_skb(&ring,&addr,napi) && page_puts==1 && builds==1 && addr==123);
		cases+=2;
	}
	reset();
	dma_addr_t addr;
	struct sk_buff *s=edma_rx_pool_skb(&ring,&addr,false);
	for(u32 received=0;received<=4096;received++) {
		unsigned before=syncs;
		edma_rx_release_dma(&ring,s,addr,received);
		assert(syncs-before==!!received && !unmaps && !page_puts);
		if(received) assert(synced==min(received,ring.buf_len));
		cases++;
	}
	ring.pool=NULL;ring.page_mode=true;
	edma_rx_release_dma(&ring,s,addr,0);
	edma_rx_release_dma(&ring,s,addr,1500);
	assert(unmaps==2);
	cases+=2;
	/* All buffer sizes supported by the 16-bit hardware field. */
	ring.page_mode=false;
	for(u32 len=1;len<=65535;len++) {
		ring.buf_len=len;ring.alloc_size=len+EDMA_RX_SKB_HEADROOM+NET_IP_ALIGN;
		assert(!edma_cfg_rx_pool_create(&ring));
		assert(ring.pool==&pool && ring.skb_size==SKB_HEAD_ALIGN(NET_SKB_PAD+ring.alloc_size));
		assert(created.offset==EDMA_RX_POOL_HEADROOM && created.max_len==len);
		assert(created.flags==(PP_FLAG_DMA_MAP|PP_FLAG_DMA_SYNC_DEV) &&
		       created.dma_dir==DMA_FROM_DEVICE && created.pool_size==ring.count);
		assert(ring.pool_size==(PAGE_SIZE<<created.order) &&
		       ring.skb_size<=ring.pool_size && (!created.order || ring.skb_size>ring.pool_size/2));
		cases++;
	}
	fail_pool=true;
	assert(edma_cfg_rx_pool_create(&ring)==-ENOMEM && !ring.pool);
	ring.page_mode=true;
	assert(!edma_cfg_rx_pool_create(&ring) && !ring.pool);
	cases+=2;
	/* Exercise ring producer publication and exact refill debt after every
	 * partial allocation, including ring wrap and shared producer locking.
	 */
	static struct edma_rxfill_desc desc[EDMA_RX_RING_SIZE];
	for(unsigned shared=0;shared<2;shared++)
	for(unsigned start=0;start<EDMA_RX_RING_SIZE;start+=31)
	for(unsigned fail=0;fail<=32;fail++) {
		reset();memset(desc,0,sizeof(desc));ring=(struct edma_rxfill_ring){
			.count=EDMA_RX_RING_SIZE,.pool=&pool,.buf_len=1854,.pool_size=4096,
			.skb_size=2368,.prod_idx=start,.desc=desc,.shared=shared};
		limit=fail;softirq=true;
		assert(edma_rx_alloc_buffer_list(&ring,32)==(int)fail);
		assert(ring.refill_debt==32-fail && ring.prod_idx==((start+fail)&EDMA_RX_RING_SIZE_MASK));
		assert(writes==!!fail && locks==shared);
		limit=64;
		assert(edma_rx_alloc_buffer_list(&ring,32)==(int)(64-fail));
		assert(!ring.refill_debt && ring.prod_idx==((start+64)&EDMA_RX_RING_SIZE_MASK));
		assert(writes==1+!!fail && prod==ring.prod_idx && locks==2*shared && !ring.lock);
		for(unsigned i=0;i<64;i++) {
			struct edma_rxfill_desc *d=&desc[(start+i)&EDMA_RX_RING_SIZE_MASK];
			assert(d->skb==&skbs[i] && d->len==1854 && d->addr==EDMA_RX_POOL_HEADROOM);
		}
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
			.count=EDMA_RX_RING_SIZE,.pool=&pool,.buf_len=1854,
			.pool_size=4096,.skb_size=2368,.desc=desc,
			.shared=shared,.refill_debt=debt};
		struct edma_rxdesc_ring rx={.rxfill=&ring};
		ring.retry_rxdesc=&rx;
		softirq=true;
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
	printf("EDMA_RX_PAGE_POOL_PASS cases=%u\n",cases);
}
