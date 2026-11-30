#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <limits.h>
typedef uint8_t u8;
typedef uint32_t u32;
typedef uint64_t u64;
typedef uint32_t __le32;
typedef uint64_t dma_addr_t;
typedef uint64_t netdev_features_t;
typedef int irqreturn_t;
#define __force
#define BIT(n) (1UL << (n))
#define GENMASK(h,l) (((~0UL) << (l)) & (~0UL >> (sizeof(unsigned long)*CHAR_BIT-1-(h))))
#define FIELD_PREP(mask,x) (((unsigned long)(x) << __builtin_ctzl(mask)) & (mask))
#define U32_MAX UINT32_MAX
#define likely(x) (x)
#define unlikely(x) (x)
#define WARN_ON_ONCE(x) (assert(!(x)),false)
#define min(a,b) ((a)<(b)?(a):(b))
#define CHECKSUM_PARTIAL 3
#define SKB_GSO_TCPV4 1
#define SKB_GSO_TCPV6 2
#define NETIF_F_GSO_MASK 0x100
#define NETIF_F_SG 0x200
#define NETIF_F_FRAGLIST 0x400
#define IS_ERR_OR_NULL(x) (!(x))
#define NAPI_POLL_WEIGHT 64
#define DMA_TO_DEVICE 1
#define IRQ_HANDLED 1
#define PPE_EDMA_SC_BYPASS_ID 1
#define EDMA_BASE_OFFSET 0
#define EDMA_REG_TXCMPL_PROD_IDX(id) (0x1000+(id))
#define EDMA_REG_TXCMPL_CONS_IDX(id) (0x2000+(id))
#define EDMA_REG_TXDESC_PROD_IDX(id) (0x3000+(id))
#define EDMA_REG_TX_INT_MASK(id) (0x4000+(id))
#define EDMA_REG_TX_INT_STAT(id) (0x5000+(id))
#define EDMA_TXCMPL_PROD_IDX_MASK 2047
#define EDMA_TXCMPL_RING_INT_STATUS_MASK 1
#define EDMA_MASK_INT_DISABLE 0
#ifdef SIMULATE_BIG_ENDIAN
#define le32_to_cpu(x) __builtin_bswap32(x)
#define cpu_to_le32s(p) (*(p)=__builtin_bswap32(*(p)))
#else
#define le32_to_cpu(x) (x)
#define cpu_to_le32s(p) ((void)(p))
#endif
#define container_of(p,t,m) ((t *)((char *)(p)-offsetof(t,m)))
static u32 *stop_clean_probe;
static u32 stop_clean_advance, stop_stage;
static u32 load_acquire(u32 *p)
{
    if (p==stop_clean_probe) {
        assert(stop_stage==2);
        stop_stage=3;
    }
    return *p;
}
#define smp_load_acquire(p) load_acquire(p)
#define smp_store_release(p,v) (*(p)=(v))
#define dma_rmb() ((void)0)
#define dma_wmb() ((void)0)
#define smp_mb() ((void)0)
static void smp_mb__after_atomic(void)
{
    if (stop_clean_probe) {
        assert(stop_stage==1);
        *stop_clean_probe+=stop_clean_advance;
        stop_stage=2;
    }
}
#define netdev_info(dev,...) ((void)(dev))
#define dev_warn(dev,...) ((void)(dev))
#define pr_debug(...) do { if (0) printf(__VA_ARGS__); } while (0)
struct u64_stats_sync { int x; };
#define u64_stats_update_begin(p) ((void)(p))
#define u64_stats_update_end(p) ((void)(p))
typedef struct { u32 len; } skb_frag_t;
struct sk_buff;
struct skb_shared_info {
    u32 gso_type, gso_size, nr_frags;
    skb_frag_t frags[64];
    struct sk_buff *frag_list;
};
struct sk_buff {
    unsigned char *data;
    u32 head, len, ip_summed, freed;
    struct skb_shared_info shinfo;
    struct sk_buff *next;
};
#define skb_headlen(s) ((s)->head)
#define skb_shinfo(s) (&(s)->shinfo)
#define skb_frag_size(f) ((f)->len)
#define skb_is_gso(s) (!!skb_shinfo(s)->gso_size)
#define skb_has_frag_list(s) (!!skb_shinfo(s)->frag_list)
#define skb_walk_frags(s,i) for ((i)=skb_shinfo(s)->frag_list; (i); (i)=(i)->next)
struct netdev_queue { bool stopped; };
struct ppe_port { int port_id; };
struct edma_port_priv { struct ppe_port *ppe_port; };
#define MAX_QUEUES 8
struct net_device { struct edma_port_priv *priv; struct netdev_queue nq[MAX_QUEUES]; };
struct napi_struct { struct net_device *dev; };
struct edma_port_tx_stats {
    struct u64_stats_sync syncp;
    u64 tx_pkts, tx_bytes, tx_tso_pkts, tx_nr_frag_pkts, tx_fraglist_pkts;
    u64 tx_fraglist_with_nr_frags_pkts, tx_tso_drop_pkts;
};
struct device { int x; };
struct regmap { int x; };
/* DRIVER HEADER */
struct ring_info { u32 ring_start; };
struct hw_info { struct ring_info *txcmpl; };
struct ppe_device { struct device *dev; struct regmap *regmap; };
struct context {
    struct ppe_device *ppe_dev;
    struct hw_info *hw_info;
    bool tx_requeue_stop;
    struct { u32 intr_mask_txcmpl; } intr_info;
};
static struct device device;
static struct regmap registers;
static struct ppe_device ppe = { &device, &registers };
static struct ring_info ri = {4};
static struct hw_info hw = { &ri };
static struct context ctx = { .ppe_dev=&ppe, .hw_info=&hw, .intr_info={1} };
static struct context *edma_ctx=&ctx;
static struct edma_txdesc_ring tx;
static struct edma_txcmpl_ring cmpl;
static struct edma_txdesc_pri descs[EDMA_TX_RING_SIZE];
static struct edma_tx_owner owners[EDMA_TX_RING_SIZE];
static struct edma_txcmpl_desc completions[EDMA_TX_RING_SIZE];
static struct ppe_port port={1};
static struct edma_port_priv priv={&port};
static struct net_device netdev={.priv=&priv};
static struct edma_port_tx_stats stats;
static u32 hw_prod, hw_cmpl_prod, published, wake_count, napi_completed, irq_unmasked;
static bool napi_complete_ok=true, device_running=true, carrier=true;
static u32 possible_cpus=4, completion_cpu;
static struct netdev_queue *locked_queue;
static u32 map_calls, fail_at, high_at, cross_at, unmaps, live;
static struct mapping { dma_addr_t dma; u32 len; bool page, live; } maps[4096];
static dma_addr_t map(u32 len, bool page)
{
    assert(len && map_calls < sizeof(maps)/sizeof(*maps));
    u32 index = map_calls++;
    if (index == fail_at) return UINT64_MAX;
    dma_addr_t dma = index == high_at ? UINT64_C(0x100000000) :
        index == cross_at ? UINT32_MAX - len + 2 : (dma_addr_t)index * 0x20000;
    maps[index]=(struct mapping){dma,len,page,true};
    live++;
    return dma;
}
static dma_addr_t dma_map_single(struct device *d, void *p, u32 len, int dir)
{ assert(d==&device && p && dir==DMA_TO_DEVICE); return map(len,false); }
static dma_addr_t skb_frag_dma_map(struct device *d, skb_frag_t *f, int offset, u32 len, int dir)
{ assert(d==&device && !offset && f->len==len && dir==DMA_TO_DEVICE); return map(len,true); }
static bool dma_mapping_error(struct device *d, dma_addr_t a)
{ assert(d==&device); return a==UINT64_MAX; }
static void unmap(dma_addr_t a, u32 len, bool page)
{
    for (u32 i=0;i<map_calls;i++) if (maps[i].dma==a && maps[i].live) {
        assert(maps[i].len==len && maps[i].page==page);
        maps[i].live=false; unmaps++; live--; return;
    }
    assert(!"double, lost or fabricated DMA address");
}
static void dma_unmap_single(struct device *d,dma_addr_t a,u32 len,int dir)
{ assert(d==&device && dir==DMA_TO_DEVICE); unmap(a,len,false); }
static void dma_unmap_page(struct device *d,dma_addr_t a,u32 len,int dir)
{ assert(d==&device && dir==DMA_TO_DEVICE); unmap(a,len,true); }
static void dev_kfree_skb_any(struct sk_buff *s) { assert(!s->freed); s->freed++; }
static void napi_consume_skb(struct sk_buff *s,int budget)
{ assert(budget>=0); dev_kfree_skb_any(s); }
static struct edma_port_priv *netdev_priv(struct net_device *n) { return n->priv; }
static netdev_features_t netif_skb_features(struct sk_buff *s) { (void)s; return UINT64_MAX; }
static struct sk_buff *skb_gso_segment(struct sk_buff *s,netdev_features_t f)
{ (void)f; return s; }
static int skb_linearize(struct sk_buff *s) { s->head=s->len; s->shinfo.nr_frags=0; s->shinfo.frag_list=NULL; return 0; }
static int regmap_read(struct regmap *r,u32 reg,u32 *data)
{
    assert(r==&registers);
    if (reg==EDMA_REG_TXCMPL_PROD_IDX(cmpl.id)) *data=hw_cmpl_prod;
    else if (reg==EDMA_REG_TX_INT_STAT(cmpl.id)) *data=hw_cmpl_prod!=cmpl.cons_idx;
    else assert(!"unexpected register read");
    return 0;
}
static int regmap_write(struct regmap *r,u32 reg,u32 data)
{
    assert(r==&registers);
    if (reg==EDMA_REG_TXDESC_PROD_IDX(tx.id)) {
        u32 n=(data-hw_prod)&EDMA_TX_RING_SIZE_MASK;
        assert(n && n<=EDMA_TX_TSO_SEG_MAX && (tx.prod_seq&EDMA_TX_RING_SIZE_MASK)==data);
        struct edma_tx_owner *o=&owners[hw_prod];
        assert(o->skb && o->count==n && (o->seq&EDMA_TX_RING_SIZE_MASK)==hw_prod);
        for (u32 i=0;i<n;i++) {
            struct edma_txdesc_pri *d=&descs[(hw_prod+i)&EDMA_TX_RING_SIZE_MASK];
            assert(!!(le32_to_cpu(d->word1)&EDMA_TXDESC_MORE_BIT_MASK)==(i+1<n));
            assert(le32_to_cpu(d->word5)&EDMA_TXDESC_DATA_LEN_MASK);
            assert(!!EDMA_TXDESC_OPAQUE_GET(d)==(i+1==n));
        }
        published++; hw_prod=data;
    } else if (reg==EDMA_REG_TXCMPL_CONS_IDX(cmpl.id)) {
        assert(data==cmpl.cons_idx);
    } else if (reg==EDMA_REG_TX_INT_MASK(cmpl.id)) irq_unmasked+=!!data;
    else assert(!"unexpected register write");
    return 0;
}
static bool net_ratelimit(void) { return false; }
static u32 num_possible_cpus(void) { return possible_cpus; }
static u32 smp_processor_id(void) { return completion_cpu; }
static struct netdev_queue *netdev_get_tx_queue(struct net_device *n,u32 q)
{ assert(q<possible_cpus && q<MAX_QUEUES); return &n->nq[q]; }
static bool netif_tx_queue_stopped(struct netdev_queue *q) { return q->stopped; }
static bool netif_running(struct net_device *n) { return n==&netdev && device_running; }
static bool netif_carrier_ok(struct net_device *n) { return n==&netdev && carrier; }
static void __netif_tx_lock(struct netdev_queue *q,u32 cpu)
{ assert(!locked_queue && cpu==completion_cpu); locked_queue=q; }
static void __netif_tx_unlock(struct netdev_queue *q)
{ assert(locked_queue==q); locked_queue=NULL; }
static void netif_tx_wake_queue(struct netdev_queue *q)
{ assert(locked_queue==q && q->stopped); q->stopped=false; wake_count++; }
static void netif_tx_stop_queue(struct netdev_queue *q)
{
    assert(!q->stopped);
    q->stopped=true;
    if (stop_clean_probe) {
        assert(!stop_stage);
        stop_stage=1;
    }
}
static void netif_tx_start_queue(struct netdev_queue *q)
{
    assert(q->stopped);
    if (stop_clean_probe) {
        assert(stop_stage==3);
        stop_stage=4;
    }
    q->stopped=false;
}
static bool napi_complete_done(struct napi_struct *n,int done)
{ assert(n==&cmpl.napi && done>=0); napi_completed++; return napi_complete_ok; }
static bool napi_schedule_prep(struct napi_struct *n) { (void)n; return true; }
static void __napi_schedule(struct napi_struct *n) { (void)n; }
/* DRIVER SOURCE */
static unsigned char data[1];
static void reset(u32 seq)
{
    assert(!live);
    memset(descs,0,sizeof(descs)); memset(owners,0,sizeof(owners));
    memset(completions,0,sizeof(completions)); memset(&stats,0,sizeof(stats));
    tx=(struct edma_txdesc_ring){.id=4,.count=EDMA_TX_RING_SIZE,.prod_seq=seq,.clean_seq=seq,
        .avail_desc=EDMA_TX_RING_SIZE-1,.pdesc=descs,.owners=owners};
    cmpl=(struct edma_txcmpl_ring){.id=4,.tx_ring=&tx,.count=EDMA_TX_RING_SIZE,
        .desc=completions,.napi={&netdev}};
    hw_prod=seq&EDMA_TX_RING_SIZE_MASK; hw_cmpl_prod=0; published=0;
    wake_count=napi_completed=irq_unmasked=0;
    memset(netdev.nq,0,sizeof(netdev.nq));
    ri.ring_start=4; possible_cpus=4; completion_cpu=0;
    device_running=carrier=true;
    assert(!locked_queue && !stop_clean_probe);
    map_calls=unmaps=0; fail_at=high_at=cross_at=UINT32_MAX;
    memset(maps,0,sizeof(maps)); napi_complete_ok=true;
}
static struct sk_buff packet(u32 head,u32 frags)
{
    struct sk_buff s={.data=data,.head=head,.len=head,.shinfo={.nr_frags=frags}};
    for (u32 i=0;i<frags;i++) { s.shinfo.frags[i].len=17+i; s.len+=17+i; }
    return s;
}
static void submit_completion(u64 cookie,bool more)
{
    struct edma_txcmpl_desc *d=&completions[hw_cmpl_prod];
    *d=(struct edma_txcmpl_desc){.word0=(u32)cookie,.word1=(u32)(cookie>>32),
        .word2=le32_to_cpu(more?EDMA_TXCMPL_MORE_BIT_MASK:0)};
    hw_cmpl_prod=(hw_cmpl_prod+1)&EDMA_TX_RING_SIZE_MASK;
    assert(hw_cmpl_prod!=cmpl.cons_idx);
}
int main(void)
{
    unsigned cases=0;
    const u32 starts[]={0,2040,2047,UINT32_C(0x7ffffff8),UINT32_C(0xfffffff8)};
    for (unsigned a=0;a<sizeof(starts)/sizeof(*starts);a++)
        for (u32 f=0;f<=16;f++)
            for (u32 c=0;c<=7;c++) {
                struct sk_buff s=packet(61,f), child=packet(c?0:99,c);
                s.shinfo.frag_list=&child;
                s.len+=child.len;
                if (f) { s.len-=s.shinfo.frags[0].len; s.shinfo.frags[0].len=0; }
                u32 n=1+f-!!f+c+!c;
                for (u32 fault=0;fault<=n;fault++) for (u32 mode=0;mode<3;mode++) {
                    reset(starts[a]); s.freed=0;
                    if (mode==0) fail_at=fault;
                    if (mode==1) high_at=fault;
                    if (mode==2) cross_at=fault;
                    enum edma_tx_status r=edma_tx_ring_xmit(&netdev,&s,&tx,&stats);
                    if (fault<n) {
                        assert(r==EDMA_TX_FAIL && !published && !live);
                        assert(tx.prod_seq==starts[a] && !s.freed && !stats.tx_pkts);
                        assert(unmaps==fault+(mode!=0));
                    } else {
                        assert(r==EDMA_TX_OK && published==1 && live==n && stats.tx_bytes==s.len);
                        assert(tx.prod_seq==starts[a]+n && tx.clean_seq==starts[a]);
                        for (u32 i=0;i+1<n;i++) submit_completion(0,true);
                        submit_completion(edma_tx_cookie(starts[a]),false);
                        assert(edma_tx_napi_poll(&cmpl.napi,64)==(int)n);
                        assert(!live && unmaps==n && s.freed==1 && tx.clean_seq==tx.prod_seq);
                    }
                    cases++;
                }
            }
    for (unsigned a=0;a<sizeof(starts)/sizeof(*starts);a++) {
        reset(starts[a]);
        struct sk_buff x=packet(100,2), y=packet(100,3), z=packet(100,0);
        u32 start=tx.prod_seq;
        assert(edma_tx_ring_xmit(&netdev,&x,&tx,&stats)==EDMA_TX_OK);
        assert(edma_tx_ring_xmit(&netdev,&y,&tx,&stats)==EDMA_TX_OK);
        assert(edma_tx_ring_xmit(&netdev,&z,&tx,&stats)==EDMA_TX_OK);
        assert(live==8);
        submit_completion(edma_tx_cookie(start+3),false);
        submit_completion(edma_tx_cookie(start+3),false); /* duplicate */
        submit_completion(edma_tx_cookie(start+1),false); /* intermediate slot */
        submit_completion(UINT64_C(0x100000000)|edma_tx_cookie(start),false);
        submit_completion(edma_tx_cookie(start+8),false); /* outside published interval */
        assert(edma_tx_napi_poll(&cmpl.napi,64)==5);
        assert(tx.clean_seq==start && live==4 && y.freed==1 && !x.freed && !z.freed);
        assert(cmpl.txcmpl_stats.invalid_buffer==4);
        netdev.nq[0].stopped=true;
        submit_completion(edma_tx_cookie(start),false);
        assert(edma_tx_napi_poll(&cmpl.napi,0)==0);
        assert(tx.clean_seq==start+7 && live==1 && x.freed==1 && wake_count==1);
        assert(napi_completed==1); /* zero-budget poll did not complete NAPI */
        edma_tx_drain(&tx);
        assert(!live && z.freed==1 && tx.clean_seq==tx.prod_seq);
        cases++;
    }
    /* Completion IRQ placement is independent of the queue that owns
     * the ring. Wake only the stopped queue, and only on a live port.
     */
    for (u32 queues=1;queues<=MAX_QUEUES;queues*=2)
        for (u32 base=0;base<32;base+=7)
            for (u32 p=0;p<6;p++)
                for (u32 q=0;q<queues;q++)
                    for (u32 cpu=0;cpu<queues;cpu++) {
                        reset(2047);
                        possible_cpus=queues;
                        completion_cpu=cpu;
                        ri.ring_start=base;
                        tx.id=cmpl.id=base+p*queues+q;
                        struct sk_buff skb=packet(60,0);
                        assert(edma_tx_ring_xmit(&netdev,&skb,&tx,&stats)==EDMA_TX_OK);
                        for (u32 j=0;j<queues;j++) netdev.nq[j].stopped=true;
                        submit_completion(edma_tx_cookie(2047),false);
                        assert(edma_tx_napi_poll(&cmpl.napi,1)==1);
                        assert(wake_count==1 && !locked_queue && !live && skb.freed==1);
                        for (u32 j=0;j<queues;j++) assert(netdev.nq[j].stopped==(j!=q));
                        cases++;
                    }
    for (u32 state=0;state<4;state++) {
        reset(2047);
        completion_cpu=0; tx.id=cmpl.id=7;
        device_running=!!(state&1); carrier=!!(state&2);
        struct sk_buff skb=packet(60,0);
        assert(edma_tx_ring_xmit(&netdev,&skb,&tx,&stats)==EDMA_TX_OK);
        netdev.nq[3].stopped=true;
        submit_completion(edma_tx_cookie(2047),false);
        assert(edma_tx_napi_poll(&cmpl.napi,1)==1 && !live && skb.freed==1);
        assert(wake_count==(state==3) && netdev.nq[3].stopped==(state!=3));
        cases++;
    }

    /* The stop-side barrier must observe a newly retired chain rather
     * than hardware fetch or stale cached availability. Cover every
     * occupancy, every legal descriptor requirement, and sequence wrap.
     */
    for (u32 n=1;n<=EDMA_TX_TSO_SEG_MAX;n++) {
        struct sk_buff skb=packet(60,n-1);
        assert(edma_tx_num_descs_for_sg(&skb)==n);
        for (u32 available=0;available<EDMA_TX_RING_SIZE;available++)
            for (u32 i=0;i<sizeof(starts)/sizeof(*starts);i++) {
                struct edma_txdesc_ring r={.prod_seq=starts[i],
                    .clean_seq=starts[i]-(EDMA_TX_RING_SIZE-1),.avail_desc=0};
                struct netdev_queue nq={0};
                stop_clean_probe=&r.clean_seq;
                stop_clean_advance=available;
                stop_stage=0;
                bool stopped=edma_tx_stop_if_full(&nq,&r,&skb);
                assert(stopped==(available<n) && nq.stopped==stopped);
                assert(r.avail_desc==available && stop_stage==(stopped?3u:4u));
                stop_clean_probe=NULL;
                cases++;
            }
    }
    /* Full ring cannot reuse a HW-fetched descriptor before its completion. */
    reset(2047);
    static struct sk_buff full[EDMA_TX_RING_SIZE];
    for (u32 i=0;i<EDMA_TX_RING_SIZE;i++) full[i]=packet(60,0);
    for (u32 i=0;i<EDMA_TX_RING_SIZE-1;i++)
        assert(edma_tx_ring_xmit(&netdev,&full[i],&tx,&stats)==EDMA_TX_OK);
    assert(edma_tx_ring_xmit(&netdev,&full[2047],&tx,&stats)==EDMA_TX_FAIL_NO_DESC);
    assert(edma_tx_stop_if_full(&netdev.nq[0],&tx,&full[2047]));
    submit_completion(edma_tx_cookie(2047),false);
    assert(edma_tx_napi_poll(&cmpl.napi,1)==1);
    assert(!netdev.nq[0].stopped && !napi_completed && wake_count==1);
    assert(edma_tx_ring_xmit(&netdev,&full[2047],&tx,&stats)==EDMA_TX_OK);
    edma_tx_drain(&tx); assert(!live);
    for (u32 i=0;i<EDMA_TX_RING_SIZE;i++) assert(full[i].freed==1);
    cases++;
    reset(2046);
    struct sk_buff maximum=packet(EDMA_TXDESC_DATA_LEN_MASK,17), tail=packet(99,13);
    maximum.shinfo.frag_list=&tail; maximum.len+=tail.len;
    assert(edma_tx_num_descs_for_sg(&maximum)==32);
    assert(edma_tx_ring_xmit(&netdev,&maximum,&tx,&stats)==EDMA_TX_OK);
    assert(live==32);
    submit_completion(edma_tx_cookie(2046),false);
    assert(edma_tx_napi_poll(&cmpl.napi,64)==1 && !live && maximum.freed==1);
    cases++;
    reset(0);
    struct sk_buff s=packet(60,32), nested=packet(60,0);
    assert(edma_tx_ring_xmit(&netdev,&s,&tx,&stats)==EDMA_TX_FAIL);
    s=packet(0,1); assert(edma_tx_ring_xmit(&netdev,&s,&tx,&stats)==EDMA_TX_FAIL);
    s=packet(60,0); nested.shinfo.frag_list=&nested; s.shinfo.frag_list=&nested;
    assert(edma_tx_ring_xmit(&netdev,&s,&tx,&stats)==EDMA_TX_FAIL);
    s=packet(EDMA_TXDESC_DATA_LEN_MASK+1,0);
    assert(edma_tx_ring_xmit(&netdev,&s,&tx,&stats)==EDMA_TX_FAIL);
    assert(!map_calls && !published);
    napi_complete_ok=false;
    assert(edma_tx_napi_poll(&cmpl.napi,64)==0 && !irq_unmasked);
    printf("EDMA_TX_OWNERSHIP_PASS cases=%u\n",cases+5);
}
