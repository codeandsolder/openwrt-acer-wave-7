#!/usr/bin/env python3
"""Exercise attempt accounting using the actual terminal completion dispatch."""
import argparse
from pathlib import Path
import re
import subprocess


def one(text, pattern):
    hits = re.findall(pattern, text, re.M | re.S)
    if len(hits) != 1:
        raise ValueError(f'expected unique source: {pattern}')
    return hits[0]


def check_submission(tx):
    # The descriptor's TSO ownership bit is derived from the two
    # mutually exclusive publishing paths. A GSO skb never falls through
    # to the ordinary publication, including error and ring retry paths.
    submit = one(tx, r'^int ath12k_wifi7_dp_tx\(.*?^\}')
    tso = one(tx, r'^static int\nath12k_wifi7_dp_tx_tso\(.*?^\}')
    assert submit.count('bool tso = skb_is_gso(skb);') == 1
    assert submit.count('if (tso) {') == 2
    assert submit.count('tx_desc->skb = skb;') == 1
    assert submit.count('tx_desc->ext = ext;') == 1
    assert submit.index('bool tso = skb_is_gso(skb);') < submit.index('if (tso) {')
    dispatch = one(submit, r'^\tif \(tso\) \{\n\t\tret = ath12k_wifi7_dp_tx_tso\(.*?^\t\}')
    assert dispatch.endswith('\t\treturn 0;\n\t}')
    assert submit.index(dispatch) < submit.index('tx_desc->skb = skb;')
    assert 'ext = dma_pool_zalloc(' in submit
    assert not re.search(r'ext->tso\s*=', submit)
    assert tso.count('ext->tso = tso;') == 1
    assert tso.index('ext->tso = tso;') < tso.index('descs[i]->ext = exts[i];')
    prepare = one(tx, r'^static void\nath12k_wifi7_dp_tx_prepare_record\(.*?^\}')
    assert prepare.index('record->tso = params->ext && params->ext->tso;') < prepare.index('if (record->tso)')
    assert prepare.index('if (record->tso)') < prepare.index('ath12k_wifi7_tx_retire(')
    assert 'ath12k_wifi7_dp_tx_count_attempts(dp->tx_attempt_stats, ts);' in prepare
    return prepare


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('parent', type=Path)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    rel = 'drivers/net/wireless/ath/ath12k/wifi7/dp_tx.c'
    parent, candidate = [(d / rel).read_text() for d in (args.parent, args.candidate)]
    assert check_submission(parent) == check_submission(candidate)
    # Exercise actual dispatch and actual accounting condition in the
    # status routine. Other status processing must remain byte-identical.
    finish = r'^static void\nath12k_wifi7_dp_tx_finish_record\(.*?^\}'
    complete = r'^static void ath12k_wifi7_dp_tx_complete_msdu\(.*?^\}'
    old, new = [one(tx, complete) for tx in (parent, candidate)]
    guard = r'^\tif \(![^\n]+\)\n\t\tath12k_wifi7_dp_tx_count_attempts\(dp->tx_attempt_stats, ts\);'
    guards = [one(text, guard) for text in (old, new)]
    assert guards[0].startswith('\tif (!skb_is_gso(msdu))')
    assert guards[1].startswith('\tif (!tso)')
    restored = new.replace('struct hal_tx_status *ts, bool tso)', 'struct hal_tx_status *ts)')
    restored = re.sub(r'\t/\* TSO attempts were counted.*?\*/\n', '', restored, flags=re.S)
    assert restored.replace(guards[1], guards[0]) == old
    record = one(candidate, r'^struct ath12k_wifi7_tx_completion \{.*?^\};')
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef uint8_t u8;
#define HAL_WBM_REL_SRC_MODULE_FW 1
#define HAL_WBM_REL_SRC_MODULE_TQM 2
#define MAX_TQM_RELEASE_REASON 10
struct hal_tx_status {unsigned buf_rel_source,status;};
struct ath12k_tx_attempt_stats {unsigned count;};
struct ath12k_base {bool pdevs_active[2];};
struct ath12k_dp {struct ath12k_base *ab;struct ath12k_tx_attempt_stats *tx_attempt_stats;};
struct ath12k_pdev_dp {struct ath12k_dp *dp;unsigned mac_id;};
struct sk_buff {bool gso,vif;};
struct ath12k_tx_desc_params {struct sk_buff *skb;};
struct hal_wbm_completion_ring_tx {int unused;};
static unsigned gso_reads,free_calls,fw_calls,msdu_calls;
#define rcu_dereference(p) (p)
#define ATH12K_SKB_CB(p) (p)
#define ath12k_pdev_dp_to_hw(p) (p)
static bool skb_is_gso(struct sk_buff *s){++gso_reads;return s->gso;}
static void ieee80211_free_txskb(struct ath12k_pdev_dp *p,struct sk_buff *s){
    assert(p&&s);++free_calls;
}
static void ath12k_dp_tx_process_htt_tx_complete(struct ath12k_pdev_dp *p,
    struct hal_wbm_completion_ring_tx *w,struct ath12k_tx_desc_params *q,unsigned reason){
    assert(p&&w&&q->skb);(void)reason;++fw_calls;
}
static void ath12k_wifi7_dp_tx_count_attempts(struct ath12k_tx_attempt_stats *stats,
    struct hal_tx_status *ts){
    if(ts->buf_rel_source==HAL_WBM_REL_SRC_MODULE_TQM)++stats->count;
}
static void old_msdu(struct ath12k_pdev_dp *pdev,struct ath12k_tx_desc_params *params,
    struct hal_tx_status *ts){
    struct ath12k_dp *dp=pdev->dp;struct sk_buff *msdu=params->skb;
    assert(msdu);++msdu_calls;
''' + guards[0] + r'''
}
static void new_msdu(struct ath12k_pdev_dp *pdev,struct ath12k_tx_desc_params *params,
    struct hal_tx_status *ts,bool tso){
    struct ath12k_dp *dp=pdev->dp;assert(params->skb);++msdu_calls;
''' + guards[1] + r'''
}
''' + record + '\n' + one(parent, finish).replace('ath12k_wifi7_dp_tx_finish_record(', 'old_finish(').replace('ath12k_wifi7_dp_tx_complete_msdu(', 'old_msdu(') + '\n' + one(candidate, finish).replace('ath12k_wifi7_dp_tx_finish_record(', 'new_finish(').replace('ath12k_wifi7_dp_tx_complete_msdu(', 'new_msdu(') + r'''
struct outcome {unsigned attempts,freed,fw,msdu;};
static struct outcome run(bool changed,unsigned n,unsigned src,unsigned reason,
    bool valid,bool active,bool vif,bool ok,bool tso){
    struct ath12k_base ab={.pdevs_active={active,active}};
    struct ath12k_tx_attempt_stats stats={0};
    struct ath12k_dp dp={.ab=&ab,.tx_attempt_stats=&stats};
    struct ath12k_pdev_dp pdev={.dp=&dp,.mac_id=1};
    struct sk_buff skb={.gso=tso,.vif=vif};
    struct hal_wbm_completion_ring_tx w={0};
    free_calls=fw_calls=msdu_calls=gso_reads=0;
    for(unsigned i=0;i<n;++i){
        struct ath12k_wifi7_tx_completion r={
            .dp_pdev=valid?&pdev:NULL,.params={.skb=&skb},
            .ts={.buf_rel_source=src,.status=reason},
            .release_status=reason,.tso=tso,.batch_ok=ok,
            .return_status=valid&&i+1==n};
        /* Actual preparation counts every TSO segment before retire. */
        if(valid&&tso)ath12k_wifi7_dp_tx_count_attempts(&stats,&r.ts);
        if(changed)new_finish(&dp,&w,&r);else old_finish(&dp,&w,&r);
    }
    assert(gso_reads==(changed?0:msdu_calls));
    return (struct outcome){stats.count,free_calls,fw_calls,msdu_calls};
}
int main(void){
    unsigned cases=0;
    for(unsigned src=0;src<8;++src)
    for(unsigned reason=0;reason<16;++reason)
    for(unsigned flags=0;flags<32;++flags)
    for(unsigned n=1;n<=64;++n){
        bool valid=flags&1,active=flags&2,vif=flags&4,ok=flags&8,tso=flags&16;
        if(!tso&&n!=1)continue;
        struct outcome a=run(false,n,src,reason,valid,active,vif,ok,tso);
        struct outcome b=run(true,n,src,reason,valid,active,vif,ok,tso);
        assert(!memcmp(&a,&b,sizeof(a)));++cases;
    }
    printf("COMPLETION_TSO_OWNER_PASS cases=%u redundant_gso_reads=0\n",cases);
}
'''
    args.output.mkdir(parents=True, exist_ok=True)
    src, obj, exe = [args.output / x for x in ('fixture.c', 'fixture.o', 'fixture')]
    src.write_text(code)
    subprocess.run(['/usr/local/bin/sccache', 'cc', '-std=gnu11', '-O2', '-Wall', '-Wextra',
                    '-Werror', '-c', str(src), '-o', str(obj)], check=True)
    subprocess.run(['cc', str(obj), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
