#!/usr/bin/env python3
"""Exercise the actual bounded completion retirement and pending barrier."""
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
    tx = (args.source / 'drivers/net/wireless/ath/ath12k/wifi7/dp_tx.c').read_text()
    record = one(tx, r'^struct ath12k_wifi7_tx_completion \{.*?^\};')
    bound = one(tx, r'^#define ATH12K_TX_RETIRE_BATCH\s+\d+$')
    pending = one(tx, r'^static void\nath12k_wifi7_dp_tx_finish_pending\(.*?^\}')
    batch = one(tx, r'^static void\nath12k_wifi7_dp_tx_complete_batch\(.*?^\}')
    owner = one((args.source / 'drivers/net/wireless/ath/ath12k/dp_tx.h').read_text(),
                r'^struct ath12k_tx_completion_owner \{.*?^\};')
    completion = one((args.source / 'include/net/mac80211.h').read_text(),
                     r'^struct ieee80211_aql_completion \{.*?^\};')
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stddef.h>
#include <string.h>
typedef uint8_t u8;
#define ARRAY_SIZE(x) (sizeof(x)/sizeof((x)[0]))
#define min_t(t,a,b) ((t)(a)<(t)(b)?(t)(a):(t)(b))
struct ieee80211_hw {unsigned id;};
struct ieee80211_aql_owner {unsigned refs;};
struct ath12k_skb_cb {struct ieee80211_aql_owner *aql_owner;};
struct sk_buff {unsigned estimate,id;bool prepared,charged,finished;struct ath12k_skb_cb cb;};
struct hal_tx_status {unsigned unused;};
struct ath12k_tx_desc_params {struct sk_buff *skb;};
struct ath12k_pdev_dp {
    struct ieee80211_hw hw;
    unsigned num_tx_pending,tx_empty_waitq,finished,accounted;
};
struct ath12k_tx_completion_stats {unsigned retire_records,retire_batches,cookie_pool_locks;};
struct ath12k_dp {struct ath12k_pdev_dp pdev[3];struct {struct ath12k_tx_completion_stats tx_completion[4];} device_stats;};
struct dp_tx_ring {unsigned tcl_data_ring_id;};
struct hal_wbm_completion_ring_tx {unsigned symbol;struct sk_buff *skb;};
struct ath12k_tx_desc_info {struct hal_wbm_completion_ring_tx *status;};
static struct ath12k_tx_desc_info descriptors[40];
#define IEEE80211_SKB_CB(s) (s)
#define ATH12K_SKB_CB(s) (&(s)->cb)
#define ieee80211_info_get_tx_time_est(s) ((s)->estimate)
static struct ieee80211_hw *ath12k_pdev_dp_to_hw(struct ath12k_pdev_dp *p){return &p->hw;}
static bool locked;
static void leave_rcu(bool *held){assert(*held&&locked);locked=false;}
static bool enter_rcu(void){assert(!locked);locked=true;return true;}
#define guard(x) bool held __attribute__((cleanup(leave_rcu)))=enter_rcu
static unsigned credits,atomic_calls,wakes,decoded,transferred,prepared,finished,charge_calls;
static bool atomic_sub_and_test(unsigned count,unsigned *v)
{
    struct ath12k_pdev_dp *p=(void *)((char *)v - offsetof(struct ath12k_pdev_dp,num_tx_pending));
    assert(locked&&count&&count<=*v&&p->accounted+count<=p->finished);
    p->accounted+=count;credits+=count;++atomic_calls;
    return !(*v-=count);
}
static void wake_up(unsigned *q)
{
    struct ath12k_pdev_dp *p=(void *)((char *)q - offsetof(struct ath12k_pdev_dp,tx_empty_waitq));
    assert(!p->num_tx_pending&&p->accounted==p->finished);
    assert(!*q);++*q;++wakes;
}
''' + record + '\n' + owner + '\n' + completion + '\n' + bound + r'''
static struct ath12k_tx_desc_info *ath12k_wifi7_dp_tx_decode_record(struct ath12k_dp *dp,
    struct dp_tx_ring *ring,struct hal_wbm_completion_ring_tx *s,
    struct ath12k_wifi7_tx_completion *r)
{
    (void)dp;(void)ring;
    assert(locked);
    *r=(struct ath12k_wifi7_tx_completion){0};
    struct ath12k_tx_desc_info *desc=&descriptors[decoded++];
    desc->status=s;
    return s->symbol?desc:NULL;
}
static unsigned int ath12k_dp_tx_take_completed_batch(struct ath12k_dp *dp,
    struct ath12k_tx_completion_owner *owners,unsigned n)
{
    assert(locked&&decoded==transferred+n&&prepared==transferred);
    unsigned transfers=0;
    for(unsigned i=0;i<n;++i){
        struct ath12k_tx_completion_owner *o=&owners[i];
        o->pdev=NULL;
        if(!o->desc)continue;
        struct hal_wbm_completion_ring_tx *s=o->desc->status;
        unsigned p=(s->symbol-1)%3;
        o->pdev=&dp->pdev[p];
        ++transfers;
        o->params.skb=s->symbol>=4?s->skb:(void *)1;
    }
    transferred+=n;
    return transfers;
}
static void ath12k_wifi7_dp_tx_prepare_record(struct ath12k_dp *dp,struct dp_tx_ring *ring,
    struct ath12k_tx_completion_owner *o,struct ath12k_wifi7_tx_completion *r)
{
    (void)dp;(void)ring;
    assert(locked&&prepared<transferred);
    ++prepared;
    if(!o->pdev)return;
    r->return_status=o->desc->status->symbol>=4;
    if(r->return_status){
        struct sk_buff *skb=o->params.skb;
        assert(!skb->prepared);skb->prepared=true;
    }
}
static void ieee80211_tx_aql_complete_batch(const struct ieee80211_aql_completion *entries,
    unsigned n,bool wake)
{
    assert(locked&&wake&&n&&n<=ATH12K_TX_RETIRE_BATCH);++charge_calls;
    for(unsigned i=0;i<n;++i){
        struct sk_buff *s=entries[i].skb;
        assert(s->prepared&&!s->finished&&!s->charged&&s->estimate);
        assert(!s->cb.aql_owner&&entries[i].hw->id==s->id);
        assert(entries[i].owner&&entries[i].owner->refs);
        --entries[i].owner->refs;s->estimate=0;s->charged=true;
    }
}
static void ath12k_wifi7_dp_tx_finish_record(struct ath12k_dp *dp,
    struct hal_wbm_completion_ring_tx *s,struct ath12k_tx_completion_owner *o,struct ath12k_wifi7_tx_completion *r)
{
    (void)dp;
    assert(locked&&finished<prepared);
    ++finished;
    if(!o->pdev){assert(!s->symbol);return;}
    if(r->return_status){
        assert(s->skb==o->params.skb&&s->skb->prepared&&!s->skb->finished);
        assert(!s->skb->estimate&&!s->skb->cb.aql_owner);
        assert(s->skb->charged==(s->symbol<7));
        s->skb->finished=true;
    }
    ++o->pdev->finished;
}
''' + pending + '\n' + batch + r'''
static void trial(const unsigned *symbols,unsigned n,bool homogeneous)
{
    struct ath12k_dp dp={0};
    struct dp_tx_ring ring={.tcl_data_ring_id=2};
    struct hal_wbm_completion_ring_tx statuses[40]={0};
    struct sk_buff skbs[40]={0};
    struct ieee80211_aql_owner owner[3]={0};
    unsigned counts[3]={0},total=0,devices=0;
    credits=atomic_calls=wakes=decoded=transferred=prepared=finished=charge_calls=0;
    for(unsigned p=0;p<3;++p)dp.pdev[p].hw.id=p;
    for(unsigned i=0;i<n;++i){
        unsigned x=symbols[i];
        statuses[i]=(struct hal_wbm_completion_ring_tx){.symbol=x,.skb=&skbs[i]};
        if(!x)continue;
        unsigned p=(x-1)%3;
        ++counts[p];++total;
        skbs[i].id=p;
        if(x>=4&&x<7){skbs[i].estimate=4092;skbs[i].cb.aql_owner=&owner[p];++owner[p].refs;}
    }
    for(unsigned p=0;p<3;++p){
        dp.pdev[p].num_tx_pending=counts[p];devices+=!!counts[p];
    }
    ath12k_wifi7_dp_tx_complete_batch(&dp,&ring,statuses,n);
    assert(!locked&&credits==total&&wakes==devices&&decoded==n&&transferred==n&&prepared==n&&finished==n);
    for(unsigned i=0;i<n;++i)assert(skbs[i].finished==(symbols[i]>=4));
    for(unsigned p=0;p<3;++p)assert(!owner[p].refs&&!dp.pdev[p].num_tx_pending);
    for(unsigned i=0;i<4;++i){
        const struct ath12k_tx_completion_stats *st=&dp.device_stats.tx_completion[i];
        assert(st->retire_records==(i==2?n:0));
        assert(st->retire_batches==(i==2?(n+ATH12K_TX_RETIRE_BATCH-1)/ATH12K_TX_RETIRE_BATCH:0));
        assert(st->cookie_pool_locks==(i==2?total:0));
    }
    if(homogeneous){assert(atomic_calls==(n+ATH12K_TX_RETIRE_BATCH-1)/ATH12K_TX_RETIRE_BATCH);
        assert(charge_calls==atomic_calls);}
}
int main(void)
{
    unsigned symbols[40]={0},cases=0;
    for(unsigned seq=0;seq<1000000;++seq){
        unsigned x=seq;
        for(unsigned i=0;i<6;++i){symbols[i]=x%10;x/=10;}
        trial(symbols,6,false);++cases;
    }
    for(unsigned n=0;n<=40;++n){
        for(unsigned i=0;i<n;++i)symbols[i]=4;
        trial(symbols,n,true);++cases;
        for(unsigned i=0;i<n;++i)symbols[i]=(i*7+n)%10;
        trial(symbols,n,false);++cases;
    }
    printf("TX_RETIREMENT_BATCH_PASS cases=%u homogeneous_pending_updates_32=%u\n",
        cases,(32+ATH12K_TX_RETIRE_BATCH-1)/ATH12K_TX_RETIRE_BATCH);
}
'''
    c = args.output / 'tx-retirement.c'
    exe = args.output / 'tx-retirement'
    c.write_text(code)
    subprocess.run(['/usr/local/bin/sccache', 'cc', '-std=gnu11', '-O2', '-Wall',
                    '-Wextra', '-Werror', '-c', str(c), '-o', str(c.with_suffix('.o'))], check=True)
    subprocess.run(['cc', str(c.with_suffix('.o')), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
