#!/usr/bin/env python3
"""Exercise actual NAPI work-limit and mac80211 returned-skb ownership."""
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
    rel = 'drivers/net/wireless/ath/ath12k/wifi7'
    old, new = [(d / rel / 'dp_tx.c').read_text() for d in (args.parent, args.candidate)]
    service = (args.candidate / rel / 'dp.c').read_text()
    assert re.search(r'ath12k_wifi7_dp_tx_completion_handler\(dp, i,\s*budget\);', service)
    assert 'if (!budget)\n\t\treturn 0;' in service
    assert (args.candidate / rel / 'dp_tx.h').read_text().count('int budget);') == 1
    assert new.count('ath12k_wifi7_dp_tx_report_status(ath12k_pdev_dp_to_hw(dp_pdev),') == 2
    assert new.count('ath12k_dp_tx_htt_tx_complete_buf(dp_pdev, params, &ts, peer_id, budget);') == 1
    assert re.search(r'ath12k_dp_tx_process_htt_tx_complete\(dp_pdev, tx_status, params,\s*record->release_status, budget\);', new)
    assert re.search(r'ath12k_wifi7_dp_tx_complete_msdu\(dp_pdev, params, &record->ts,\s*budget\);', new)
    assert re.search(r'ath12k_wifi7_dp_tx_finish_record\(dp, &batch\[i\], &records\[i\],\s*budget\);', new)
    helper = one(new, r'^static void\nath12k_wifi7_dp_tx_report_status\(.*?^\}')
    handler = r'^bool ath12k_wifi7_dp_tx_completion_handler\(.*?^\}'
    old_handler, new_handler = [one(t,handler) for t in (old,new)]
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <stdint.h>
struct list_head {struct list_head *next,*prev;};
#define LIST_HEAD(x) struct list_head x={&x,&x}
#define entry(p) ((struct sk_buff *)((char *)(p)-offsetof(struct sk_buff,list)))
#define list_for_each_entry_safe(s,t,h,m) \
    for(s=entry((h)->next),t=entry(s->m.next); &s->m!=(h);s=t,t=entry(t->m.next))
struct sk_buff {unsigned id,refs;struct list_head list;};
struct ieee80211_hw {unsigned dummy;};
struct ieee80211_tx_status {struct sk_buff *skb;struct list_head *free_list;};
static unsigned budget_expected,report_count,freed,napi_freed,ordinary_freed,retained;
static unsigned action,returned;
static void skb_list_del_init(struct sk_buff *skb){
    struct list_head *p=&skb->list;
    assert(p->next&&p->prev);
    p->prev->next=p->next;p->next->prev=p->prev;p->next=NULL;
}
static void release(struct sk_buff *s){
    assert(report_count==1&&s->refs>0);--s->refs;++freed;
}
static void napi_consume_skb(struct sk_buff *s,int budget){
    assert(budget>0&&(unsigned)budget==budget_expected&&!s->list.next);
    ++napi_freed;release(s);
}
static void ieee80211_tx_status_ext(struct ieee80211_hw *hw,struct ieee80211_tx_status *status){
    assert(hw&&status->skb&&status->skb->refs>0);
    assert(!!status->free_list==!!budget_expected);
    ++report_count;
    if(action==1||action==2){++retained;return;} /* filtered or monitor owns skb */
    if(action==3)return; /* status path does not return a buffer */
    if(status->free_list){
        struct list_head *head=status->free_list,*node=&status->skb->list;
        node->next=head;node->prev=head->prev;head->prev->next=node;head->prev=node;
        ++returned;
    }else{
        ++ordinary_freed;release(status->skb);
    }
}
''' + helper + r'''
#define NAPI_POLL_WEIGHT 64
#define ARRAY_SIZE(x) (sizeof(x)/sizeof((x)[0]))
#define min_t(t,a,b) ((t)(a)<(t)(b)?(t)(a):(t)(b))
struct hal_wbm_completion_ring_tx {unsigned value;};
struct hal_srng {unsigned dummy;};
struct dp_tx_ring {struct {unsigned ring_id;} tcl_comp_ring;};
struct hal_state {struct hal_srng srng_list[1];};
struct ath12k_dp {struct dp_tx_ring tx_ring[1];struct hal_state *hal;};
static unsigned available,consumed,reads,completed;
static unsigned ath12k_wifi7_dp_tx_read_batch(struct ath12k_dp *dp,struct hal_srng *ring,
        struct hal_wbm_completion_ring_tx *batch,unsigned limit){
    assert(dp&&ring&&limit>0&&limit<=NAPI_POLL_WEIGHT/2);
    unsigned n=available<limit?available:limit;
    for(unsigned i=0;i<n;++i)batch[i].value=consumed+i;
    available-=n;consumed+=n;++reads;return n;
}
static void old_batch(struct ath12k_dp *dp,struct dp_tx_ring *ring,
    struct hal_wbm_completion_ring_tx *batch,unsigned count){
    assert(dp&&ring);
    for(unsigned i=0;i<count;++i)assert(batch[i].value==completed++);
}
static void new_batch(struct ath12k_dp *dp,struct dp_tx_ring *ring,
    struct hal_wbm_completion_ring_tx *batch,unsigned count,int budget){
    assert((unsigned)budget==budget_expected);
    old_batch(dp,ring,batch,count);
}
''' + old_handler.replace('ath12k_wifi7_dp_tx_completion_handler(','old_handler(').replace('ath12k_wifi7_dp_tx_complete_batch(','old_batch(') + '\n' + new_handler.replace('ath12k_wifi7_dp_tx_completion_handler(','new_handler(').replace('ath12k_wifi7_dp_tx_complete_batch(','new_batch(') + r'''
int main(void){
    unsigned cases=0,ownership=0;
    for(unsigned budget=0;budget<=256;++budget){
        budget_expected=budget;
        for(action=0;action<4;++action)
        for(unsigned refs=1;refs<=3;++refs){
            struct ieee80211_hw hw={0};struct sk_buff skb={.id=1,.refs=refs};
            struct ieee80211_tx_status status={.skb=&skb};
            report_count=freed=napi_freed=ordinary_freed=retained=returned=0;
            ath12k_wifi7_dp_tx_report_status(&hw,&status,(int)budget);
            assert(report_count==1&&freed==(action==0)&&skb.refs==refs-(action==0));
            assert(napi_freed==(action==0&&budget>0));
            assert(ordinary_freed==(action==0&&budget==0));
            assert(retained==(action==1||action==2));
            assert(returned==napi_freed);
            ++ownership;
        }
        for(unsigned n=0;n<=512;++n){
            struct hal_state hal={0};struct ath12k_dp dp={.hal=&hal};
            available=n;consumed=reads=completed=0;
            bool a=old_handler(&dp,0,budget?budget:NAPI_POLL_WEIGHT);
            unsigned r=reads,c=consumed;
            assert(completed==c);
            available=n;consumed=reads=completed=0;
            bool b=new_handler(&dp,0,(int)budget);
            assert(a==b&&reads==r&&consumed==c&&completed==c&&available==n-c);
            ++cases;
        }
    }
    printf("WIFI7_NAPI_SKB_PASS work_limit_cases=%u ownership_cases=%u\n",cases,ownership);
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
