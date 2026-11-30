#!/usr/bin/env python3
"""Run the actual netifd IRQ discovery and steering policy in ucode."""
import argparse
from pathlib import Path
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("ucode", type=Path)
parser.add_argument("scratch", type=Path)
args = parser.parse_args()
args.scratch.mkdir(parents=True, exist_ok=True)
root = Path(__file__).resolve().parents[4]
src = root / "package/network/config/netifd/files/usr/libexec/network/packet-steering.uc"
s = src.read_text()
def extract(start, end):
    return s[s.index(start):s.index(end)]
# Compile the complete real script, independently of the mocked fixture.
subprocess.run([str(args.ucode), "-L", str(args.ucode.parent), "-c", "-o",
                str(args.scratch/"packet-steering.ucb"), str(src)], check=True)
mask_policy = extract("function cpu_mask", "function set_netdev_cpu")
policy = extract("function cpu_add_weight", "let phys_devs")
policy += extract("function be32", "// Assign ethernet devices first")
fixture = r'''
'use strict';
import { basename, dirname } from "fs";
let cpus = map([0,1,2,3], c => ({ id:c, core:c, load:0 }));
let napi_weight=1.0, rx_weight=0.75, cpu_thread_weight=0.75, all_cpus=false, disable=false;
let dtroot="/sys/firmware/devicetree/base";
let ppe=dtroot+"/soc/ethernet@3a000000", edma=ppe+"/ethernet-dma";
let gic=dtroot+"/soc/interrupt-controller@b000000";
let normal=dtroot+"/soc/ethernet@40000000";
let pci="/sys/devices/pci";
let files={}, links={}, globs={};
function be(n) { return sprintf("%c%c%c%c", (n>>24)&255, (n>>16)&255, (n>>8)&255, n&255); }
function spec(n) { return be(0)+be(n)+be(4); }
function readfile(p) { return files[p]; }
function realpath(p) { return links[p]; }
function glob(...patterns) {
    let a=[];
    for (let p in patterns)
        for (let value in globs[p] ?? [])
            push(a,value);
    return a;
}
let dev={path:"/sys/devices/platform/3a000000.ethernet",driver:"qcom_ppe",
         netdev:["lan","switch"],rx_queues:["rx-0","rx-1","rx-2","rx-3"],tasks:[],rx_tasks:[]};
let outputs={};
function set_netdev_cpu(name,cpu,queue) {
    outputs[name]=cpu==null ? "0" : cpu_mask(cpu);
}
function assign_dev_queues_cpu() { die("unexpected threaded NAPI"); }
function check(ok,msg) { if (!ok) die(msg); }
links[dev.path+"/of_node"]=ppe;
links[edma]=edma;
links["/sys/devices/platform/ordinary/of_node"]=normal;
globs[dtroot+"/*/*/phandle"]=[gic+"/phandle"];
globs[pci+"/msi_irqs/*"]=[pci+"/msi_irqs/100",pci+"/msi_irqs/101"];
files[gic+"/phandle"]=be(1);
files[gic+"/#interrupt-cells"]=be(3);
files[gic+"/interrupt-controller"]="";
files[gic+"/compatible"]="arm,gic-400\0";
files[dtroot+"/soc/interrupt-parent"]=be(1);
files[edma+"/interrupts"]=spec(163)+spec(139)+spec(140)+spec(141)+spec(142)+spec(191);
files[normal+"/interrupts"]=spec(139);
files["/proc/interrupts"]="           CPU0 CPU1 CPU2 CPU3\n"+
    " 37: 0 0 0 0 GICv2 195 Level txcmpl_4\n"+
    " 49: 0 0 0 0 GICv2 171 Level rxdesc_12\n"+
    " 50: 0 0 0 0 GICv2 172 Level rxdesc_13\n"+
    " 51: 0 0 0 0 GICv2 173 Level rxdesc_14\n"+
    " 52: 0 0 0 0 GICv2 174 Level rxdesc_15\n"+
    " 53: 0 0 0 0 GICv2 223 Level misc\n";
files["/sys/kernel/irq/37/actions"]="txcmpl_4\n";
files["/sys/kernel/irq/53/actions"]="misc\n";
files["/proc/irq/37/effective_affinity_list"]="0\n";
files["/proc/irq/53/effective_affinity_list"]="0\n";
for (let i=0;i<4;i++)
    files[sprintf("/sys/kernel/irq/%d/actions",49+i)]=sprintf("rxdesc_%d\n",12+i);
files["/sys/kernel/irq/100/actions"]="rx-queue";
files["/sys/kernel/irq/101/actions"]="tx-queue";
files["/proc/irq/100/effective_affinity_list"]="2\n";
files["/proc/irq/101/effective_affinity_list"]="1\n";
'''
tests = r'''
check(length(dev_irqs(dev))==6,"EDMA interrupt inventory");
let cases=0;
for (let code=0;code<256;code++) {
    let mask=0;
    for (let i=0;i<4;i++) {
        let c=(code>>(i*2))&3;
        files[sprintf("/proc/irq/%d/effective_affinity_list",49+i)]=sprintf("%d\n",c);
        mask|=1<<c;
    }
    let got=0;
    for (let c in dev_irq_cpus(dev)) got|=1<<c;
    check(got==mask,"EDMA RX affinity differs");
    for (let c in cpus) c.load=0;
    outputs={};
    assign_dev_cpu(dev);
    let expected=sprintf("%x",15^mask);
    check(outputs.lan==expected && outputs.switch==expected,
          sprintf("wrong mask for RX CPU set %x: %J",mask,outputs));
    cases++;
}
let other={path:"/sys/devices/platform/ordinary",driver:"ordinary"};
check(length(dev_irqs(other))==1 && dev_irqs(other)[0]=="49","ordinary DT path");
check(length(dev_irq_cpus(other))==1,"ordinary DT RX IRQ");
let pd={path:pci,driver:"pcie"};
check(length(dev_irqs(pd))==2 && join(",",dev_irq_cpus(pd))=="2","PCI/MSI selection");
links[edma]=null;
check(length(dev_irqs(dev))==0,"missing EDMA child");
links[edma]=edma;
files[edma+"/interrupts"]=be(123);
check(length(dev_irqs(dev))==0,"invalid interrupt cells");
print(sprintf("PACKET_STEERING_PASS %d EDMA placements plus DT/MSI/malformed controls\n",cases));
'''
path = args.scratch / "fixture.uc"
path.write_text(fixture.replace("function set_netdev_cpu(", mask_policy + "function set_netdev_cpu(", 1) + policy + tests)
subprocess.run([str(args.ucode), "-L", str(args.ucode.parent), str(path)], check=True)
