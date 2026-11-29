#!/usr/bin/env python3
"""Exercise encapsulation-only feature masking and the GSO AQL admission gate."""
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
    iface = (args.source / 'net/mac80211/iface.c').read_text()
    tx = (args.source / 'net/mac80211/tx.c').read_text()
    mac = (args.source / 'drivers/net/wireless/ath/ath12k/mac.c').read_text()
    feature_check = one(iface, r'^static netdev_features_t\s+ieee80211_netdev_features_check\(.*?^\}')
    gate = one(tx, r'^static bool ieee80211_8023_gso_fits\(.*?^\}')
    limit = one(tx, r'^#define IEEE80211_TX_GSO_AIRTIME_MAX\s+\d+$')
    xmit = one(tx, r'^static void ieee80211_8023_xmit\(.*?^\}')
    for ops in ('ieee80211_dataif_ops', 'ieee80211_monitorif_ops'):
        block = one(iface, rf'^static const struct net_device_ops {ops} = \{{.*?^\}};')
        assert '.ndo_features_check\t= ieee80211_netdev_features_check,' in block
    assert 'local->hw.encap_netdev_features' in xmit
    assert 'features &= ~NETIF_F_GSO_MASK;' in xmit
    assert xmit.index('ieee80211_8023_gso_fits(') < xmit.index('ieee80211_tx_skb_fixup(skb, features)')
    assert 'if (supports_tx_sg && eth_offload) {\n\t\t\thw->encap_netdev_features |= NETIF_F_SG;' in mac
    assert 'hw->netdev_features |= NETIF_F_SG' not in mac
    assert xmit.index('local->ops->encap_features_check(') < xmit.index('ieee80211_tx_skb_fixup(skb, features)')
    code = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t netdev_features_t;
#define container_of(p,t,m) ((t *)((char *)(p)-offsetof(t,m)))
#define rcu_dereference(p) (p)
#define NL80211_EXT_FEATURE_AQL 1
#define NL80211_IFTYPE_AP_VLAN 4
#define IEEE80211_AC_VO 0
struct ieee80211_hw {
    netdev_features_t netdev_features,encap_netdev_features;
    bool wiphy;
};
struct ieee80211_local { struct ieee80211_hw hw; };
struct ieee80211_channel { u8 band; };
struct ieee80211_chanctx_conf { struct {struct ieee80211_channel *chan;} def; };
struct ieee80211_sub_if_data {
    struct ieee80211_local *local;
    struct { int type; struct { struct ieee80211_chanctx_conf *chanctx_conf; } bss_conf; } vif;
    union { int ap; } u;
    int *bss;
};
struct sta_info { struct {struct {int last_rate,last_rate_info;} tx_stats;} deflink; };
struct sk_buff { unsigned len; netdev_features_t vlan_mask; };
struct net_device { struct ieee80211_sub_if_data *sdata; };
#define IEEE80211_DEV_TO_SUB_IF(d) ((d)->sdata)
static netdev_features_t vlan_features_check(struct sk_buff *skb,netdev_features_t f){
    return f&skb->vlan_mask;
}
static bool wiphy_ext_feature_isset(bool wiphy,int feature){
    assert(feature==NL80211_EXT_FEATURE_AQL);return wiphy;
}
static unsigned calls;
static u32 estimate;
static int expected_band,expected_len;
static bool expected_ampdu;
static u32 ieee80211_rate_expected_tx_airtime(struct ieee80211_hw *hw,
    int *last,int *info,int band,bool ampdu,int len){
    assert(hw->wiphy);assert(last&&info);
    assert(band==expected_band && ampdu==expected_ampdu && len==expected_len);
    calls++;return estimate;
}
''' + '\n'.join((feature_check,limit,gate)) + r'''
int main(void){
    struct ieee80211_local local={0};
    struct ieee80211_sub_if_data ap={.local=&local},vlan={.local=&local,.vif.type=NL80211_IFTYPE_AP_VLAN,.bss=&ap.u.ap};
    struct net_device dev={.sdata=&ap};
    struct sk_buff skb={.len=65536};
    struct sta_info sta={0};
    struct ieee80211_channel chan={.band=2};
    struct ieee80211_chanctx_conf conf={.def.chan=&chan};
    unsigned cases=0;
    for(unsigned base=0;base<16;base++)
    for(unsigned encap=0;encap<16;encap++)
    for(unsigned requested=0;requested<16;requested++)
    for(unsigned vlanmask=0;vlanmask<16;vlanmask++){
        local.hw.netdev_features=base;
        local.hw.encap_netdev_features=encap;
        skb.vlan_mask=vlanmask;
        assert(ieee80211_netdev_features_check(&skb,&dev,requested)==
            (requested&(~encap|base)&vlanmask));
        cases++;
    }
    const u32 estimates[]={0,1,1024,4092*1024,4093*1024-1,4093*1024,UINT32_MAX};
    for(unsigned aql=0;aql<2;aql++)
    for(unsigned known=0;known<2;known++)
    for(unsigned is_vlan=0;is_vlan<2;is_vlan++)
    for(unsigned has_chan=0;has_chan<2;has_chan++)
    for(unsigned queue=0;queue<4;queue++)
    for(unsigned e=0;e<sizeof(estimates)/sizeof(*estimates);e++){
        local.hw.wiphy=aql;ap.vif.bss_conf.chanctx_conf=has_chan?&conf:0;
        estimate=estimates[e];expected_band=has_chan?2:0;
        expected_ampdu=queue!=IEEE80211_AC_VO;expected_len=skb.len+38;
        unsigned before=calls;
        bool result=ieee80211_8023_gso_fits(is_vlan?&vlan:&ap,known?&sta:0,&skb,queue);
        assert(result==(!aql||!known||(estimate&&estimate/1024<=4092)));
        assert(calls-before==!!(aql&&known));
        cases++;
    }
    printf("ENCAP_OFFLOAD_PASS cases=%u\n",cases);
}
'''
    c = args.output / 'encap-offload.c'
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
