#!/usr/bin/env python3
"""Exercise the actual compact descriptor eligibility and histogram code."""
import importlib.util
from pathlib import Path
import re
import subprocess
import sys

root=Path(__file__).parent
spec=importlib.util.spec_from_file_location('hash',root/'lab-reo-hash.py')
m=importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

def capture(ring,sel,h,count):
    lines=['version=1 rings=4 selectors=4 nibbles=8 bins=16']
    for r in range(4):
        n=count if r==ring else 0
        lines.append(f'ring {r} seen {n} valid {n} zero {n if h==0 else 0}')
        for s in range(4):
            k=n if s==sel else 0
            lines.append(f'selector {r} {s} {k}')
            for i in range(8):
                bins=[0]*16
                bins[(h>>(4*i))&15]=k
                lines.append(f'bins {r} {s} {i} '+' '.join(map(str,bins)))
    return lines

cases=0
for ring in range(4):
    for sel in range(4):
        for nib in range(8):
            for value in range(16):
                h=value<<(4*nib)
                a=m.parse(capture(ring,sel,h,0))
                b=m.parse(capture(ring,sel,h,100))
                r=m.delta({'radio':a},{'radio':b})['radio']
                assert r['rings'][ring]['bins'][sel][nib][value]==100
                assert r['rings'][ring]['selector_residual']==0
                assert r['selector2_samples']==(100 if sel==2 else 0)
                assert r['repeated_map_agreement_by_nibble'][nib]==(float(value%4==ring) if sel==2 else None)
                cases+=1
a=m.parse(capture(0,2,0,(1<<32)-5))
b=m.parse(capture(0,2,0,7))
assert m.delta({'radio':a},{'radio':b})['radio']['rings'][0]['seen']==12
lines=capture(0,2,0,10)
for bad in (lines[:-1], lines+[lines[-1]], ['wrong']+lines[1:],
            lines[:1]+[lines[1].replace('seen 10','seen 4294967296')]+lines[2:]):
    try: m.parse(bad)
    except ValueError: pass
    else: raise AssertionError('malformed hash snapshot accepted')
print(f'LAB_REO_HASH_PARSER_PASS {cases} cases plus wrap and malformed input')

if len(sys.argv)==1:
    sys.exit(0)
src=Path(sys.argv[1])
out=Path(sys.argv[2])
out.mkdir(parents=True,exist_ok=True)
def extract(text,name):
    return re.search(r'^static (?:bool|void) '+name+r'\([^;]*?\)\n\{.*?^\}',text,re.M|re.S)[0]
h=(src/'wifi7/hal_rx_desc.h').read_text()
valid=extract((src/'wifi7/hal_qcn9274.c').read_text(),'ath12k_lab_flow_hash_valid')
record=extract((src/'wifi7/dp_rx.c').read_text(),'ath12k_lab_rx_hash')
bits=re.findall(r'^#define RX_MSDU_END_INFO(?:10|11)_\w+\s+.*$',h,re.M)
stats=re.search(r'^struct ath12k_lab_reo_hash_stats \{.*?^\} ____cacheline_aligned_in_smp;', (src/'dp.h').read_text(),re.M|re.S)[0]
code=r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef uint32_t u32;
typedef uint8_t u8;
#define BIT(n) (1u<<(n))
#define GENMASK(h,l) ((UINT32_MAX<<(l))&(UINT32_MAX>>(31-(h))))
#define ARRAY_SIZE(x) (sizeof(x)/sizeof((x)[0]))
#define ____cacheline_aligned_in_smp
struct hal_rx_desc_data { u32 lab_flow_hash; u8 lab_hash_selector; };
'''+'\n'.join(bits)+'\n'+stats+'\n'+valid+'\n'+record+r'''
int main(void)
{
    u32 count=0;
    for (u32 mask=0;mask<1024;mask++) {
        const u32 fields[]={RX_MSDU_END_INFO11_IPV4,RX_MSDU_END_INFO11_IPV6,
            RX_MSDU_END_INFO11_TCP,RX_MSDU_END_INFO11_UDP,
            RX_MSDU_END_INFO11_IP_FIXED_HDR_VALID,RX_MSDU_END_INFO11_IP_EXTN_HDR_VALID,
            RX_MSDU_END_INFO11_IP_TCP_UDP_HDR_VALID,RX_MSDU_END_INFO11_IP_FRAG,
            RX_MSDU_END_INFO10_IPSEC_ESP,RX_MSDU_END_INFO10_IPSEC_AH};
        u32 i10=0,i11=0;
        for (u32 i=0;i<10;i++) if (mask&(1u<<i)) {
            if (i<8) i11|=fields[i]; else i10|=fields[i];
        }
        bool expect=((mask&3)==1||(mask&3)==2)&&((mask&12)==4||(mask&12)==8)
            &&(mask&112)==112 && !(mask&896);
        assert(ath12k_lab_flow_hash_valid(i10,i11)==expect);
        count++;
    }
    for (u32 sel=0;sel<256;sel++) for (u32 i=0;i<8;i++) for (u32 v=0;v<16;v++) {
        struct ath12k_lab_reo_hash_stats stats={0};
        struct hal_rx_desc_data rx={.lab_flow_hash=v<<(4*i),.lab_hash_selector=sel};
        ath12k_lab_rx_hash(&stats,&rx);
        assert(stats.seen==1 && stats.valid==(sel<4) && stats.zero==(sel<4&&!v));
        for (u32 s=0;s<4;s++) {
            assert(stats.selectors[s]==(s==sel));
            for (u32 j=0;j<8;j++) for(u32 b=0;b<16;b++)
                assert(stats.bins[s][j][b]==(s==sel && b==((rx.lab_flow_hash>>(4*j))&15)));
        }
        count++;
    }
    printf("LAB_REO_HASH_SOURCE_PASS cases=%u\n",count);
}
'''
(out/'fixture.c').write_text(code)
subprocess.run(['sccache','gcc','-std=gnu11','-O2','-Wall','-Wextra','-Werror','-c',str(out/'fixture.c'),'-o',str(out/'fixture.o')],check=True)
subprocess.run(['gcc',str(out/'fixture.o'),'-o',str(out/'fixture')],check=True)
subprocess.run([str(out/'fixture')],check=True)
