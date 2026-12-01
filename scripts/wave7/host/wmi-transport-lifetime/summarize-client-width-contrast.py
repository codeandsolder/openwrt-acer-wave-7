#!/usr/bin/env python3
"""Interpret a same-boot AP160 peer-width A/B/A only with exact evidence."""
import argparse
import json
from pathlib import Path
import runpy

width = runpy.run_path(str(Path(__file__).with_name('check-client-width.py')))
require, parse_caps, compare_caps = (width[k] for k in ('require','parse','compare'))


def summarize(cases):
    require(len(cases) == 3, 'expected A/B/A')
    boot = cases[0]['mgmt']['boot']
    caps = [c['caps'] for c in cases]
    require(caps[0] == caps[2], 'control capabilities changed')
    compare_caps(caps[0], caps[1])
    rows = []
    control_peers = None
    for case, mode in zip(cases,(28,26,28),strict=True):
        data = case['mgmt']
        require(data['boot'] == boot and not data['anomalies'], 'boot or trace correlation')
        for rf in case['rf']:
            require(rf['boot'] == boot and rf['profile'] == '5g160' and rf['tx_ready'] and
                    rf['geometry_matches'] and rf['dfs_state_complete'], 'RF readiness changed')
        wmi = data['peer_wmi']
        require(wmi['available'], 'missing WMI peer witness')
        peers = [p for p in wmi['peer_commands'] if p['device']=='soc@0:wifi' and p['link']==1]
        require(peers and all(p['confirmed_at'] is not None and p['phymode']==mode and
                              p['nss']==2 and p['mlo']==1 and p['assoc_link']==1 for p in peers),
                f'actual confirmed high-band peer mode is not {mode}')
        comparable = ('nss','mlo','assoc_link','he_rx80','he_tx80','eht_rx80','eht_tx80')
        maps = {tuple(p[k] for k in comparable) for p in peers}
        require(len(maps)==1, 'peer rates varied during case')
        if control_peers is None:
            control_peers = maps
        require(maps == control_peers, '80 MHz peer maps changed')
        assoc = [a for a in data['attempts'] if a['subtype']=='assoc-response' and a['link']==1]
        require(assoc and all(a['device']=='soc@0:wifi' and a['terminal_phase']=='complete' and
                              a['firmware_completion'] is not None for a in assoc), 'missing association completion')
        for a in assoc:
            require(any(p['pdev']==a['pdev'] and p['vdev']==a['vdev'] and p['confirmed_at']<=a['queued_at']
                        for p in peers), 'response preceded peer confirmation')
        rows.append(dict(mode=mode, client_rc=case['rc'], confirmed_peers=len(peers),
                         peer_config=peers, assoc_attempts=assoc,
                         acknowledged=sum(a['terminal_result']==0 for a in assoc)))
    a,b,c = rows
    control_failure = all(row['client_rc'] != 0 and not row['acknowledged'] for row in (a,c))
    if not control_failure:
        verdict = 'control-not-reproduced'
    elif b['client_rc']==0 and b['acknowledged']:
        verdict = '80mhz-peer-association-qualified'
    elif b['client_rc']!=0 and not b['acknowledged']:
        verdict = '80mhz-peer-failure-reproduced'
    else:
        verdict = 'mixed-association-result'
    return dict(boot=boot, width_only_capabilities=True, verdict=verdict, cases=rows)


def load(path):
    return dict(caps=parse_caps((path/'client-phy.txt').read_text()),
                mgmt=json.loads((path/'management.json').read_text()),
                rf=[json.loads((path/f'rf-{side}.json').read_text()) for side in ('before','after')],
                rc=int((path/'client-case-exit.txt').read_text()))


def selftest():
    import copy
    base = {'2':{'vht':0x339071f6,'iftypes':{'managed':{
        'HE':{'phy':[0x4c,0,0,0,0xe0,0,0,0,0x0c,0,0],
              'maps':{'RX 160 MHz':[], 'TX 160 MHz':[]},'ppe':[0x78,0,0,0]},
        'EHT':{'phy':[0]*9,'maps':{'= 160':'22','<= 80':'22'}}}}}}
    narrow=width['expected_narrow'](base)
    boot='fixture'
    rf=dict(boot=boot,profile='5g160',tx_ready=True,geometry_matches=True,dfs_state_complete=True)
    def case(mode,caps,rc):
        p=dict(device='soc@0:wifi',link=1,pdev=1,vdev=0,confirmed_at=1,phymode=mode,nss=2,
               mlo=1,assoc_link=1,he_rx80=1,he_tx80=1,eht_rx80=2,eht_tx80=2)
        a=dict(device='soc@0:wifi',link=1,pdev=1,vdev=0,subtype='assoc-response',
               terminal_phase='complete',firmware_completion={},terminal_result=rc,queued_at=2)
        return dict(caps=caps,mgmt=dict(boot=boot,anomalies=[],peer_wmi=dict(available=True,peer_commands=[p]),
                    attempts=[a]),rf=[rf,rf],rc=rc)
    a,b,c=case(28,base,1),case(26,narrow,0),case(28,base,1)
    assert summarize([a,b,c])['verdict']=='80mhz-peer-association-qualified'
    assert summarize([a,case(26,narrow,1),c])['verdict']=='80mhz-peer-failure-reproduced'
    assert summarize([case(28,base,0),b,c])['verdict']=='control-not-reproduced'
    for key,value in (('phymode',28),('confirmed_at',None),('he_rx80',3)):
        bad=copy.deepcopy(b);bad['mgmt']['peer_wmi']['peer_commands'][0][key]=value
        try: summarize([a,bad,c])
        except ValueError: pass
        else: raise AssertionError('invalid peer contrast accepted')
    print('CLIENT_WIDTH_CONTRAST_SELFTEST_PASS')


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--selftest',action='store_true')
    p.add_argument('cases',type=Path,nargs='*')
    a=p.parse_args()
    if a.selftest: selftest()
    else: print(json.dumps(summarize([load(path) for path in a.cases]),indent=2))


if __name__=='__main__':
    main()
