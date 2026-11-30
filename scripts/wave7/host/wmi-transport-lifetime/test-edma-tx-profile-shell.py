#!/usr/bin/env python3
"""Exercise the actual bounded EDMA IRQ profile against isolated proc/sys fixtures."""
import argparse
from pathlib import Path
import subprocess
import tempfile
import re
import importlib.util
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('scratch',type=Path)
args=parser.parse_args()
args.scratch.mkdir(parents=True,exist_ok=True)
root=Path(__file__).parent
spec=importlib.util.spec_from_file_location('compare',root/'compare-load.py')
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
boot='bf76e34f-beec-40e2-92ab-ba8e2afd5817'
source=(root/'ap-edma-tx-profile.sh').read_text()
cases=('success','wrong-boot','missing-irq','duplicate-irq','wrong-original','sleep-failure','write-failure')
for case in cases:
    with tempfile.TemporaryDirectory(prefix=case+'-',dir=args.scratch) as name:
        t=Path(name)
        def put(path,text):
            f=t/path
            f.parent.mkdir(parents=True,exist_ok=True)
            f.write_text(text+'\n')
        put('proc/sys/kernel/random/boot_id',boot if case!='wrong-boot' else 'wrong')
        put('sys/devices/system/cpu/online','0-3')
        for p in range(3): put(f'sys/class/remoteproc/remoteproc{p}/state','running')
        rows=[]
        for i in range(4,16):
            irq=33+i
            if case=='missing-irq' and i==15:continue
            if case=='duplicate-irq' and i==15:irq=37
            rows.append(f'{irq}: 0 0 0 0 GIC-0 1 Level txcmpl_{i}')
            put(f'proc/irq/{irq}/smp_affinity_list','0' if case=='wrong-original' and i==9 else '0-3')
            put(f'proc/irq/{irq}/effective_affinity_list','0')
        put('proc/interrupts','\n'.join(rows))
        # Same implementation, redirected to a private fixture root. Model the
        # kernel's effective affinity readback from the requested mask.
        pre=r'''
id(){ printf '0\n'; }
pidof(){ return 1; }
iw(){ return 0; }
cat(){
    case "$1" in
      */effective_affinity_list)
        f=${1%/*}/smp_affinity_list
        v=$(command cat "$f")
        case "$v" in 0-3) echo 0 ;; *) echo "$v" ;; esac ;;
      *) command cat "$@" ;;
    esac
}
'''
        if case=='sleep-failure':
            pre+='sleep(){ return 1; }\n'
        else:
            pre+='sleep(){ return 0; }\n'
        if case=='write-failure':
            # Inject readback failure once, after the IRQ was changed; the
            # cleanup must still restore both the failed and earlier IRQs.
            pre+=r'''
cat(){
    case "$1" in
      */effective_affinity_list)
        f=${1%/*}/smp_affinity_list
        v=$(command cat "$f")
        case "$v" in 0-3) echo 0 ;; *) if [ "$v" = 2 ]; then echo 0; else echo "$v"; fi ;; esac ;;
      *) command cat "$@" ;;
    esac
}
'''
        script=t/'profile.sh'
        body=source.split('\n',1)[1]
        script.write_text(pre+re.sub(r'(?<![a-zA-Z0-9])/(?:proc|sys)/',lambda m:str(t)+m[0],body, count=0))
        out=subprocess.run(['sh',str(script),boot,'335'],capture_output=True,text=True)
        for f in (t/'proc/irq').glob('*/smp_affinity_list'):
            expected='0' if case=='wrong-original' and f.parent.name=='42' else '0-3'
            assert f.read_text().strip()==expected,(case,f,out.stdout,out.stderr)
        if case=='success':
            assert out.returncode==0,(out.stdout,out.stderr)
            assert len(m.edma_tx_profile(out.stdout,boot,{f'txcmpl_{i}':33+i for i in range(4,16)}))==9
        else:
            assert out.returncode!=0,(case,out.stdout,out.stderr)
            if case in ('sleep-failure','write-failure'):
                assert 'EDMA_TX_RESTORE' in out.stdout and 'EDMA_TX_END rc=1' in out.stdout,out.stdout
            else:
                assert 'EDMA_TX_APPLIED' not in out.stdout,out.stdout
print(f'EDMA_TX_PROFILE_SHELL_PASS cases={len(cases)}')
