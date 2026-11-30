#!/usr/bin/env python3
"""Exercise the actual mac80211 AQL charge and ath12k retirement helpers."""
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
    parser.add_argument('--coalesced-wake', action='store_true', help='require one wake request per charged hardware run')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    root = args.source
    mac = root / 'net/mac80211'
    driver = root / 'drivers/net/wireless/ath/ath12k'
    sta = (mac / 'sta_info.c').read_text()
    owner = one((mac / 'sta_info.h').read_text(), r'^struct ieee80211_aql_owner \{.*?^\};')
    completion = one((root / 'include/net/mac80211.h').read_text(), r'^struct ieee80211_aql_completion \{.*?^\};')
    helpers = '\n'.join(one(sta, rf'^(?:static )?(?:void|struct ieee80211_aql_owner \*\n)\s*{name}\(.*?^\}}') for name in (
        'ieee80211_aql_update_pending_airtime', 'ieee80211_sta_update_pending_airtime',
        'ieee80211_tx_aql_get', 'ieee80211_tx_aql_put_many', 'ieee80211_tx_aql_put', 'ieee80211_tx_aql_clone',
        'ieee80211_tx_aql_complete_batch', 'ieee80211_tx_aql_complete'))
    if args.coalesced_wake:
        helpers = one(sta, r'^static void ieee80211_aql_wake_local\(.*?^\}') + '\n' + helpers
    core = (driver / 'core.h').read_text()
    retire = one(core, r'^static inline void ath12k_tx_aql_complete\(.*?^\}')
    free = one(core, r'^static inline void ath12k_free_txskb\(.*?^\}')
    op = one((driver / 'wifi7/hw.c').read_text(), r'^static void\s+ath12k_wifi7_mac_tx\(.*?^\}')
    tx = (driver / 'wifi7/dp_tx.c').read_text()
    prepare = one(tx, r'^static void\nath12k_wifi7_dp_tx_prepare_record\(.*?^\}')
    complete = one(tx, r'^static void\nath12k_wifi7_dp_tx_complete_batch\(.*?^\}')
    wmi = one((driver / 'wmi.c').read_text(), r'^static int wmi_process_mgmt_tx_comp\(.*?^\}')
    mgmt = one((driver / 'mac.c').read_text(), r'^static void ath12k_mac_tx_mgmt_free\(.*?^\}')
    assert op.index('ieee80211_tx_aql_get(') < op.index('ath12k_free_txskb(')
    assert op.index('ieee80211_tx_aql_clone(') < op.index('ath12k_wifi7_dp_tx(tmp_dp_pdev')
    assert op.index('ath12k_wifi7_dp_tx(tmp_dp_pdev') < op.index('ath12k_tx_aql_complete(hw, msdu_copied')
    assert 'ath12k_wifi7_tx_retire(' in prepare
    assert complete.index('guard(rcu)();') < complete.index('ath12k_wifi7_dp_tx_prepare_record(')
    if 'ath12k_dp_tx_take_completed_batch(' in complete:
        assert complete.index('guard(rcu)();') < complete.index('ath12k_dp_tx_take_completed_batch(')
        assert complete.index('ath12k_dp_tx_take_completed_batch(') < complete.index('ath12k_wifi7_dp_tx_prepare_record(')
    else:
        assert prepare.index('ath12k_dp_tx_take_completed(') < prepare.index('ath12k_wifi7_tx_retire(')
    assert complete.index('ath12k_wifi7_dp_tx_prepare_record(') < complete.index('ieee80211_tx_aql_complete_batch(')
    assert complete.index('ieee80211_tx_aql_complete_batch(') < complete.index('ath12k_wifi7_dp_tx_finish_record(')
    assert complete.index('ath12k_wifi7_dp_tx_finish_record(') < complete.index('ath12k_wifi7_dp_tx_finish_pending(')
    for fn in (wmi, mgmt):
        assert fn.index('ath12k_tx_aql_complete(') < fn.index('memset(&info->status')
    cleanup = (driver / 'dp.c').read_text()
    assert 'ieee80211_tx_aql_put(skb_cb->aql_owner);' in cleanup
    assert 'ath12k_tx_aql_complete(ath12k_ar_to_hw(ar), skb, false);' in cleanup
    util = (mac / 'util.c').read_text()
    assert 'for (ac = 0; ac < IEEE80211_NUM_ACS; ac++)\n\t\tieee80211_handle_wake_tx_queue_ac(local, ac, true);' in util
    assert 'tasklet_kill(&local->aql_txq_tasklet);' in (mac / 'main.c').read_text()
    code = f'#define COALESCED_WAKE {int(args.coalesced_wake)}\n' + r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef struct { int value; } atomic_t;
typedef struct { unsigned value; } refcount_t;
#define IEEE80211_NUM_ACS 4
#define U16_MAX UINT16_MAX
static unsigned atomic_updates, ref_updates;
#define NL80211_EXT_FEATURE_AQL 1
#define DEFERRED_AIRTIME_REPORT 1
#define READ_ONCE(x) (x)
#define container_of(p,t,m) ((t *)((char *)(p)-offsetof(t,m)))
static void atomic_add(int n,atomic_t *v){++atomic_updates;v->value+=n;}
static int atomic_sub_return(int n,atomic_t *v){++atomic_updates;return v->value-=n;}
static void atomic_sub(int n,atomic_t *v){++atomic_updates;v->value-=n;}
static int atomic_cmpxchg(atomic_t *v,int old,int new){int prior=v->value;if(prior==old)v->value=new;return prior;}
static void refcount_inc(refcount_t *r){assert(r->value);++r->value;}
static bool refcount_sub_and_test(unsigned n,refcount_t *r){assert(n && r->value>=n);++ref_updates;return !(r->value-=n);}
static unsigned freed, warns, schedules, statuses, wake_requests;
static void kfree(void *p){++freed;free(p);}
#define WARN_ONCE(x,...) ((x)?(++warns,true):false)
struct ieee80211_hw { struct ieee80211_local *local; bool wiphy; bool deferred; };
struct ieee80211_sta { unsigned unused; };
struct ieee80211_tx_info { u16 estimate; bool tx_time_mc; };
struct ath12k_skb_cb { struct ieee80211_aql_owner *aql_owner; };
struct sk_buff { struct ieee80211_tx_info info; struct ath12k_skb_cb cb; u8 ac; };
#define IEEE80211_SKB_CB(s) (&(s)->info)
#define ATH12K_SKB_CB(s) (&(s)->cb)
struct ieee80211_txq { unsigned unused; };
static void ieee80211_handle_wake_tx_queue(struct ieee80211_hw *h,struct ieee80211_txq *q){(void)h;(void)q;}
static void custom_wake(struct ieee80211_hw *h,struct ieee80211_txq *q){(void)h;(void)q;}
struct ieee80211_ops { void (*wake_tx_queue)(struct ieee80211_hw *,struct ieee80211_txq *); };
struct tasklet_struct { bool scheduled; };
struct ieee80211_local {
    struct ieee80211_hw hw;
    struct ieee80211_ops *ops;
    bool aql_wake_disabled;
    struct tasklet_struct aql_txq_tasklet;
    atomic_t aql_bc_pending_airtime,aql_total_pending_airtime,aql_ac_pending_airtime[4];
};
static void tasklet_schedule(struct tasklet_struct *t){++wake_requests;if(!t->scheduled){t->scheduled=true;++schedules;}}
static struct ieee80211_local *hw_to_local(struct ieee80211_hw *h){return h->local;}
static bool wiphy_ext_feature_isset(bool w,int f){assert(f==1);return w;}
#define ieee80211_hw_check(h,f) ((h)->deferred)
static u16 ieee80211_info_get_tx_time_est(struct ieee80211_tx_info *i){return i->estimate;}
static void ieee80211_info_set_tx_time_est(struct ieee80211_tx_info *i,u16 n){i->estimate=n;}
static u8 skb_get_queue_mapping(struct sk_buff *s){return s->ac;}
static void ieee80211_free_txskb(struct ieee80211_hw *h,struct sk_buff *s){assert(h && !s->info.estimate);++statuses;}
''' + owner + r'''
struct sta_info { struct ieee80211_sta sta; struct ieee80211_aql_owner *aql; };
''' + completion + '\n' + helpers + '\n' + retire + '\n' + free + r'''
static struct ieee80211_aql_owner *new_owner(void)
{
    struct ieee80211_aql_owner *o=calloc(1,sizeof(*o));assert(o);o->refs.value=1;return o;
}

/* Compare retirement against the individual charge API for all mixed
 * sequences. Include the maximum representable airtime, zero estimates,
 * different hardware, owners, ACs, multicast and deferred reports. */
static void mixed(unsigned seq,unsigned count,bool deferred,bool wake,
                  bool remove,bool batch,unsigned *atomics,unsigned *refs)
{
    struct ieee80211_ops ops={.wake_tx_queue=ieee80211_handle_wake_tx_queue};
    struct ieee80211_local l[2]={{.ops=&ops},{.ops=&ops}};
    struct sta_info a[2][2];
    struct sk_buff frames[32]={0};
    struct ieee80211_aql_completion entries[32];
    unsigned expected[2][2][4]={0};
    unsigned frees=freed, before=schedules;
    bool scheduled[2]={0};
    unsigned charged=0, runs=0, old_wakes=wake_requests;
    int last_hw=-1;
    for(unsigned h=0;h<2;++h){
        l[h].hw=(struct ieee80211_hw){.local=&l[h],.wiphy=true,.deferred=deferred};
        for(unsigned o=0;o<2;++o)a[h][o].aql=new_owner();
    }
    for(unsigned i=0;i<count;++i){
        unsigned symbol=seq&7;seq>>=3;
        unsigned h=symbol==4, o=symbol==2, ac=symbol==3?2:1;
        bool mc=symbol==5, unowned=symbol==6;
        u16 estimate=symbol==7?0:4092;
        struct sta_info *sta=mc||unowned?NULL:&a[h][o];
        frames[i].ac=ac;
        frames[i].info=(struct ieee80211_tx_info){estimate,mc};
        ieee80211_sta_update_pending_airtime(&l[h],sta,ac,estimate,false,mc);
        entries[i]=(struct ieee80211_aql_completion){.hw=&l[h].hw,
            .owner=ieee80211_tx_aql_get(sta?&sta->sta:NULL,&frames[i]),.skb=&frames[i]};
        if(sta)expected[h][o][ac]+=estimate;
        scheduled[h]|=estimate&&wake;
        if(estimate&&wake){
            ++charged;
            if((int)h!=last_hw){++runs;last_hw=(int)h;}
        }
    }
    if(remove)
        for(unsigned h=0;h<2;++h)for(unsigned o=0;o<2;++o)
            ieee80211_tx_aql_put(a[h][o].aql);
    unsigned olda=atomic_updates, oldr=ref_updates;
    if(batch)ieee80211_tx_aql_complete_batch(entries,count,wake);
    else for(unsigned i=0;i<count;++i)
        ieee80211_tx_aql_complete(entries[i].hw,entries[i].owner,entries[i].skb,wake);
    *atomics=atomic_updates-olda; *refs=ref_updates-oldr;
    for(unsigned i=0;i<count;++i)assert(!frames[i].info.estimate);
    assert(schedules-before==(unsigned)scheduled[0]+scheduled[1]);
    if(COALESCED_WAKE&&batch)assert(wake_requests-old_wakes==runs);
    else if(!batch||deferred)assert(wake_requests-old_wakes==charged);
    for(unsigned h=0;h<2;++h){
        assert(!l[h].aql_total_pending_airtime.value&&!l[h].aql_bc_pending_airtime.value);
        for(unsigned ac=0;ac<4;++ac)assert(!l[h].aql_ac_pending_airtime[ac].value);
        if(!remove)for(unsigned o=0;o<2;++o){
            struct ieee80211_aql_owner *owner=a[h][o].aql;
            assert(owner->refs.value==1);
            for(unsigned ac=0;ac<4;++ac){
                assert(!owner->pending[ac].value);
                assert(owner->completed[ac].value==(deferred?(int)expected[h][o][ac]:0));
            }
            ieee80211_tx_aql_put(owner);
        }
    }
    assert(freed-frees==4&&!warns);
}
int main(void)
{
    unsigned cases=0;
    for(unsigned ac=0;ac<4;++ac)
    for(unsigned est=0;est<=4092;est+=4)
    for(unsigned copies=0;copies<4;++copies)
    for(unsigned multicast=0;multicast<2;++multicast)
    for(unsigned remove=0;remove<2;++remove)
    for(unsigned deferred=0;deferred<2;++deferred)
    for(unsigned wake=0;wake<2;++wake){
        struct ieee80211_ops ops={.wake_tx_queue=ieee80211_handle_wake_tx_queue};
        struct ieee80211_local l={.ops=&ops};
        l.hw=(struct ieee80211_hw){.local=&l,.wiphy=true,.deferred=deferred};
        struct sta_info a={.aql=new_owner()},b={.aql=new_owner()};
        struct sk_buff frames[4]={0};
        struct ieee80211_aql_owner *o=a.aql;
        frames[0].ac=ac;
        frames[0].info=(struct ieee80211_tx_info){est,multicast};
        ieee80211_sta_update_pending_airtime(&l,multicast?NULL:&a,ac,est,false,multicast);
        frames[0].cb.aql_owner=ieee80211_tx_aql_get(multicast?NULL:&a.sta,&frames[0]);
        for(unsigned n=1;n<=copies;++n){
            frames[n]=frames[0];
            ieee80211_tx_aql_clone(&l.hw,frames[n].cb.aql_owner,&frames[n]);
        }
        unsigned amount=(copies+1)*est;
        assert(o->refs.value==1+(!multicast&&est?copies+1:0));
        assert(o->pending[ac].value==(multicast?0:(int)amount));
        assert(l.aql_bc_pending_airtime.value==(multicast?(int)amount:0));
        assert(l.aql_total_pending_airtime.value==(multicast?0:(int)amount));
        unsigned frees=freed, before=schedules;
        if(remove) ieee80211_tx_aql_put(o);
        for(unsigned n=copies+1;n>0;--n){
            unsigned idx=n-1;
            ath12k_tx_aql_complete(&l.hw,&frames[idx],wake);
            ath12k_free_txskb(&l.hw,&frames[idx]); /* second retirement is a no-op */
            assert(!frames[idx].cb.aql_owner);
            assert(b.aql->pending[ac].value==0); /* unrelated/reused station */
            assert(l.aql_total_pending_airtime.value==(multicast?0:(int)(idx*est)));
            assert(l.aql_ac_pending_airtime[ac].value==(multicast?0:(int)(idx*est)));
            assert(l.aql_bc_pending_airtime.value==(multicast?(int)(idx*est):0));
        }
        assert(schedules-before==!!(est&&wake));
        if(!remove){
            assert(o->refs.value==1 && !o->pending[ac].value);
            assert(o->completed[ac].value==(!multicast&&deferred?(int)amount:0));
            ieee80211_tx_aql_put(o);
        }
        ieee80211_tx_aql_put(b.aql);
        assert(freed-frees==2 && !warns);
        ++cases;
    }
    for(unsigned custom=0;custom<2;++custom)
    for(unsigned disabled=0;disabled<2;++disabled){
        struct ieee80211_ops ops={.wake_tx_queue=custom?custom_wake:ieee80211_handle_wake_tx_queue};
        struct ieee80211_local l={.ops=&ops,.aql_wake_disabled=disabled};
        l.hw=(struct ieee80211_hw){.local=&l,.wiphy=true};
        struct sta_info a={.aql=new_owner()};
        struct sk_buff s={.info={40,false},.ac=1};
        ieee80211_sta_update_pending_airtime(&l,&a,1,40,false,false);
        s.cb.aql_owner=ieee80211_tx_aql_get(&a.sta,&s);
        unsigned before=schedules;
        ath12k_free_txskb(&l.hw,&s);
        assert(schedules-before==(!custom&&!disabled));
        ieee80211_tx_aql_put(a.aql);
        ++cases;
    }

    unsigned batched=0, ba,br,sa,sr;
    for(unsigned seq=0;seq<32768;++seq)
    for(unsigned deferred=0;deferred<2;++deferred)
    for(unsigned remove=0;remove<2;++remove){
        mixed(seq,5,deferred,true,remove,false,&sa,&sr);
        mixed(seq,5,deferred,true,remove,true,&ba,&br);
        assert(ba<=sa&&br<=sr);
        if(deferred)assert(ba==sa&&br==sr);
        ++batched;
    }
    mixed(0,32,false,true,true,false,&sa,&sr);
    mixed(0,32,false,true,true,true,&ba,&br);
    assert(sa==96&&sr==32&&ba==6&&br==2);
    printf("AQL_BATCH_PASS mixed=%u max_airtime_atomic_updates=%u->%u ref_updates=%u->%u\n",batched,sa,ba,sr,br);
    unsigned old_wakes=wake_requests;
    mixed(0,8,true,true,false,false,&sa,&sr);
    unsigned individual_wakes=wake_requests-old_wakes;
    old_wakes=wake_requests;
    mixed(0,8,true,true,false,true,&ba,&br);
    unsigned batch_wakes=wake_requests-old_wakes;
    assert(individual_wakes==8&&batch_wakes==(COALESCED_WAKE?1:8));
    printf("AQL_WAKE_REQUESTS_PASS deferred_batch=%u->%u atomic_updates=%u->%u\n",
           individual_wakes,batch_wakes,sa,ba);
    mixed(0,0,false,false,false,true,&ba,&br);
    assert(!ba&&!br);
    printf("AQL_OWNER_PASS cases=%u status_returns=%u tasklet_wakes=%u\n",cases,statuses,schedules);
    return 0;
}
'''
    c = args.output / 'aql-owner.c'
    exe = args.output / 'aql-owner'
    c.write_text(code)
    subprocess.run(['/usr/local/bin/sccache', 'cc', '-std=gnu11', '-O2', '-Wall', '-Wextra', '-Werror', '-c', str(c), '-o', str(c.with_suffix('.o'))], check=True)
    subprocess.run(['cc', str(c.with_suffix('.o')), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
