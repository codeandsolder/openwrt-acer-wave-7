#!/usr/bin/env python3
"""Compare the actual WBM batch readers, including wrap and DMA publication."""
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
    base = args.parent / 'drivers/net/wireless/ath/ath12k'
    rel = 'drivers/net/wireless/ath/ath12k/wifi7/dp_tx.c'
    parent, candidate = [(d / rel).read_text() for d in (args.parent, args.candidate)]
    pattern = r'^static unsigned int\nath12k_wifi7_dp_tx_read_batch\(.*?^\}'
    old, new = [one(t, pattern) for t in (parent, candidate)]
    assert parent.replace(old, new) == candidate
    for name in ('hal_wcn7850.c', 'hal_qcn9274.c'):
        config = one((base / 'wifi7' / name).read_text(),
                     r'^\s*\[HAL_WBM2SW_RELEASE\] = \{.*?^\s*\},')
        assert '.entry_size = sizeof(struct hal_wbm_release_ring) >> 2,' in config
        assert '.ring_dir = HAL_SRNG_DIR_DST,' in config
    header = (base/'wifi7/hal_desc.h').read_text()
    descs = '\n'.join(one(header, rf'^struct {name} \{{.*?^\}}[^\n]*;')
                      for name in ('hal_tx_rate_stats','hal_wbm_completion_ring_tx',
                                   'hal_wbm_release_ring'))
    buffer_addr = one((base/'hal.h').read_text(), r'^struct ath12k_buffer_addr \{.*?^\}[^\n]*;')
    next_entry = one((base/'hal.c').read_text(),
                     r'^void \*ath12k_hal_srng_dst_get_next_entry\(.*?^\}')
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef uint32_t u32;
typedef uint32_t __le32;
#define __packed __attribute__((packed))
#define BUILD_BUG_ON(x) _Static_assert(!(x),#x)
#define min_t(t,a,b) ((t)(a)<(t)(b)?(t)(a):(t)(b))
static unsigned warnings;
#define WARN_ON_ONCE(x) ((x)?(++warnings,true):false)
struct ath12k_base {unsigned unused;};
struct ath12k_dp {struct ath12k_base *ab;};
struct hal_srng {
    u32 *ring_base_vaddr,ring_size,entry_size;
    unsigned lock;
    union {struct {u32 tp,cached_hp;} dst_ring;} u;
    u32 hardware_hp,published_tp;
};
static unsigned begins,ends,locks,unlocks,reads;
static void spin_lock_bh(unsigned *p){assert(!*p);*p=1;++locks;}
static void spin_unlock_bh(unsigned *p){assert(*p);*p=0;++unlocks;}
#define lockdep_assert_held(p) assert(*(p))
static void ath12k_hal_srng_access_begin(struct ath12k_base *ab,struct hal_srng *s){
    assert(ab&&s->lock);++begins;s->u.dst_ring.cached_hp=s->hardware_hp;
}
static void ath12k_hal_srng_access_end(struct ath12k_base *ab,struct hal_srng *s){
    assert(ab&&s->lock);++ends;s->published_tp=s->u.dst_ring.tp;
}
''' + buffer_addr + '\n' + descs + '\n' + next_entry.replace('{\n\tvoid *desc;', '{\n\t(void)ab; ++reads;\n\tvoid *desc;') + '\n' + old.replace('ath12k_wifi7_dp_tx_read_batch(', 'old_read(') + '\n' + new.replace('ath12k_wifi7_dp_tx_read_batch(', 'new_read(') + r'''
enum { WORDS=sizeof(struct hal_wbm_completion_ring_tx)/sizeof(u32), MAX=512, LIMIT=64 };
static u32 ring[MAX*WORDS];
static void reset(void){begins=ends=locks=unlocks=reads=warnings=0;}
static void check(unsigned size,unsigned head,unsigned tail,unsigned limit){
    struct ath12k_base ab={0};struct ath12k_dp dp={.ab=&ab};
    struct hal_srng a={.ring_base_vaddr=ring,.ring_size=size*WORDS,.entry_size=WORDS,
        .u.dst_ring={.tp=tail*WORDS,.cached_hp=(head+1)%size*WORDS},.hardware_hp=head*WORDS,
        .published_tp=tail*WORDS};
    struct hal_srng b=a;
    struct hal_wbm_completion_ring_tx x[LIMIT+2],y[LIMIT+2];
    memset(x,0xa5,sizeof(x));memset(y,0xa5,sizeof(y));
    reset();
    unsigned n=old_read(&dp,&a,x+1,limit);
    assert(begins==1&&ends==1&&locks==1&&unlocks==1&&!warnings&&!a.lock);
    assert(reads==n+(n<limit));
    reset();
    unsigned m=new_read(&dp,&b,y+1,limit);
    assert(begins==1&&ends==1&&locks==1&&unlocks==1&&!warnings&&!b.lock&&!reads);
    assert(n==m&&m<=limit&&a.published_tp==b.published_tp&&a.u.dst_ring.tp==b.u.dst_ring.tp);
    assert(!memcmp(x,y,sizeof(x))); // data, order and both guard regions
    assert(b.published_tp==((tail+m)%size)*WORDS);
    assert(m==((head+size-tail)%size<limit?(head+size-tail)%size:limit));
}
static void invalid(unsigned size,unsigned stride,unsigned hp,unsigned tp){
    struct ath12k_base ab={0};struct ath12k_dp dp={.ab=&ab};
    struct hal_srng s={.ring_base_vaddr=ring,.ring_size=size,.entry_size=stride,
        .u.dst_ring={.tp=tp},.hardware_hp=hp,.published_tp=tp};
    struct hal_wbm_completion_ring_tx b[LIMIT],guard[LIMIT];
    memset(b,0x55,sizeof(b));memcpy(guard,b,sizeof(b));reset();
    assert(new_read(&dp,&s,b,LIMIT)==0&&warnings==1);
    assert(!memcmp(b,guard,sizeof(b))&&s.published_tp==tp&&s.u.dst_ring.tp==tp);
    assert(begins==1&&ends==1&&locks==1&&unlocks==1&&!s.lock&&!reads);
}
int main(void){
    unsigned cases=0;
    for(unsigned i=0;i<MAX*WORDS;++i)ring[i]=i*0x9e3779b9u+0xdeadbeefu;
    for(unsigned size=1;size<=33;++size)
    for(unsigned head=0;head<size;++head)
    for(unsigned tail=0;tail<size;++tail)
    for(unsigned limit=0;limit<=LIMIT;++limit){check(size,head,tail,limit);++cases;}
    unsigned sizes[]={63,64,65,127,128,129,255,256,257,511,512};
    unsigned rng=12345;
    for(unsigned i=0;i<sizeof(sizes)/sizeof(sizes[0]);++i){
        unsigned size=sizes[i];
        for(unsigned j=0;j<10000;++j){
            rng=rng*1664525u+1013904223u;unsigned h=rng%size;
            rng=rng*1664525u+1013904223u;unsigned t=rng%size;
            rng=rng*1664525u+1013904223u;unsigned l=rng%(LIMIT+1);
            check(size,h,t,l);++cases;
        }
    }
    invalid(0,WORDS,0,0);invalid(WORDS*8,0,0,0);invalid(WORDS*8,WORDS+1,0,0);
    invalid(WORDS*8+1,WORDS,0,0);invalid(WORDS*8,WORDS,WORDS*8,0);
    invalid(WORDS*8,WORDS,0,WORDS*8);invalid(WORDS*8,WORDS,1,0);
    invalid(WORDS*8,WORDS,0,1);
    printf("WBM_SPAN_COPY_PASS cases=%u invalid_layouts=8 per_entry_calls=0\n",cases);
}
'''
    args.output.mkdir(parents=True, exist_ok=True)
    src, obj, exe = [args.output / x for x in ('fixture.c','fixture.o','fixture')]
    src.write_text(code)
    subprocess.run(['sccache','gcc','-std=gnu11','-O2','-Wall','-Wextra','-Werror',
                    '-c',str(src),'-o',str(obj)],check=True)
    subprocess.run(['gcc',str(obj),'-o',str(exe)],check=True)
    subprocess.run([str(exe)],check=True)


if __name__ == '__main__':
    main()
