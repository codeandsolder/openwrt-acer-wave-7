#!/usr/bin/env python3
"""Exercise the actual TX doorbell batch helpers and TXQ scheduler boundary."""
import argparse
from pathlib import Path
import re
import subprocess


def one(text, pattern):
    matches = re.findall(pattern, text, re.M | re.S)
    if len(matches) != 1:
        raise ValueError(f'expected unique source: {pattern}')
    return matches[0]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('source', type=Path, help='configured backports tree')
    p.add_argument('output', type=Path)
    args = p.parse_args()
    root = args.source / 'drivers/net/wireless/ath/ath12k'
    tx = (root / 'wifi7/dp_tx.c').read_text()
    hw = (root / 'wifi7/hw.c').read_text()
    header = (root / 'wifi7/dp_tx.h').read_text()
    mac = (args.source / 'include/net/mac80211.h').read_text()
    batch = one(header, r'^#define ATH12K_TX_BATCH_LIMIT .*?^};')
    flags = '\n'.join(one(mac, rf'^enum {name} \{{.*?^}};') for name in
                      ('mac80211_tx_info_flags', 'mac80211_tx_control_flags'))
    funcs = '\n'.join(one(tx, rf'^(?:static )?void {name}\(.*?^}}') for name in
                      ('ath12k_wifi7_tx_publish', 'ath12k_wifi7_tx_batch_flush',
                       'ath12k_wifi7_tx_batch_record'))
    enqueue = one(tx, r'^\t/\* Completions can run on another CPU.*?\*/\n(.*?)^\treturn 0;')
    assert enqueue.index('atomic_inc(') < enqueue.index('hp_pending = true') < enqueue.index('ath12k_wifi7_tx_publish(')
    assert 'ath12k_wifi7_tx_publish(dp, ti.ring_id, tcl_ring);\n\t\tdp->device_stats.tx_err.desc_na' in tx
    util = (args.source / 'net/mac80211/util.c').read_text()
    scheduler = one(mac, r'^static inline bool ieee80211_tx_can_batch\(.*?^\}')
    scheduler += '\n' + one(hw, r'^static void ath12k_wifi7_tx_push_queue\(.*?^\}')
    scheduler += '\n' + one((args.source / 'net/mac80211/tx.c').read_text(), r'^static bool\s+ieee80211_txq_defer_arrival\(.*?^\}')
    scheduler += '\n' + '\n'.join(one(util, rf'^(?:static )?void {name}\(.*?^}}') for name in
                          ('wake_tx_push_queue', 'ieee80211_handle_wake_tx_queue_ac',
                           'ieee80211_handle_wake_tx_queue', 'ieee80211_deferred_wake_txqs'))
    assert re.search(r'\.wake_tx_queue\s*= ieee80211_handle_wake_tx_queue,', hw)
    assert re.search(r'\.txq_push\s*= ath12k_wifi7_tx_push_queue,', hw)
    defer = one((args.source / 'net/mac80211/ieee80211_i.h').read_text(), r'^static inline void\s+ieee80211_defer_txq_wake\(.*?^\}')
    direct = one(hw, r'^static void ath12k_wifi7_mac_op_tx\(.*?^}')
    assert 'skb, NULL)' in direct
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef uint8_t u8;
#define BIT(i) (1u << (i))
#define DEVICES 3
#define RINGS 4
#define MAX_FRAMES 128
struct ath12k_base {unsigned id;};
struct ath12k_pdev_dp {unsigned num_tx_pending;};
struct hal_srng {
    int lock;
    unsigned prepared, published, writes, reads, largest;
    struct ath12k_pdev_dp pdev;
};
struct hal {struct hal_srng srng_list[RINGS];};
struct dp_tx_ring {struct {unsigned ring_id;} tcl_data_ring; bool hp_pending;};
struct ath12k_dp {
    struct ath12k_base *ab;
    struct hal *hal;
    struct dp_tx_ring tx_ring[RINGS];
    struct {unsigned tx_doorbells[RINGS];} device_stats;
};
static struct ath12k_base bases[DEVICES];
static struct hal hals[DEVICES];
static struct ath12k_dp devices[DEVICES];
static unsigned locks;
static void spin_lock_bh(int *lock){assert(!*lock && !locks);*lock=1;locks++;}
static void spin_unlock_bh(int *lock){assert(*lock && locks==1);*lock=0;locks--;}
#define lockdep_assert_held(p) assert(*(p))
static void ath12k_hal_srng_access_begin(struct ath12k_base *ab, struct hal_srng *ring){
    assert(ab && ring->lock);ring->reads++;
}
static void ath12k_hal_srng_access_end(struct ath12k_base *ab, struct hal_srng *ring){
    assert(ab && ring->lock && ring->pdev.num_tx_pending==ring->prepared);
    unsigned n=ring->prepared-ring->published;
    if(n>ring->largest)ring->largest=n;
    ring->published=ring->prepared;ring->writes++;
}
#define atomic_inc(p) (++*(p))
''' + batch + '\n' + funcs + r'''
static void submit(struct ath12k_dp *dp,u8 id,struct ath12k_wifi7_tx_batch *batch){
    struct dp_tx_ring *tx_ring=&dp->tx_ring[id];
    struct hal_srng *tcl_ring=&dp->hal->srng_list[tx_ring->tcl_data_ring.ring_id];
    struct ath12k_pdev_dp *dp_pdev=&tcl_ring->pdev;
    struct {u8 ring_id;} ti={id};
    spin_lock_bh(&tcl_ring->lock);
    ath12k_hal_srng_access_begin(dp->ab,tcl_ring);
    tcl_ring->prepared++;
''' + enqueue + r'''
}
static void full(struct ath12k_dp *dp,u8 id){
    struct hal_srng *ring=&dp->hal->srng_list[dp->tx_ring[id].tcl_data_ring.ring_id];
    spin_lock_bh(&ring->lock);ath12k_hal_srng_access_begin(dp->ab,ring);
    ath12k_wifi7_tx_publish(dp,id,ring);spin_unlock_bh(&ring->lock);
}
static void init(void){
    memset(devices,0,sizeof(devices));memset(hals,0,sizeof(hals));locks=0;
    for(unsigned d=0;d<DEVICES;d++){
        devices[d].ab=&bases[d];devices[d].hal=&hals[d];bases[d].id=d;
        for(unsigned r=0;r<RINGS;r++)devices[d].tx_ring[r].tcl_data_ring.ring_id=r;
    }
}
static unsigned writes(void){
    unsigned total=0;
    for(unsigned d=0;d<DEVICES;d++)for(unsigned r=0;r<RINGS;r++){
        assert(devices[d].device_stats.tx_doorbells[r]==hals[d].srng_list[r].writes);
        total+=hals[d].srng_list[r].writes;
    }
    return total;
}
static void drained(void){
    assert(!locks);
    for(unsigned d=0;d<DEVICES;d++)for(unsigned r=0;r<RINGS;r++){
        assert(!devices[d].tx_ring[r].hp_pending);
        assert(hals[d].srng_list[r].published==hals[d].srng_list[r].prepared);
    }
}
''' + flags + r'''
struct ieee80211_hdr {uint16_t frame_control;};
struct ieee80211_tx_info {uint32_t flags;struct {uint32_t flags;} control;};
struct ieee80211_sta {unsigned id;};
struct sk_buff {
    struct ieee80211_hdr hdr;void *data;struct ieee80211_tx_info info;
    unsigned device, ring, fanout;bool fail;
};
#define IEEE80211_SKB_CB(s) (&(s)->info)
static bool ieee80211_is_data_present(uint16_t fc){return (fc&0x4c)==0x08;}
struct ieee80211_tx_control {struct ieee80211_sta *sta;};
struct ieee80211_sub_if_data {bool running;unsigned long flags;};
struct sta_info {struct ieee80211_sta sta;bool removed;};
struct ieee80211_txq {struct ieee80211_sta *sta;struct ieee80211_sub_if_data *vif;unsigned ac,n,next;unsigned long flags;struct sk_buff frames[MAX_FRAMES];};
struct ieee80211_local;
struct ieee80211_hw {struct ieee80211_local *local;struct ieee80211_txq *queues[4];unsigned n,next,returned,ac;bool active;};
struct ieee80211_ops {void (*txq_push)(struct ieee80211_hw *,struct ieee80211_txq *);};
struct tasklet_struct {bool scheduled;};
typedef unsigned atomic_t;
struct ieee80211_local {struct ieee80211_hw hw;struct ieee80211_ops *ops;int handle_wake_tx_queue_lock;bool in_reconfig,quiescing,suspended,started,txq_wake_disabled;struct tasklet_struct txq_wake_tasklet;atomic_t txq_wake_acs;};
#define IEEE80211_NUM_ACS 4
#define IEEE80211_SDATA_IN_DRIVER BIT(0)
#define IEEE80211_TXQ_DIRTY 1
#define READ_ONCE(v) (v)
#define container_of(p,t,m) ((t *)((char *)(p)-offsetof(t,m)))
#define from_tasklet(v,t,m) container_of(t,struct ieee80211_local,m)
#define vif_to_sdata(v) (v)
#define get_bss_sdata(v) (v)
#define to_txq_info(q) (q)
#define ieee80211_sdata_running(v) ((v)->running)
static void set_bit(unsigned bit,unsigned long *flags){*flags|=1ul<<bit;}
static unsigned rcu_depth;
static bool softirq;
static bool in_serving_softirq(void){return softirq;}
static void atomic_or(unsigned v,atomic_t *a){*a|=v;}
static unsigned atomic_xchg(atomic_t *a,unsigned v){unsigned old=*a;*a=v;return old;}
static void tasklet_schedule(struct tasklet_struct *t){t->scheduled=true;}
static void rcu_read_lock(void){rcu_depth++;}
static void rcu_read_unlock(void){assert(rcu_depth);rcu_depth--;}
static struct ieee80211_local *hw_to_local(struct ieee80211_hw *hw){return hw->local;}
static void spin_lock(int *lock){assert(!*lock);*lock=1;}
static void spin_unlock(int *lock){assert(*lock);*lock=0;}
static void ieee80211_txq_schedule_start(struct ieee80211_hw *hw,unsigned ac){assert(hw->local->handle_wake_tx_queue_lock && !hw->active);hw->active=true;hw->ac=ac;}
static struct ieee80211_txq *ieee80211_next_txq(struct ieee80211_hw *hw,unsigned ac){
    assert(hw->active && ac==hw->ac);
    if(hw->next<hw->n&&hw->queues[hw->next]->ac==ac)return hw->queues[hw->next++];
    return NULL;
}
static void ieee80211_return_txq(struct ieee80211_hw *hw,struct ieee80211_txq *q,bool force){assert(hw->active && !force && q->next<=q->n);drained();hw->returned++;}
static void ieee80211_txq_schedule_end(struct ieee80211_hw *hw,unsigned ac){assert(hw->active && ac==hw->ac);hw->active=false;}
static bool check_failed_boundary;
static struct sk_buff *ieee80211_tx_dequeue(struct ieee80211_hw *hw,struct ieee80211_txq *q){
    assert(hw->active && hw->local->handle_wake_tx_queue_lock);
    if(check_failed_boundary && q->next==ATH12K_TX_BATCH_LIMIT)drained();
    return q->next<q->n?&q->frames[q->next++]:NULL;
}
static unsigned direct_count, batch_count, failures;
static void ath12k_wifi7_mac_tx(struct ieee80211_hw *hw,struct ieee80211_tx_control *control,struct sk_buff *skb,struct ath12k_wifi7_tx_batch *batch){
    assert(hw->active && control->sta);
    if(!batch){drained();direct_count++;}else batch_count++;
    if(skb->fail){failures++;return;}
    for(unsigned i=0;i<skb->fanout;i++)submit(&devices[(skb->device+i)%DEVICES],(u8)skb->ring,batch);
}
static void drv_tx(struct ieee80211_local *local,struct ieee80211_tx_control *control,struct sk_buff *skb){ath12k_wifi7_mac_tx(&local->hw,control,skb,NULL);}
''' + defer + '\n' + scheduler + r'''
static struct sk_buff normal(void){return (struct sk_buff){.hdr={.frame_control=0x08},.info={.flags=IEEE80211_TX_CTL_HW_80211_ENCAP},.fanout=1};}
static uint32_t rng=0x4c2b9d1u;
static unsigned rand32(void){rng^=rng<<13;rng^=rng>>17;rng^=rng<<5;return rng;}
int main(void){
    unsigned cases=0;
    /* Exact threshold and final short batch; every device/ring. */
    for(unsigned d=0;d<DEVICES;d++)for(unsigned r=0;r<RINGS;r++)for(unsigned n=0;n<128;n++){
        struct ath12k_wifi7_tx_batch batch={0};init();
        for(unsigned i=0;i<n;i++)submit(&devices[d],r,&batch);
        ath12k_wifi7_tx_batch_flush(&batch);drained();
        assert(writes()==(n+ATH12K_TX_BATCH_LIMIT-1)/ATH12K_TX_BATCH_LIMIT);
        assert(hals[d].srng_list[r].largest<=ATH12K_TX_BATCH_LIMIT);cases++;
    }
    /* Two simultaneous logical batches, other rings, full-ring publication,
     * direct publication and arbitrary completion of the batch scopes. */
    for(unsigned trial=0;trial<4096;trial++){
        struct ath12k_wifi7_tx_batch a={0},b={0};init();unsigned accepted=0,fulls=0;
        for(unsigned i=0;i<128;i++){
            unsigned op=rand32()%6,d=rand32()%DEVICES,r=rand32()%RINGS;
            switch(op){case 0:submit(&devices[d],r,&a);accepted++;break;
                case 1:submit(&devices[d],r,&b);accepted++;break;
                case 2:submit(&devices[d],r,NULL);accepted++;break;
                case 3:full(&devices[d],r);fulls++;break;
                case 4:ath12k_wifi7_tx_batch_flush(&a);break;
                case 5:ath12k_wifi7_tx_batch_flush(&b);break;}
        }
        ath12k_wifi7_tx_batch_flush(&a);ath12k_wifi7_tx_batch_flush(&b);drained();
        assert(writes()<=accepted+fulls);cases++;
    }
    /* A direct publication may occur after enqueue, before its owner records
     * the ring. It must not be repeated by the subsequent batch flush. */
    init();struct ath12k_wifi7_tx_batch late={0};submit(&devices[0],0,NULL);
    ath12k_wifi7_tx_batch_record(&late,&devices[0],0);ath12k_wifi7_tx_batch_flush(&late);drained();assert(writes()==1);cases++;
    /* Exercise every frame category and explicit ordering/PS boundary. */
    struct sk_buff s=normal();s.data=&s.hdr;assert(ieee80211_tx_can_batch(&s));
    s.info.flags=0;assert(ieee80211_tx_can_batch(&s));
    for(unsigned fc=0;fc<256;fc+=4){s.hdr.frame_control=fc;assert(ieee80211_tx_can_batch(&s)==ieee80211_is_data_present(fc));cases++;}
    const uint32_t flags[]={IEEE80211_TX_CTL_REQ_TX_STATUS,IEEE80211_TX_CTL_CLEAR_PS_FILT,IEEE80211_TX_CTL_SEND_AFTER_DTIM,IEEE80211_TX_CTL_INJECTED,IEEE80211_TX_CTL_RATE_CTRL_PROBE,IEEE80211_TX_INTFL_OFFCHAN_TX_OK,IEEE80211_TX_INTFL_RETRIED,IEEE80211_TX_CTL_NO_PS_BUFFER,IEEE80211_TX_INTFL_RETRANSMISSION,IEEE80211_TX_INTFL_MLME_CONN_TX,IEEE80211_TX_INTFL_NL80211_FRAME_TX,IEEE80211_TX_CTL_TX_OFFCHAN,IEEE80211_TX_STATUS_EOSP};
    const uint32_t ctrl[]={IEEE80211_TX_CTRL_PORT_CTRL_PROTO,IEEE80211_TX_CTRL_PS_RESPONSE,IEEE80211_TX_CTRL_RATE_INJECT,IEEE80211_TX_CTRL_DONT_REORDER,IEEE80211_TX_CTRL_DONT_USE_RATE_MASK};
    for(unsigned i=0;i<sizeof(flags)/sizeof(*flags);i++){s=normal();s.data=&s.hdr;s.info.flags|=flags[i];assert(!ieee80211_tx_can_batch(&s));cases++;}
    for(unsigned i=0;i<sizeof(ctrl)/sizeof(*ctrl);i++){s=normal();s.data=&s.hdr;s.info.control.flags=ctrl[i];assert(!ieee80211_tx_can_batch(&s));cases++;}
    struct ieee80211_sta sta={0};
    for(unsigned trial=0;trial<1024;trial++){
        struct ieee80211_txq q[3]={0};struct ieee80211_ops ops={.txq_push=ath12k_wifi7_tx_push_queue};struct ieee80211_local local={.ops=&ops};struct ieee80211_hw *hw=&local.hw;hw->local=&local;init();
        direct_count=batch_count=failures=0;unsigned total=0,expected_fail=0,expected_direct=0;
        hw->n=3;for(unsigned i=0;i<hw->n;i++){
            q[i].sta=&sta;q[i].ac=trial%4;q[i].n=rand32()%MAX_FRAMES;hw->queues[i]=&q[i];total+=q[i].n;
            for(unsigned j=0;j<q[i].n;j++){
                struct sk_buff *f=&q[i].frames[j];*f=normal();f->data=&f->hdr;f->device=rand32()%DEVICES;f->ring=rand32()%RINGS;f->fanout=1+rand32()%DEVICES;
                if(rand32()%5==0){f->fail=true;expected_fail++;}
                if(rand32()%7==0){f->info.control.flags=IEEE80211_TX_CTRL_PORT_CTRL_PROTO;expected_direct++;}
            }
        }
        ieee80211_handle_wake_tx_queue(hw,&q[0]);drained();assert(!local.handle_wake_tx_queue_lock&&!hw->active&&hw->returned==hw->n);
        assert(direct_count==expected_direct&&failures==expected_fail&&batch_count+direct_count==total);cases++;
    }
    /* All failed frames after one successful enqueue still force publication
     * at the bounded dequeue limit; final queue stop flushes short batches. */
    init();struct ieee80211_txq q={.sta=&sta,.n=128};struct ieee80211_ops ops={.txq_push=ath12k_wifi7_tx_push_queue};struct ieee80211_local local={.ops=&ops,.hw={.n=1,.queues={&q}}};local.hw.local=&local;
    for(unsigned i=0;i<q.n;i++){q.frames[i]=normal();q.frames[i].data=&q.frames[i].hdr;q.frames[i].fail=i!=0;}
    check_failed_boundary=true;ieee80211_handle_wake_tx_queue(&local.hw,&q);drained();assert(writes()==1);cases++;
    check_failed_boundary=false;
    /* Completion-triggered scheduling must reuse batching, including all ACs,
     * and retain the original lifecycle and removed-station gates. */
    for(unsigned mask=0;mask<256;mask++)for(unsigned batched=0;batched<2;batched++){
        struct sta_info station={.removed=!!(mask&64)};
        struct ieee80211_sub_if_data vif={.running=!(mask&16),.flags=(mask&32)?0:IEEE80211_SDATA_IN_DRIVER};
        struct ieee80211_txq qs[4]={0};
        struct ieee80211_ops completion_ops={.txq_push=batched?ath12k_wifi7_tx_push_queue:NULL};
        struct ieee80211_local l={.ops=&completion_ops,.started=!(mask&8),.in_reconfig=!!(mask&1),
            .quiescing=!!(mask&2),.suspended=!!(mask&4),.txq_wake_disabled=!!(mask&128)};
        l.hw.local=&l;l.hw.n=4;init();
        for(unsigned ac=0;ac<4;ac++){
            l.hw.queues[ac]=&qs[ac];qs[ac].ac=ac;qs[ac].sta=&station.sta;qs[ac].vif=&vif;qs[ac].n=3;
            for(unsigned i=0;i<3;i++){qs[ac].frames[i]=normal();qs[ac].frames[i].data=&qs[ac].frames[i].hdr;}
        }
        ieee80211_defer_txq_wake(&l,15);
        assert(l.txq_wake_tasklet.scheduled==!(mask&128));
        l.txq_wake_tasklet.scheduled=false;
        ieee80211_deferred_wake_txqs(&l.txq_wake_tasklet);drained();
        assert(!l.txq_wake_acs);
        assert(!rcu_depth&&!l.handle_wake_tx_queue_lock&&!l.hw.active);
        assert(l.hw.returned==((mask&128)?0:4));
        for(unsigned ac=0;ac<4;ac++){
            assert(qs[ac].next==(mask?0:3));
            assert(!!(qs[ac].flags&BIT(IEEE80211_TXQ_DIRTY))==(!(mask&128)&&!!(mask&63)));
        }
        assert(writes()==(mask?0:batched?4:12));cases++;
    }
    /* Forwarded arrivals share one deferred scheduling round. Test all
     * AC masks and frame counts, including the 16-descriptor boundary. */
    for(unsigned mask=1;mask<16;mask++)
    for(unsigned count=1;count<=32;count++){
        struct sta_info st={0};
        struct ieee80211_sub_if_data vif={.running=true,.flags=IEEE80211_SDATA_IN_DRIVER};
        struct ieee80211_txq qs[4]={0};
        struct ieee80211_ops batch_ops={.txq_push=ath12k_wifi7_tx_push_queue};
        struct ieee80211_local l={.ops=&batch_ops,.started=true};
        l.hw.local=&l;init();softirq=true;
        unsigned expected=0;
        for(unsigned ac=0;ac<4;ac++){
            if(!(mask&BIT(ac)))continue;
            l.hw.queues[l.hw.n++]=&qs[ac];qs[ac].ac=ac;qs[ac].sta=&st.sta;qs[ac].vif=&vif;
            expected+=(count+ATH12K_TX_BATCH_LIMIT-1)/ATH12K_TX_BATCH_LIMIT;
            for(unsigned i=0;i<count;i++){
                struct sk_buff *f=&qs[ac].frames[qs[ac].n++];
                *f=normal();f->data=&f->hdr;
                assert(ieee80211_txq_defer_arrival(&l,&st,f));
                ieee80211_defer_txq_wake(&l,BIT(ac));
                assert(!writes()&&!rcu_depth);
            }
        }
        assert(l.txq_wake_acs==mask&&l.txq_wake_tasklet.scheduled);
        l.txq_wake_tasklet.scheduled=false;
        ieee80211_deferred_wake_txqs(&l.txq_wake_tasklet);drained();
        assert(!l.txq_wake_acs&&!l.txq_wake_tasklet.scheduled&&writes()==expected);
        cases++;
    }
    for(unsigned f=0;f<64;f++){
        struct sta_info st={0};struct sk_buff skb=normal();skb.data=&skb.hdr;
        struct ieee80211_ops ops={.txq_push=f&1?ath12k_wifi7_tx_push_queue:NULL};
        struct ieee80211_local l={.ops=&ops};
        softirq=!!(f&2);
        skb.info.flags=f&4?IEEE80211_TX_CTL_HW_80211_ENCAP:0;
        if(f&8)skb.info.flags|=IEEE80211_TX_CTL_REQ_TX_STATUS;
        if(f&16)skb.info.control.flags=IEEE80211_TX_CTRL_PORT_CTRL_PROTO;
        assert(ieee80211_txq_defer_arrival(&l,f&32?&st:NULL,&skb)==(f==39));
        cases++;
    }
    printf("TX_DOORBELL_BATCH_PASS cases=%u limit=%u\n",cases,ATH12K_TX_BATCH_LIMIT);
}
'''
    args.output.mkdir(parents=True, exist_ok=True)
    source = args.output / 'fixture.c'
    obj = args.output / 'fixture.o'
    exe = args.output / 'fixture'
    source.write_text(code)
    subprocess.run(['/usr/local/bin/sccache', '/usr/bin/cc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror', '-c', str(source), '-o', str(obj)], check=True)
    subprocess.run(['/usr/local/bin/sccache', '/usr/bin/cc', str(obj), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
