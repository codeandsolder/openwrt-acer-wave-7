#!/usr/bin/env python3
"""Exercise the actual mac80211 duration estimators and AQL field clamp."""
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
    airtime = (args.source / 'net/mac80211/airtime.c').read_text()
    header = (args.source / 'include/net/mac80211.h').read_text()
    helpers = '\n'.join(one(airtime, rf'^u32 {name}\(.*?^\}}') for name in (
        'ieee80211_calc_rx_airtime', 'ieee80211_rate_expected_tx_airtime',
        'ieee80211_calc_expected_tx_airtime'))
    setter = one(header, r'^static inline u16\s+ieee80211_info_set_tx_time_est\(.*?^\}')
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <strings.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
#define AVG_PKT_SIZE 1024
#define min_t(t,a,b) ((t)(a)<(t)(b)?(t)(a):(t)(b))
#define max_t(t,a,b) ((t)(a)>(t)(b)?(t)(a):(t)(b))
#define container_of(p,t,m) ((t *)((char *)(p)-offsetof(t,m)))
#define rcu_dereference(p) (p)
#define WARN_ON_ONCE(p) (p)
#define RX_ENC_LEGACY 0
#define RX_ENC_HE 1
#define RX_ENC_FLAG_SHORTPRE 1
#define IEEE80211_RATE_MANDATORY_B 1
enum nl80211_band { NL80211_BAND_2GHZ, NL80211_BAND_60GHZ, NL80211_BAND_S1GHZ };
struct ieee80211_rate { u16 bitrate; u32 flags; };
struct ieee80211_supported_band { int n_bitrates; struct ieee80211_rate *bitrates; };
struct wiphy { struct ieee80211_supported_band *bands[3]; };
struct ieee80211_hw { struct wiphy *wiphy; };
struct ieee80211_rx_status { int encoding, enc_flags, band, rate_idx; };
struct ieee80211_tx_rate { int unused; };
struct rate_info { int unused; };
struct ieee80211_sta { int unused; };
struct sta_info { struct ieee80211_sta sta; struct { struct {
    struct ieee80211_tx_rate last_rate; struct rate_info last_rate_info;
} tx_stats; } deflink; };
struct ieee80211_channel { enum nl80211_band band; };
struct ieee80211_chanctx_conf { struct {struct ieee80211_channel *chan;} def; };
struct ieee80211_vif { struct { struct ieee80211_chanctx_conf *chanctx_conf;
    u32 basic_rates; bool use_short_preamble; } bss_conf; };
struct ieee80211_tx_info { unsigned tx_time_est:10; };
static u32 duration_fixture, overhead_fixture;
static int encoding_fixture;
static u64 mul_u32_u32(u32 a,u32 b){return (u64)a*b;}
static u64 div_u64(u64 a,u32 b){return a/b;}
static u32 ieee80211_get_rate_duration(struct ieee80211_hw *hw,
    struct ieee80211_rx_status *stat,u32 *overhead){
    (void)hw;(void)stat;*overhead=overhead_fixture;return duration_fixture;
}
static int ieee80211_fill_rx_status(struct ieee80211_rx_status *stat,
    struct ieee80211_hw *hw,struct ieee80211_tx_rate *rate,
    struct rate_info *ri,enum nl80211_band band,int len){
    (void)hw;(void)rate;(void)ri;(void)len;
    *stat=(struct ieee80211_rx_status){.encoding=encoding_fixture,.band=band};
    return 0;
}
static u32 ieee80211_calc_legacy_rate_duration(u16 rate,bool sp,bool cck,int len){
    (void)rate;(void)sp;(void)cck;(void)len;return 42;
}
''' + helpers + '\n' + setter + r'''
int main(void){
    struct ieee80211_hw hw={0};
    struct ieee80211_vif vif={0};
    struct sta_info sta={0};
    struct ieee80211_rx_status stat={.encoding=RX_ENC_HE};
    struct ieee80211_tx_info info={0};
    unsigned cases=0;
    encoding_fixture=RX_ENC_HE;
    const u32 durations[]={1024,20*1024,21*1024,70*1024,71*1024,
        150*1024,151*1024,250*1024,251*1024,400*1024,401*1024,1024*1024};
    const int lengths[]={1,38,64,1500,4096,8192,16384,32768,65536,262144};
    for(unsigned d=0;d<sizeof(durations)/sizeof(*durations);d++)
    for(unsigned l=0;l<sizeof(lengths)/sizeof(*lengths);l++){
        duration_fixture=durations[d];overhead_fixture=64;
        int len=lengths[l];
        u64 scaled=(u64)duration_fixture*len;
        unsigned shift=duration_fixture>400*1024?1:duration_fixture>250*1024?2:
            duration_fixture>150*1024?3:duration_fixture>70*1024?4:
            duration_fixture>20*1024?5:6;
        assert(ieee80211_calc_rx_airtime(&hw,&stat,len)==scaled/(1024*1024)+64);
        assert(ieee80211_rate_expected_tx_airtime(&hw,0,0,0,true,len)==
            scaled/1024+(64*1024>>shift));
        assert(ieee80211_rate_expected_tx_airtime(&hw,0,0,0,false,len)==
            (scaled/(1024*1024)+64)*1024);
        for(unsigned ampdu=0;ampdu<2;ampdu++){
            u32 expected=ieee80211_rate_expected_tx_airtime(&hw,0,0,0,ampdu,len+38)/1024;
            assert(ieee80211_calc_expected_tx_airtime(&hw,&vif,&sta.sta,len,ampdu)==
                (expected<4?4:expected));
            cases++;
        }
    }
    const u32 edge[]={0,1,3,4,4092,4095,4096,65535,65536,65540,UINT32_MAX};
    for(unsigned i=0;i<sizeof(edge)/sizeof(*edge);i++){
        u32 v=edge[i], expected=(v>4095?4095:v)&~3u;
        assert(ieee80211_info_set_tx_time_est(&info,v)==expected);
        assert(info.tx_time_est==expected/4);
        cases++;
    }
    for(u32 v=0;v<200000;v++){
        u32 expected=(v>4095?4095:v)&~3u;
        assert(ieee80211_info_set_tx_time_est(&info,v)==expected);
        cases++;
    }
    printf("AIRTIME_ESTIMATION_PASS cases=%u\n",cases);
}
'''
    c = args.output / 'airtime-estimation.c'
    obj = c.with_suffix('.o')
    exe = c.with_suffix('')
    c.write_text(code)
    subprocess.run(['/usr/local/bin/sccache', '/usr/bin/cc', '-std=gnu11',
                    '-O2', '-Wall', '-Wextra', '-Werror', '-c', str(c),
                    '-o', str(obj)], check=True)
    subprocess.run(['/usr/bin/cc', str(obj), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
