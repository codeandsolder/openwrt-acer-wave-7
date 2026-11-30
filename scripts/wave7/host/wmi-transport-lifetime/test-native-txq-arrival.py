#!/usr/bin/env python3
"""Check native/encapsulated TX eligibility and both experimental wake policies."""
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
    p.add_argument('source', type=Path)
    p.add_argument('output', type=Path)
    p.add_argument('--mode', choices=('defer','trywake'), default='defer')
    a = p.parse_args()
    mac = a.source / 'net/mac80211'
    tx = (mac / 'tx.c').read_text()
    util = (mac / 'util.c').read_text()
    header = (mac / 'ieee80211_i.h').read_text()
    public = (a.source / 'include/net/mac80211.h').read_text()
    flags = '\n'.join(one(public, rf'^enum {n} \{{.*?^}};') for n in
                      ('mac80211_tx_info_flags', 'mac80211_tx_control_flags'))
    predicate_name = 'ieee80211_txq_' + ('try_arrival' if a.mode == 'trywake' else 'defer_arrival')
    wake_name = 'ieee80211_' + ('try_txq_arrival' if a.mode == 'trywake' else 'defer_txq_arrival')
    predicate = one(tx, rf'^static bool {predicate_name}\(.*?^}}')
    arrival = one(header, r'^struct ieee80211_txq_arrival \{.*?^};')
    helpers = '\n'.join(one(util, rf'^void {n}\(.*?^}}') for n in
                        (wake_name, 'ieee80211_arrival_wake_txqs',
                         'ieee80211_stop_txq_arrivals'))
    queue = one(tx, r'^static bool ieee80211_queue_skb\(.*?^}')
    assert queue.index(predicate_name+'(') < queue.index('ieee80211_txq_enqueue(')
    assert queue.index('ieee80211_txq_enqueue(') < queue.index('ieee80211_schedule_txq(') < queue.index('drv_wake_tx_queue_mode(')
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
typedef uint8_t u8;
typedef unsigned atomic_t;
typedef long long atomic64_t;
#define BIT(x) (1u << (x))
#define IEEE80211_NUM_ACS 4
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x,v) ((x)=(v))
#define atomic_or(v,p) (*(p)|=(v))
#define atomic64_inc(p) (++*(p))
static unsigned atomic_xchg(atomic_t *p, unsigned v){unsigned old=*p;*p=v;return old;}
struct ieee80211_local;
struct tasklet_struct {bool pending;};
#define from_tasklet(var,t,member) ((void *)((char *)(t)-offsetof(__typeof__(*var),member)))
static unsigned cpu,rcu,grace,drains[4][4];
static bool softirq,inject;
static void rcu_read_lock(void){rcu++;}
static void rcu_read_unlock(void){assert(rcu);rcu--;}
static void synchronize_rcu(void){assert(!rcu);grace++;}
static void tasklet_schedule(struct tasklet_struct *t){assert(rcu);t->pending=true;}
static void tasklet_kill(struct tasklet_struct *t){assert(grace);t->pending=false;}
#define this_cpu_ptr(p) (&(p)[cpu])
#define per_cpu_ptr(p,c) (&(p)[c])
#define for_each_possible_cpu(c) for((c)=0;(c)<4;(c)++)
struct sta_info {int unused;};
struct ieee80211_hdr {uint16_t frame_control;};
struct ieee80211_tx_info {unsigned flags;struct {unsigned flags;} control;};
struct sk_buff {struct ieee80211_hdr *data;struct ieee80211_tx_info info;};
#define IEEE80211_SKB_CB(s) (&(s)->info)
static bool in_serving_softirq(void){return softirq;}
static bool ieee80211_is_data_present(uint16_t fc){return (fc&0x4c)==8;}
''' + flags + '\n' + arrival + r'''
struct ieee80211_local {
    struct ieee80211_txq_arrival *txq_arrival;
    bool aql_wake_disabled;
    struct tasklet_struct aql_txq_tasklet;
    bool handle_wake_tx_queue_lock;
};
'''
    if a.mode == 'defer':
        code += r'''
void ieee80211_defer_txq_arrival(struct ieee80211_local *,u8);
static void ieee80211_handle_wake_tx_queue_ac(struct ieee80211_local *l,u8 ac,bool completion){
    assert(completion && rcu);drains[cpu][ac]++;
    if(inject){inject=false;ieee80211_defer_txq_arrival(l,(ac+1)%4);}
}
'''
    else:
        code += r'''

static unsigned direct[4][4], try_count;
void ieee80211_try_txq_arrival(struct ieee80211_local *,u8);
static bool spin_trylock(bool *lock){
    try_count++;
    if(*lock)return false;
    *lock=true;
    return true;
}
static void spin_lock(bool *lock){assert(!*lock);*lock=true;}
static void spin_unlock(bool *lock){assert(*lock);*lock=false;}
static void ieee80211_txq_drain_ac(struct ieee80211_local *l,u8 ac,bool completion){
    assert(l->handle_wake_tx_queue_lock&&rcu);
    if(completion)drains[cpu][ac]++;else direct[cpu][ac]++;
    // Arrival after pending-mask exchange, before the current round ends.
    if(inject){inject=false;ieee80211_try_txq_arrival(l,(ac+1)%4);}
}
'''
        code += one(util, r'^static void ieee80211_handle_wake_tx_queue_ac\(.*?^}')
    code += predicate + '\n' + helpers + r'''
int main(void){
    struct ieee80211_txq_arrival a[4]={0};
    struct ieee80211_local l={.txq_arrival=a};
    struct sta_info sta={0};struct ieee80211_hdr hdr={.frame_control=8};
    struct sk_buff s={.data=&hdr};
    const unsigned deny[]={
        IEEE80211_TX_CTL_REQ_TX_STATUS,IEEE80211_TX_CTL_CLEAR_PS_FILT,
        IEEE80211_TX_CTL_SEND_AFTER_DTIM,IEEE80211_TX_CTL_INJECTED,
        IEEE80211_TX_CTL_RATE_CTRL_PROBE,IEEE80211_TX_INTFL_OFFCHAN_TX_OK,
        IEEE80211_TX_INTFL_RETRIED,IEEE80211_TX_CTL_NO_PS_BUFFER,
        IEEE80211_TX_INTFL_RETRANSMISSION,IEEE80211_TX_INTFL_MLME_CONN_TX,
        IEEE80211_TX_INTFL_NL80211_FRAME_TX,IEEE80211_TX_CTL_TX_OFFCHAN,
        IEEE80211_TX_STATUS_EOSP
    }, ctrl[]={
        IEEE80211_TX_CTRL_PORT_CTRL_PROTO,IEEE80211_TX_CTRL_PS_RESPONSE,
        IEEE80211_TX_CTRL_RATE_INJECT,IEEE80211_TX_CTRL_DONT_REORDER,
        IEEE80211_TX_CTRL_DONT_USE_RATE_MASK
    };
    unsigned cases=0;
    for(unsigned type=0;type<4;type++)for(unsigned ctx=0;ctx<8;ctx++)
    for(unsigned f=0;f<=sizeof(deny)/sizeof(*deny);f++)
    for(unsigned c=0;c<=sizeof(ctrl)/sizeof(*ctrl);c++){
        l.txq_arrival=(ctx&1)?a:NULL;softirq=!!(ctx&2);
        hdr.frame_control=type==1?0x48:8;
        s.info.flags=(type==3?IEEE80211_TX_CTL_HW_80211_ENCAP:0)|(f?deny[f-1]:0);
        s.info.control.flags=(type==1||type==2?IEEE80211_TX_CTRL_FAST_XMIT:0)|(c?ctrl[c-1]:0);
        assert(PREDICATE(&l,(ctx&4)?&sta:NULL,&s)==
               (ctx==7&&!f&&!c&&(type==2||type==3)));cases++;
    }
    l.txq_arrival=a;
'''
    if a.mode == 'defer':
        code += r'''
    for(cpu=0;cpu<4;cpu++){
        a[cpu].local=&l;
        for(unsigned i=0;i<32;i++)ieee80211_defer_txq_arrival(&l,i%4);
        assert(a[cpu].tasklet.pending&&a[cpu].arrivals==32&&a[cpu].acs==15);
    }
    for(cpu=0;cpu<4;cpu++){
        a[cpu].tasklet.pending=false;inject=true;ieee80211_arrival_wake_txqs(&a[cpu].tasklet);
        assert(a[cpu].rounds==1&&a[cpu].arrivals==33&&a[cpu].acs==2&&a[cpu].tasklet.pending);
        a[cpu].tasklet.pending=false;ieee80211_arrival_wake_txqs(&a[cpu].tasklet);
        assert(a[cpu].rounds==2&&a[cpu].acs==0&&drains[cpu][1]==2);
        for(unsigned ac=0;ac<4;ac++)if(ac!=1)assert(drains[cpu][ac]==1);
    }
    cpu=0;ieee80211_defer_txq_arrival(&l,0);
    ieee80211_stop_txq_arrivals(&l);
    for(cpu=0;cpu<4;cpu++){
        long long old=a[cpu].arrivals;
        ieee80211_defer_txq_arrival(&l,0);
        assert(a[cpu].arrivals==old&&!a[cpu].tasklet.pending);
        ieee80211_arrival_wake_txqs(&a[cpu].tasklet);
        assert(a[cpu].rounds==2);
    }
'''
    else:
        code += r'''

    for(cpu=0;cpu<4;cpu++){
        a[cpu].local=&l;
        for(unsigned ac=0;ac<4;ac++)ieee80211_try_txq_arrival(&l,ac);
        assert(a[cpu].immediate==4&&a[cpu].contended==0&&!a[cpu].tasklet.pending);
        for(unsigned ac=0;ac<4;ac++)assert(direct[cpu][ac]==1);
    }
    // Existing owner cannot see arrivals published after it ends a round.
    // Every losing arrival returns without acquiring the busy lock.
    spin_lock(&l.handle_wake_tx_queue_lock);
    for(cpu=0;cpu<4;cpu++){
        for(unsigned i=0;i<32;i++)ieee80211_try_txq_arrival(&l,i%4);
        assert(l.handle_wake_tx_queue_lock&&a[cpu].tasklet.pending);
        assert(a[cpu].contended==32&&a[cpu].acs==15);
        for(unsigned ac=0;ac<4;ac++)assert(direct[cpu][ac]==1);
    }
    spin_unlock(&l.handle_wake_tx_queue_lock);
    for(cpu=0;cpu<4;cpu++){
        a[cpu].tasklet.pending=false;
        inject=true;ieee80211_arrival_wake_txqs(&a[cpu].tasklet);
        assert(!l.handle_wake_tx_queue_lock&&a[cpu].rounds==1);
        assert(a[cpu].contended==33&&a[cpu].acs==2&&a[cpu].tasklet.pending);
        // A later uncontended wake need not cancel a queued retry.
        ieee80211_try_txq_arrival(&l,1);
        assert(a[cpu].immediate==5&&direct[cpu][1]==2);
        a[cpu].tasklet.pending=false;ieee80211_arrival_wake_txqs(&a[cpu].tasklet);
        assert(a[cpu].rounds==2&&a[cpu].acs==0&&drains[cpu][1]==2);
        for(unsigned ac=0;ac<4;ac++)if(ac!=1)assert(drains[cpu][ac]==1);
    }
    cpu=0;spin_lock(&l.handle_wake_tx_queue_lock);
    ieee80211_try_txq_arrival(&l,0);spin_unlock(&l.handle_wake_tx_queue_lock);
    unsigned attempts=try_count;
    ieee80211_stop_txq_arrivals(&l);
    for(cpu=0;cpu<4;cpu++){
        long long old=a[cpu].contended;
        ieee80211_try_txq_arrival(&l,0);
        assert(a[cpu].contended==old&&!a[cpu].tasklet.pending);
        ieee80211_arrival_wake_txqs(&a[cpu].tasklet);
        assert(a[cpu].rounds==2&&a[cpu].immediate==5);
    }
    assert(try_count==attempts&&!l.handle_wake_tx_queue_lock);
'''
    code += r'''
    assert(!rcu&&grace==1);
    puts("NATIVE_TXQ_ARRIVAL_PASS");printf("eligibility_cases=%u cpus=4 reschedule+shutdown=PASS\n",cases);
}
'''
    code = code.replace('PREDICATE', predicate_name)
    a.output.mkdir(parents=True, exist_ok=True)
    src = a.output / 'fixture.c'
    obj = a.output / 'fixture.o'
    exe = a.output / 'fixture'
    src.write_text(code)
    subprocess.run(['/usr/local/bin/sccache', 'cc', '-std=gnu11', '-O2', '-Wall', '-Wextra',
                    '-Werror', '-c', str(src), '-o', str(obj)], check=True)
    subprocess.run(['cc', str(obj), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)

if __name__ == '__main__':
    main()
