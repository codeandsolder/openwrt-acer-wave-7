#!/usr/bin/env python3
"""Validate the client TCP-load archive and report receiver goodput."""
import argparse
import hashlib
import ipaddress
import json
import math
from pathlib import Path
import re
import tarfile

PING = re.compile(r"^(\d+) packets transmitted, (\d+) received", re.M)
RTT = re.compile(r"rtt min/avg/max/mdev = ([\d.]+)/([\d.]+)/([\d.]+)/([\d.]+) ms")
MODES = ("uplink", "downlink", "bidirectional")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def load_archive(path, tag):
    with tarfile.open(path) as archive:
        files = {}
        for member in archive.getmembers():
            if member.isdir():
                continue
            require(member.isfile() and member.name.startswith(tag + "/"),
                    "unexpected client archive member")
            name = member.name[len(tag) + 1:]
            require("/" not in name and name not in files, "invalid client evidence path")
            with archive.extractfile(member) as src:
                files[name] = src.read()
    manifest = files.pop("SHA256SUMS").decode()
    seen = set()
    for line in manifest.splitlines():
        digest, name = line.split(maxsplit=1)
        name = name.removeprefix("./")
        require(name not in seen and name in files and
                hashlib.sha256(files[name]).hexdigest() == digest, "client evidence seal")
        seen.add(name)
    require(seen == files.keys(), "unsealed client evidence")
    return {name: data.decode() for name, data in files.items()}


def ping(text, expected, strict=False):
    m = PING.search(text)
    require(m and int(m[1]) == expected and 0 <= int(m[2]) <= expected,
            "incomplete ping result")
    received = int(m[2])
    require(not strict or received == expected, "strict ping loss")
    rtt = RTT.search(text)
    require(not received or rtt, "missing RTT statistics")
    return {"sent": expected, "received": received,
            "rtt_ms": dict(zip(("min", "mean", "max", "mdev"), map(float, rtt.groups())))
            if rtt else None}


def load_link_profile(files, band):
    """Use the independently sealed client stack and pinned association BSSID."""
    variants = re.findall(r"^STACK_CANDIDATE_PASS variant=(\S+) boot=\S+$",
                          files["module-stack.txt"], re.M)
    require(len(variants) == 1, "missing or ambiguous client module variant")
    if variants[0] != "upstream-prefix22-authorize-single-link-trace":
        return 3
    # RF profiles change the high link's frequency, never its link ID or BSSID.
    high = ("4E:5A:6F:5A:BB:16", 2)
    bssids = {"24": ("70:5A:6F:5A:BB:16", 1), "5": high, "6": high}
    require(band in bssids, "single-active-link control requires pinned band")
    bssid, active = bssids[band]
    actual = files["association-preference.txt"].splitlines()[0].replace(r"\:", ":")
    require(actual.upper() == bssid, "single-active-link BSSID mismatch")
    return active


PM_POLICIES = {
    "normal": ("1", "1"),
    "deep-sleep-off": ("1", "0"),
    "runtime-pm-off": ("0", "1"),
    "both-off": ("0", "0"),
}


def pm_values(text, *, associated=False):
    pairs = re.findall(r"^(runtime-pm|deep-sleep|idle-timeout)=(\d+)$", text, re.M)
    values = dict(pairs)
    require(len(pairs) == len(values) == 3 and
            values["runtime-pm"] in ("0", "1") and values["deep-sleep"] in ("0", "1") and
            values["idle-timeout"] == "83", "invalid requested client PM policy")
    if associated:
        require(re.findall(r"^Power save: (\w+)$", text, re.M) == ["off"],
                "mac80211 power-save policy changed")
    return values


def load_pm_profile(files):
    profile_name = "pm-load-profile.txt"
    edge_names = {"associated", "hold-after", "post"} | {
        f"{mode}-{side}" for mode in MODES for side in ("before", "after")}
    edges = {f"pm-load-{name}.txt" for name in edge_names}
    actual = {name for name in files if name.startswith("pm-load-")}
    if profile_name not in files:
        require(not actual, "missing explicit PM profile")
        return None
    profile = files[profile_name].strip()
    require(profile in PM_POLICIES and actual == edges | {profile_name},
            "invalid/incomplete explicit PM profile evidence")
    normal = dict(zip(("runtime-pm", "deep-sleep", "idle-timeout"), ("1", "1", "83")))
    expected = dict(zip(("runtime-pm", "deep-sleep", "idle-timeout"),
                        (*PM_POLICIES[profile], "83")))
    for name in ("pm-original.txt", "pm-restored.txt"):
        require(name in files and pm_values(files[name]) == normal,
                "original requested PM policy not restored")
    require("pm-selected.txt" in files and pm_values(files["pm-selected.txt"]) == expected,
            "requested PM policy not selected")
    for name in edges:
        require(pm_values(files[name], associated=True) == expected,
                f"requested PM policy changed at {name}")
    return profile


def check_link(text, expected_active):
    require(expected_active in (1, 2, 3), "invalid active link mask")
    require(re.search(rf"\bactive=0x0*{expected_active} valid=0x0*3 dormant=0x0+\b", text),
            "requested active link state lost")


def validate_flow_plans(plans):
    require(type(plans) is dict and plans, "invalid flow plan registry")
    seen = set()
    for name, plan in plans.items():
        require(re.fullmatch(r"[a-z][a-z0-9-]*", name) and
                type(plan) is dict and set(plan) == {"streams", "ports"} and
                type(plan["streams"]) is int and 1 <= plan["streams"] <= 32 and
                type(plan["ports"]) is dict and set(plan["ports"]) == set(MODES),
                "invalid flow plan schema")
        for mode, port in plan["ports"].items():
            n = plan["streams"] * (2 if mode == "bidirectional" else 1)
            require(type(port) is int and 1024 <= port <= 65536-n,
                    "invalid flow port")
            ports = set(range(port, port+n))
            require(not ports & seen, "overlapping flow plan ports")
            seen.update(ports)
    return plans


def flow_plans():
    return validate_flow_plans(json.loads(Path(__file__).with_name("flow-plans.json").read_text()))


def flow_ports(plan):
    n = plan["streams"]
    ports = plan["ports"]
    return {
        "uplink": {"uplink": list(range(ports["uplink"], ports["uplink"]+n))},
        "downlink": {"downlink": list(range(ports["downlink"], ports["downlink"]+n))},
        "bidirectional": {
            "downlink": list(range(ports["bidirectional"], ports["bidirectional"]+n)),
            "uplink": list(range(ports["bidirectional"]+n, ports["bidirectional"]+2*n))},
    }


def iperf(text, server_text, mode, target, *, source="192.168.76.2", port=52231,
          flow_base=None,
          streams=4, duration=15, omit=2):
    raw = json.loads(text)
    server = json.loads(server_text)
    expected = {
        "protocol": "TCP", "num_streams": streams, "duration": duration, "omit": omit,
        "reverse": int(mode == "uplink"), "bidir": int(mode == "bidirectional"),
    }
    for result in (raw, server):
        require(not result.get("error"), "iperf error")
        test = result["start"]["test_start"]
        require(all(test[k] == v for k, v in expected.items()), "wrong iperf parameters")
    conn = raw["start"]["connected"]
    server_conn = server["start"]["connected"]
    count = streams * (2 if mode == "bidirectional" else 1)
    require(len(conn) == len(server_conn) == count
            and all(c["local_host"] == source and c["remote_host"] == target
                    and c["remote_port"] == port for c in conn)
            and all(c["local_host"] == target and c["remote_host"] == source
                    and c["local_port"] == port for c in server_conn)
            and len({c["local_port"] for c in conn}) == count
            and {c["local_port"] for c in conn} == {c["remote_port"] for c in server_conn},
            "wrong TCP endpoints or mismatched independent connections")
    end = raw["end"]
    server_end = server["end"]

    def by_port(connected, report, port_field):
        sockets = {c["socket"]: c[port_field] for c in connected}
        result = {}
        for stream in report["streams"]:
            sender = stream["sender"]
            receiver = stream["receiver"]
            require(sender["socket"] == receiver["socket"], "stream socket mismatch")
            port = sockets[sender["socket"]]
            require(port not in result, "duplicate stream")
            result[port] = stream
        require(len(result) == count, "incomplete stream report")
        return result

    client_streams = by_port(conn, end, "local_port")
    server_streams = by_port(server_conn, server_end, "remote_port")

    def direction(suffix, uplink):
        sent = end["sum_sent" + suffix]
        recv = end["sum_received" + suffix]
        secs = recv["seconds"]
        rate = recv["bits_per_second"]
        require(0 < secs and duration - 1 <= secs <= duration + 5
                and math.isfinite(rate) and rate > 0 and recv["bytes"] > 0
                and math.isclose(rate, recv["bytes"] * 8 / secs, rel_tol=.001)
                and sent["retransmits"] >= 0, "invalid TCP receiver statistics")
        field = "sender" if uplink else "receiver"
        peer_total = sent if uplink else recv
        observed = server_end[("sum_sent" if uplink else "sum_received") + suffix]
        matched = []
        flow_ports = []
        for port, client_stream in client_streams.items():
            if client_stream["sender"]["sender"] == uplink:
                continue
            server_stream = server_streams[port]
            require(server_stream["sender"]["sender"] == uplink, "stream direction mismatch")
            before = server_stream[field]["bytes"]
            after = client_stream[field]["bytes"]
            # iperf 3.22 TEST_END reports the server snapshot before
            # EXCHANGE_RESULTS, without joining its stream threads first.
            # A final successful write/read can advance the exchanged
            # counter. Check monotonicity per connection, not equality
            # of snapshots taken at different instants.
            require(0 <= before <= after, "peer counter regressed across result exchange")
            matched.append((before, after))
            flow_ports.append(port)
            if uplink:
                require(0 <= server_stream[field]["retransmits"] <= client_stream[field]["retransmits"],
                        "peer retransmit counter regressed")
        require(len(matched) == streams and
                sum(b for b, _ in matched) == observed["bytes"] and
                sum(a for _, a in matched) == peer_total["bytes"],
                "stream totals do not match summaries")
        flow_ports.sort()
        if flow_base is not None:
            start = flow_base + (streams if mode == "bidirectional" and uplink else 0)
            require(flow_ports == list(range(start, start+streams)),
                    "wrong fixed TCP stream ports or directions")
        return {"source_ports": flow_ports, "receiver_mbps": rate / 1e6, "receiver_bytes": recv["bytes"],
                "seconds": secs, "sender_retransmits": sent["retransmits"],
                "server_snapshot_bytes": observed["bytes"],
                "exchanged_server_bytes": peer_total["bytes"],
                "server_snapshot_delta_bytes": peer_total["bytes"] - observed["bytes"]}

    result = {("uplink" if mode == "uplink" else "downlink"):
              direction("", mode == "uplink")}
    if mode == "bidirectional":
        result["uplink"] = direction("_bidir_reverse", True)
    return result


def summarize(path, tag, prefix, *, describe_unqualified=False):
    f = load_archive(path, tag)
    expected = {"status": "exit=0", "dual-stack-load-result.txt": "dual_stack_load_pass=1",
                "short-dual-hold-result.txt": "short_dual_hold_pass=1"}
    require(expected.keys() <= f.keys(), "client never completed all load/hold gates: " +
            ", ".join(sorted(expected.keys() - f.keys())))
    gates = {name: f[name].strip() for name in expected}
    for name, success in expected.items():
        failure = success[:-1] + ("1" if name == "status" else "0")
        require(gates[name] in (success, failure), f"invalid client gate: {name}")
    require(describe_unqualified or gates == expected, "client load gate failed")
    source = re.search(r"\bipv4=(\S+)", f["early-only-snapshot.txt"])[1]
    require(ipaddress.ip_address(source) in ipaddress.ip_network("192.168.76.0/24"),
            "source outside lab")
    band = Path(prefix).name.removeprefix("band-")
    active = load_link_profile(f, band)
    pm_profile = load_pm_profile(f)
    for name in ("early-only-snapshot.txt", "early-only-final.txt"):
        require(re.search(rf"^mac80211_active_links=0x0*{active}$", f[name], re.M)
                and re.search(r"^mac80211_valid_links=0x0*3$", f[name], re.M)
                and re.search(r"^mac80211_dormant_links=0x0+$", f[name], re.M),
                "requested active link state lost during initial hold")
    plan_path = Path(f"{prefix}.flow-plan.txt")
    plan = plan_path.read_text().strip() if plan_path.exists() else None
    plans = flow_plans()
    require(plan is None or plan in plans, "unknown TCP flow plan")
    result = {}
    for mode in MODES:
        require(f[f"load-{mode}-exit.txt"].strip() == "0", "load process failed")
        check_link(f[f"load-{mode}-before.txt"], active)
        check_link(f[f"load-{mode}-after.txt"], active)
        require(Path(f"{prefix}.load-{mode}-exit.txt").read_text().strip() == "0",
                "Asus iperf process failed")
        result[mode] = iperf(Path(f"{prefix}.load-{mode}.json").read_text(),
                             f[f"load-{mode}.server.json.txt"], mode, source,
                             flow_base=plans[plan]["ports"][mode] if plan is not None else None,
                             streams=plans[plan]["streams"] if plan is not None else 4)
        result[mode]["latency"] = {
            family: ping(f[f"load-{mode}-latency-{family}.txt"], 100)
            for family in ("v4", "v6")}
    check_link(f["load-final.txt"], active)
    pre = {name: ping(f[f"short-hold-{name}.txt"], 440, strict=not describe_unqualified)
           for name in ("1", "2", "v6")}
    post = {name: ping(f[f"post-load-{name}.txt"], 100, strict=not describe_unqualified)
            for name in ("1", "2", "v6")}
    qualified = gates == expected and all(x["sent"] == x["received"]
                                           for x in (*pre.values(), *post.values()))
    require(describe_unqualified or qualified, "client connectivity gate failed")
    return {"source": source, "cases": result, "pre_load": pre, "post_load": post,
            "qualified": qualified, "client_gates": gates, "active_link_mask": active,
            "pm_load_profile": pm_profile, "flow_plan": plan}



def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("archive")
    p.add_argument("tag")
    p.add_argument("prefix", type=Path)
    p.add_argument("--describe-unqualified", action="store_true",
                   help="describe complete TCP evidence even if connectivity gates failed")
    args = p.parse_args()
    print(json.dumps(summarize(args.archive, args.tag, args.prefix,
                               describe_unqualified=args.describe_unqualified), indent=2))


if __name__ == "__main__":
    main()
