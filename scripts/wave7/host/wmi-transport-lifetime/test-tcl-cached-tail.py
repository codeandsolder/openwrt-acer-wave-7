#!/usr/bin/env python3
"""Exercise actual source-ring reservation/publication against monotonic owners."""
import argparse
from pathlib import Path
import re
import subprocess


def one(text, pattern):
    hits = re.findall(pattern, text, re.M | re.S)
    if len(hits) != 1:
        raise ValueError(f'expected unique source: {pattern}')
    return hits[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('parent', type=Path)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    rel = 'drivers/net/wireless/ath/ath12k'
    old, new = [(d / rel / 'wifi7/dp_tx.c').read_text() for d in (args.parent, args.candidate)]
    hal = (args.parent / rel / 'hal.c').read_text()
    assert hal == (args.candidate / rel / 'hal.c').read_text()
    begin = one(hal, r'^void ath12k_hal_srng_access_begin\(.*?^\}')
    end = one(hal, r'^void ath12k_hal_srng_access_end\(.*?^\}')
    get = one(hal, r'^void \*ath12k_hal_srng_src_get_next_entry\(.*?^\}')
    assert 'srng->u.src_ring.cached_tp =\n\t\t\t*(volatile u32 *)srng->u.src_ring.tp_addr;' in begin
    assert end.count('srng->u.src_ring.last_tp =\n\t\t\t\t*(volatile u32 *)srng->u.src_ring.tp_addr;') == 2
    assert 'srng->u.src_ring.hp = 0;' in hal and 'srng->u.src_ring.cached_tp = 0;' in hal
    assert 'hal_tcl_desc = ath12k_wifi7_tx_reserve(ab, tcl_ring);' in new
    assert 'ath12k_hal_srng_access_begin(ab, ring);\n\tif (ath12k_hal_srng_src_num_free(ab, ring, false) < l->count)' in new
    reserve = one(new, r'^static void \*\nath12k_wifi7_tx_reserve\(.*?^\}')
    publish_pattern = r'^static void ath12k_wifi7_tx_publish\(.*?^\}'
    flush_pattern = r'^void ath12k_wifi7_tx_batch_flush\(.*?^\}'
    old_pub, new_pub = [one(t, publish_pattern) for t in (old,new)]
    old_flush, new_flush = [one(t, flush_pattern) for t in (old,new)]
    batch = one((args.candidate / rel / 'wifi7/dp_tx.h').read_text(),
                r'^#define ATH12K_TX_BATCH_LIMIT .*?^};')
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef uint32_t u32;
typedef uint8_t u8;
#define likely(x) (x)
#define lockdep_assert_held(p) assert(*(p))
struct ath12k_base {unsigned id;};
struct hal_srng {
    u32 *ring_base_vaddr,ring_size,entry_size;
    int lock;
    union {struct {u32 hp,cached_tp,reap_hp,last_tp;} src_ring;} u;
    uint64_t head,tail,published,cached;
    unsigned reads,writes,prepared;
};
struct hal {struct hal_srng srng_list[4];};
struct dp_tx_ring {struct {unsigned ring_id;} tcl_data_ring;bool hp_pending;};
struct ath12k_dp {
    struct ath12k_base *ab;struct hal *hal;
    struct dp_tx_ring tx_ring[4];
    struct {unsigned tx_doorbells[4];} device_stats;
};
static u32 memory[1024*12];
static unsigned index_of(struct hal_srng *r,uint64_t seq){
    return (seq%(r->ring_size/r->entry_size))*r->entry_size;
}
static void spin_lock_bh(int *lock){assert(!*lock);*lock=1;}
static void spin_unlock_bh(int *lock){assert(*lock);*lock=0;}
static void ath12k_hal_srng_access_begin(struct ath12k_base *ab,struct hal_srng *r){
    assert(ab&&r->lock);
    r->u.src_ring.cached_tp=index_of(r,r->tail);
    r->cached=r->tail;
    ++r->reads;
}
static void ath12k_hal_srng_access_end(struct ath12k_base *ab,struct hal_srng *r){
    assert(ab&&r->lock&&r->published<=r->head);
    r->u.src_ring.last_tp=index_of(r,r->tail);
    r->published=r->head;
    ++r->reads;++r->writes;
}
''' + get.replace('{\n\tvoid *desc;', '{\n\t(void)ab;\n\tvoid *desc;') + '\n' + batch + '\n' + reserve + '\n' + old_pub.replace('ath12k_wifi7_tx_publish(', 'old_publish(') + '\n' + old_flush.replace('ath12k_wifi7_tx_batch_flush(', 'old_flush(').replace('ath12k_wifi7_tx_publish(', 'old_publish(') + '\n' + new_pub + '\n' + new_flush + r'''
static void init_ring(struct hal_srng *r,unsigned n,unsigned stride,uint64_t cached,
                      uint64_t tail,uint64_t published,uint64_t head){
    *r=(struct hal_srng){.ring_base_vaddr=memory,.ring_size=n*stride,.entry_size=stride,
        .head=head,.tail=tail,.published=published,.cached=cached};
    r->u.src_ring.hp=index_of(r,head);
    r->u.src_ring.reap_hp=index_of(r,head);
    r->u.src_ring.cached_tp=index_of(r,cached);
}
static void check_ring(struct hal_srng *r){
    assert(r->cached<=r->tail&&r->tail<=r->published&&r->published<=r->head);
    assert(r->head-r->cached<r->ring_size/r->entry_size);
    assert(r->u.src_ring.hp==index_of(r,r->head));
    assert(r->u.src_ring.cached_tp==index_of(r,r->cached));
}
static bool submit(struct ath12k_dp *dp,unsigned id,bool candidate){
    struct hal_srng *r=&dp->hal->srng_list[id];
    unsigned n=r->ring_size/r->entry_size;
    bool free=r->head-r->tail<n-1;
    unsigned want=index_of(r,r->head);
    void *entry;
    spin_lock_bh(&r->lock);
    if(candidate){
        entry=ath12k_wifi7_tx_reserve(dp->ab,r);
    }else{
        ath12k_hal_srng_access_begin(dp->ab,r);
        entry=ath12k_hal_srng_src_get_next_entry(dp->ab,r);
    }
    assert(!!entry==free);
    if(entry){
        assert(entry==r->ring_base_vaddr+want);
        ++r->head;
        dp->tx_ring[id].hp_pending=true;
        assert(r->u.src_ring.reap_hp==r->u.src_ring.hp);
    }else{
        if(candidate){
            ath12k_wifi7_tx_publish(dp,id,r);
            r->cached=r->tail;
        }else old_publish(dp,id,r);
    }
    spin_unlock_bh(&r->lock);
    check_ring(r);
    return free;
}
static void publish(struct ath12k_dp *dp,unsigned id,bool candidate){
    struct hal_srng *r=&dp->hal->srng_list[id];
    spin_lock_bh(&r->lock);
    if(candidate){
        ath12k_wifi7_tx_publish(dp,id,r);
        r->cached=r->tail;
    }else old_publish(dp,id,r);
    spin_unlock_bh(&r->lock);
    assert(!dp->tx_ring[id].hp_pending);
    assert(r->published==r->head);
    check_ring(r);
}
static void init_dp(struct ath12k_dp *dp,struct hal *h,struct ath12k_base *ab){
    *dp=(struct ath12k_dp){.ab=ab,.hal=h};
    for(unsigned i=0;i<4;i++)dp->tx_ring[i].tcl_data_ring.ring_id=i;
}
static uint32_t rng=0x5ca190d1;
static unsigned random32(void){rng^=rng<<13;rng^=rng>>17;rng^=rng<<5;return rng;}
int main(void){
    struct ath12k_base ab={0};struct hal a,b;struct ath12k_dp x,y;
    unsigned cases=0,steps=0;
    uint64_t old_reads=0,new_reads=0;
    for(unsigned n=2;n<=33;n++)
    for(unsigned stride=1;stride<=12;stride++)
    for(unsigned cached=0;cached<n;cached++)
    for(unsigned h=0;h<n;h++)
    for(unsigned t=0;t<=h;t++){
        init_dp(&x,&a,&ab);init_dp(&y,&b,&ab);
        init_ring(&a.srng_list[0],n,stride,cached,cached+t,cached+h,cached+h);
        b.srng_list[0]=a.srng_list[0];
        assert(submit(&x,0,false)==submit(&y,0,true));
        assert(a.srng_list[0].head==b.srng_list[0].head);
        assert(a.srng_list[0].published==b.srng_list[0].published);
        publish(&x,0,false);publish(&y,0,true);
        assert(a.srng_list[0].writes==b.srng_list[0].writes);
        old_reads+=a.srng_list[0].reads;new_reads+=b.srng_list[0].reads;
        ++cases;
    }
    for(unsigned n=2;n<=1024;n=n<32?n+1:n*2){
        init_dp(&x,&a,&ab);init_dp(&y,&b,&ab);
        for(unsigned i=0;i<4;i++){
            init_ring(&a.srng_list[i],n,7,0,0,0,0);
            b.srng_list[i]=a.srng_list[i];
        }
        for(unsigned k=0;k<20000;k++){
            unsigned i=random32()%4,action=random32()%5;
            struct hal_srng *ra=&a.srng_list[i],*rb=&b.srng_list[i];
            if(action==0){
                uint64_t available=ra->published-ra->tail;
                unsigned consume=random32()%(available+1);
                ra->tail+=consume;rb->tail+=consume;
            }else if(action==1){
                publish(&x,i,false);publish(&y,i,true);
            }else if(action==2){
                struct ath12k_wifi7_tx_batch ba={0},bb={0};
                for(unsigned j=0;j<4;j++){
                    ba.rings[j].dp=&x;bb.rings[j].dp=&y;
                    ba.rings[j].ring_id=bb.rings[j].ring_id=j;
                }
                ba.nr_rings=bb.nr_rings=4;
                old_flush(&ba);ath12k_wifi7_tx_batch_flush(&bb);
                for(unsigned j=0;j<4;j++){
                    struct hal_srng *p=&b.srng_list[j];
                    /* If flushed, last_tp is the actual sampled consumer. */
                    if(p->u.src_ring.cached_tp==index_of(p,p->tail))p->cached=p->tail;
                    assert(a.srng_list[j].published==p->published);
                    assert(x.device_stats.tx_doorbells[j]==y.device_stats.tx_doorbells[j]);
                    check_ring(p);
                }
                assert(!ba.nr_rings&&!bb.nr_rings);
            }else{
                assert(submit(&x,i,false)==submit(&y,i,true));
            }
            assert(ra->head==rb->head&&ra->published==rb->published&&ra->writes==rb->writes);
            check_ring(ra);check_ring(rb);++steps;
        }
        for(unsigned i=0;i<4;i++){
            old_reads+=a.srng_list[i].reads;new_reads+=b.srng_list[i].reads;
        }
    }
    assert(new_reads<old_reads);
    printf("TCL_CACHED_TAIL_PASS states=%u mixed_steps=%u old_reads=%llu new_reads=%llu\n",
           cases,steps,(unsigned long long)old_reads,(unsigned long long)new_reads);
}
'''
    args.output.mkdir(parents=True,exist_ok=True)
    src,obj,exe=[args.output/x for x in ('fixture.c','fixture.o','fixture')]
    src.write_text(code)
    subprocess.run(['sccache','gcc','-std=gnu11','-O2','-Wall','-Wextra','-Werror',
                    '-c',str(src),'-o',str(obj)],check=True)
    subprocess.run(['gcc',str(obj),'-o',str(exe)],check=True)
    subprocess.run([str(exe)],check=True)


if __name__=='__main__':
    main()
