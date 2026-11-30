#!/usr/bin/env python3
"""Linux receive steering state and softnet counters for the four-core lab AP."""
import re

MODES = ("uplink", "downlink", "bidirectional")
AP = "ap-mld0"
CPU_IDS = set(range(4))
COUNTERS = {"processed": 0, "dropped": 1, "time_squeeze": 2,
            "received_rps": 9, "flow_limit": 10}
GAUGES = {"backlog": 11, "input_queue": 13, "process_queue": 14}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def parse_state(lines):
    require(lines and re.fullmatch(r"sock_flow_entries \d+", lines[0]),
            "missing RFS socket flow table")
    sock = int(lines[0].split()[1])
    devices = {}
    indices = set()
    for line in lines[1:]:
        m = re.fullmatch(r"([A-Za-z0-9_.-]+) ([1-9]\d*) rx-(\d+) ([0-9a-fA-F]+) (\d+)", line)
        require(m, "bad RX queue steering state")
        name, idx, queue, mask, flows = m.groups()
        idx, queue, mask, flows = int(idx), int(queue), int(mask, 16), int(flows)
        require(mask <= 15 and flows < 2**32, "RPS mask or flow table out of range")
        if name not in devices:
            require(idx not in indices, "duplicate netdevice index")
            indices.add(idx)
            devices[name] = dict(ifindex=idx, queues={})
        dev = devices[name]
        require(dev["ifindex"] == idx and str(queue) not in dev["queues"],
                "inconsistent RX queue identity")
        dev["queues"][str(queue)] = dict(mask=mask, flows=flows)
    require(AP in devices and devices[AP]["queues"], "missing AP RX queues")
    return dict(sock_flow_entries=sock, devices=devices)


def parse_softnet(lines):
    # net/core/net-procfs.c::softnet_seq_show in Linux 6.18.64.
    # received_rps counts notification events, NOT steered packets.
    result = {}
    for line in lines:
        fields = line.split()
        require(len(fields) == 15 and all(re.fullmatch(r"[0-9a-fA-F]{8}", f) for f in fields),
                "unexpected softnet_stat format")
        v = list(map(lambda x: int(x, 16), fields))
        cpu = v[12]
        require(cpu in CPU_IDS and cpu not in result, "duplicate/unknown softnet CPU")
        require(not any(v[3:9]), "unexpected reserved softnet fields")
        result[cpu] = dict(counters={k:v[i] for k,i in COUNTERS.items()},
                           gauges={k:v[i] for k,i in GAUGES.items()})
    require(result.keys() == CPU_IDS, "missing softnet CPU")
    return result


def snapshot(sections):
    present = {k for k in ("RPS", "SOFTNET") if k in sections}
    require(not present or len(present) == 2, "partial steering telemetry")
    if not present:
        return None
    return dict(state=parse_state(sections["RPS"]), softnet=parse_softnet(sections["SOFTNET"]))


def delta(a, b):
    require(a["state"] == b["state"], "RPS/RFS state changed within load")
    # ifindex is useful within a boot, but is not a cross-boot condition.
    state = a["state"]
    identity = dict(sock_flow_entries=state["sock_flow_entries"],
                    devices={name:dev["queues"] for name,dev in state["devices"].items()})
    cpus = {}
    for cpu in sorted(CPU_IDS):
        p,q = a["softnet"][cpu], b["softnet"][cpu]
        cpus[cpu] = dict(counters={k:(q["counters"][k]-v) & 0xffffffff
                                  for k,v in p["counters"].items()},
                         queues_before=p["gauges"], queues_after=q["gauges"])
    return dict(identity=identity, cpus=cpus)
