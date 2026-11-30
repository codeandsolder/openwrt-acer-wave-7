#!/usr/bin/env python3
"""Exercise actual link completion accounting against the exact parent."""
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
    a = parser.parse_args()
    rel = 'drivers/net/wireless/ath/ath12k/wifi7/dp_tx.c'
    parent, candidate = [(d / rel).read_text() for d in (a.parent, a.candidate)]
    pattern = r'^static bool ath12k_wifi7_tx_retire\(.*?^\}'
    old = one(parent, pattern).replace('ath12k_wifi7_tx_retire(', 'retire_old(')
    new = one(candidate, pattern).replace('ath12k_wifi7_tx_retire(', 'retire_new(')
    record = one(candidate, r'^struct ath12k_wifi7_tx_completion \{.*?^\};')
    helper = one(candidate, r'^static void\nath12k_wifi7_tx_complete_link_stats\(.*?^\}')
    prepare = one(candidate, r'^static void\nath12k_wifi7_dp_tx_prepare_record\(.*?^\}')
    batch = one(candidate, r'^static void\nath12k_wifi7_dp_tx_complete_batch\(.*?^\}')
    assert prepare.index('*record = (struct ath12k_wifi7_tx_completion) {};') < prepare.index('ath12k_wifi7_tx_retire(')
    assert '&record->completed_link' in prepare
    order = ['guard(rcu)();', 'ath12k_wifi7_dp_tx_prepare_record(', 'ath12k_wifi7_tx_complete_link_stats(',
             'ieee80211_tx_aql_complete_batch(', 'ath12k_wifi7_dp_tx_finish_record(',
             'ath12k_wifi7_dp_tx_finish_pending(']
    assert [batch.index(x) for x in order] == sorted(batch.index(x) for x in order)
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef uint8_t u8;
struct stats {uint32_t tx_completed;};
struct ath12k_link_vif {struct stats link_stats; unsigned link_stats_lock;};
struct ath12k_vif {struct ath12k_link_vif *link[4];};
struct ieee80211_vif {struct ath12k_vif data;};
struct ath12k_skb_cb {struct ieee80211_vif *vif;unsigned link_id;};
struct sk_buff {struct ath12k_skb_cb cb;bool nonlinear,unmapped;};
struct ext {bool tso,final;};
struct ath12k_tx_desc_params {struct sk_buff *skb;struct ext *ext;};
struct ath12k_tx_completion_stats {unsigned completed,tso_completed,sg_completed;};
struct ath12k_dp {struct {struct ath12k_tx_completion_stats tx_completion[4];} device_stats;};
struct ath12k_pdev_dp {struct ath12k_dp *dp;};
struct hal_tx_status {unsigned dummy;};
#define ATH12K_SKB_CB(s) (&(s)->cb)
#define rcu_dereference(p) (assert(rcu), (p))
static bool rcu;
static unsigned locks,unmaps,tso_calls,returns;
static void spin_lock_bh(unsigned *p){assert(rcu&&!*p);*p=1;++locks;}
static void spin_unlock_bh(unsigned *p){assert(rcu&&*p==1);*p=0;}
static bool skb_is_nonlinear(struct sk_buff *s){return s->nonlinear;}
static struct ath12k_vif *ath12k_vif_to_ahvif(struct ieee80211_vif *v){return &v->data;}
static void ath12k_dp_tx_unmap(struct ath12k_dp *dp,struct sk_buff *s,struct ext *e){
    (void)dp;(void)e;assert(rcu&&!s->unmapped);s->unmapped=true;++unmaps;
}
static bool ath12k_dp_tx_tso_retire(struct ath12k_dp *dp,struct sk_buff *s,struct ext *e,bool ok,bool *batch_ok){
    (void)dp;assert(rcu&&e->tso&&!s->unmapped);++tso_calls;*batch_ok=ok;
    // The skb's VIF may cease to be usable after retirement. The RCU link
    // reference, acquired before this call, remains valid through the batch.
    s->cb.vif=NULL;
    return e->final;
}
''' + record + '\n' + old + '\n' + new + '\n' + helper + r'''
struct outcome {uint32_t count[3];unsigned locks,unmaps,tso,returns;struct ath12k_tx_completion_stats ring;};
static struct outcome run(const unsigned *symbols,unsigned n,bool changed,uint32_t initial){
    struct ath12k_link_vif links[3]={0};
    struct ieee80211_vif vif={0};
    for(unsigned i=0;i<3;i++){links[i].link_stats.tx_completed=initial;vif.data.link[i]=&links[i];}
    struct ath12k_dp dp={0};
    struct ath12k_pdev_dp pdev={.dp=&dp};
    struct ath12k_wifi7_tx_completion records[8]={0};
    struct sk_buff frames[8]={0};
    struct ext exts[8]={0};
    unsigned seen=0,total=0;
    locks=unmaps=tso_calls=returns=0;rcu=true;
    for(unsigned i=0;i<n;i++){
        unsigned x=symbols[i];
        if(!x)continue; // invalid completion: record remains zero
        unsigned link=(x-1)%4;
        bool no_vif=x==5, tso=x>=6;
        frames[i].cb=(struct ath12k_skb_cb){no_vif?NULL:&vif,link};
        frames[i].nonlinear=x==2;
        exts[i]=(struct ext){tso,x!=6};
        struct ath12k_wifi7_tx_completion *r=&records[i];
        r->params=(struct ath12k_tx_desc_params){&frames[i],&exts[i]};
        r->dp_pdev=&pdev;
        bool ok=(i%2)==0;
        if(changed)
            r->return_status=retire_new(&pdev,&r->params,2,ok,&r->batch_ok,&r->completed_link);
        else
            r->return_status=retire_old(&pdev,&r->params,2,ok,&r->batch_ok);
        assert(r->return_status==(x!=6)&&r->batch_ok==ok);
        returns+=r->return_status;
        if(!no_vif&&link<3)seen|=1u<<link,++total;
    }
    if(changed)ath12k_wifi7_tx_complete_link_stats(records,n);
    assert(locks==(changed?(unsigned)__builtin_popcount(seen):total));
    struct outcome out={.locks=locks,.unmaps=unmaps,.tso=tso_calls,.returns=returns,
        .ring=dp.device_stats.tx_completion[2]};
    for(unsigned i=0;i<3;i++){
        assert(!links[i].link_stats_lock);
        out.count[i]=links[i].link_stats.tx_completed;
    }
    rcu=false;
    return out;
}
static void check(const unsigned *symbols,unsigned n,uint32_t initial){
    struct outcome a=run(symbols,n,false,initial), b=run(symbols,n,true,initial);
    assert(!memcmp(a.count,b.count,sizeof(a.count))&&b.locks<=a.locks);
    assert(a.unmaps==b.unmaps&&a.tso==b.tso&&a.returns==b.returns);
    assert(!memcmp(&a.ring,&b.ring,sizeof(a.ring)));
}
int main(void){
    unsigned symbols[8]={0},cases=0;
    for(unsigned seq=0;seq<59049;seq++){ // 9^5 ordered mixed records
        unsigned x=seq;
        for(unsigned i=0;i<5;i++){symbols[i]=x%9;x/=9;}
        check(symbols,5,0);
        check(symbols,5,UINT32_MAX-2); // modulo-u32 wrap preserved
        cases+=2;
    }
    for(unsigned n=0;n<=8;n++){
        for(unsigned i=0;i<n;i++)symbols[i]=1;
        check(symbols,n,0);++cases;
        for(unsigned i=0;i<n;i++)symbols[i]=(i*7+n)%9;
        check(symbols,n,0);++cases;
    }
    for(unsigned i=0;i<8;i++)symbols[i]=1;
    struct outcome a=run(symbols,8,false,0),b=run(symbols,8,true,0);
    assert(a.locks==8&&b.locks==1&&b.count[0]==8);
    printf("LINK_COMPLETION_STATS_PASS cases=%u homogeneous_locks=%u->%u\n",cases,a.locks,b.locks);
}
'''
    a.output.mkdir(parents=True, exist_ok=True)
    src, obj, exe = (a.output / name for name in ('fixture.c', 'fixture.o', 'fixture'))
    src.write_text(code)
    subprocess.run(['/usr/local/bin/sccache', 'cc', '-std=gnu11', '-O2', '-Wall', '-Wextra',
                    '-Werror', '-c', str(src), '-o', str(obj)], check=True)
    subprocess.run(['cc', str(obj), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
