#!/usr/bin/env python3
"""Attribute per-case radio/CPU/interrupt counters to guarded load intervals."""
import argparse
import importlib.util
import json
from pathlib import Path
import re
import subprocess

spec = importlib.util.spec_from_file_location("rx_delta", Path(__file__).with_name("rx-counter-delta.py"))
rx = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rx)
survey_spec = importlib.util.spec_from_file_location(
    "channel_survey", Path(__file__).with_name("channel-survey.py"))
survey = importlib.util.module_from_spec(survey_spec)
survey_spec.loader.exec_module(survey)
htt_spec = importlib.util.spec_from_file_location(
    "htt_tx", Path(__file__).with_name("htt-tx-stats.py"))
htt = importlib.util.module_from_spec(htt_spec)
htt_spec.loader.exec_module(htt)
rate_spec = importlib.util.spec_from_file_location(
    "htt_rate", Path(__file__).with_name("htt-rate-stats.py"))
htt_rate = importlib.util.module_from_spec(rate_spec)
rate_spec.loader.exec_module(htt_rate)
mlo_spec = importlib.util.spec_from_file_location(
    "htt_mlo", Path(__file__).with_name("htt-mlo-stats.py"))
htt_mlo = importlib.util.module_from_spec(mlo_spec)
mlo_spec.loader.exec_module(htt_mlo)
reo_spec = importlib.util.spec_from_file_location(
    "reo_command", Path(__file__).with_name("reo-command-stats.py"))
reo_cmd = importlib.util.module_from_spec(reo_spec)
reo_spec.loader.exec_module(reo_cmd)
attempt_spec = importlib.util.spec_from_file_location(
    "tx_attempt", Path(__file__).with_name("tx-attempt-stats.py"))
tx_attempt = importlib.util.module_from_spec(attempt_spec)
attempt_spec.loader.exec_module(tx_attempt)
rps_spec = importlib.util.spec_from_file_location(
    "rps_profile", Path(__file__).with_name("rps-profile.py"))
rps = importlib.util.module_from_spec(rps_spec)
rps_spec.loader.exec_module(rps)
ppe_spec = importlib.util.spec_from_file_location("ppe_rss", Path(__file__).with_name("ppe-rss.py"))
ppe_rss = importlib.util.module_from_spec(ppe_spec)
ppe_spec.loader.exec_module(ppe_rss)
MODES = ("uplink", "downlink", "bidirectional")
CPU = re.compile(r"^cpu(\d+)\s+([\d ]+)$")
IRQ = re.compile(r"^\s*(\d+):\s+(.*)$")
STATION = re.compile(r"^Station ([\da-f:]+) \(on (\S+)\)$")
SCALAR = re.compile(r"^\s*([^:]+):\s*(\d+)(?:\s+us)?$")
MATRIX = re.compile(r"^(\w+):\s+((?:\d+:\d+\s*)+)$")
TX_MATRIX = {"tx_wbm_rel_source", "tqm_rel_reason", "fw_tx_status", "tx_enqueued", "tx_completed"}
SG_MATRIX = {"tx_sg_enqueued", "tx_sg_fragments", "tx_sg_completed"}
DOORBELL_MATRIX = {"tx_doorbells"}
TSO_MATRIX = {"tx_tso_batches", "tx_tso_segments", "tx_tso_completed"}
RETIRE_MATRIX = {"tx_retire_records", "tx_retire_batches", "tx_cookie_pool_locks"}
OPTIONAL_TX_MATRICES = (SG_MATRIX, DOORBELL_MATRIX, TSO_MATRIX, RETIRE_MATRIX)


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sections(text):
    lines = text.splitlines()
    require(len(lines) >= 4 and rx.BOOT.fullmatch(lines[0]) and lines[-1] == lines[0],
            "boot identity changed during snapshot")
    result = {}
    section = None
    for line in lines[2:]:
        if line.startswith("==== "):
            section = line[5:]
            require(section not in result, "duplicate section")
            result[section] = []
        else:
            require(section is not None, "missing section marker")
            result[section].append(line)
    require(result.pop("END") == [lines[0]], "bad closing boot seal")
    return lines[:2], result


LINK_COUNTERS = {"rx bytes", "rx packets", "tx bytes", "tx packets",
                 "tx retries", "tx failed", "rx drop misc", "tx duration",
                 "rx duration", "beacon rx", "beacon loss"}
LINK_RATES = {"signal", "signal avg", "tx bitrate", "rx bitrate",
              "last ack signal", "avg ack signal"}


def parse_link_station(lines, sta, links):
    """Parse multipart nl80211 link replies, not the aggregate station rate."""
    result = {}
    current = None
    for line in lines:
        if line.startswith("Station"):
            current = None
            require(line in (f"Station {sta[0]} (on {sta[1]})",
                             f"Station links {sta[0]} (on {sta[1]})"),
                    "unexpected link station identity")
        elif m := re.fullmatch(r"\tLink (\d+):", line):
            current = int(m[1])
            require(current not in result, "duplicate station link reply")
            result[current] = {"address": None, "counters": {}, "rates": {}}
        elif current is not None and line.startswith("\t\t"):
            key, value = map(str.strip, line.strip().split(":", 1))
            entry = result[current]
            if key == "address":
                require(entry["address"] is None, "duplicate link address")
                entry["address"] = value
            elif key in LINK_COUNTERS:
                require(key not in entry["counters"], "duplicate link counter")
                entry["counters"][key] = int(value.split()[0])
            elif key in LINK_RATES:
                require(key not in entry["rates"], "duplicate link rate")
                entry["rates"][key] = value
    require(result.keys() == links.keys(), "missing per-link station reply")
    for k, v in result.items():
        require(v["address"] == links[k]["addr"], "link address mismatch")
        require({"rx bytes", "rx packets", "tx bytes", "tx packets"} <= v["counters"].keys(),
                "missing per-link packet/byte counters")
    return result


def parse_link_datapath(lines, links):
    result = {}
    for line in lines:
        if not line or set(line) == {"-"}:
            continue
        m = re.fullmatch(r"link\[(\d+)\] (.+?)\s*=\s*(.*)", line)
        require(m, "unparsed link datapath counter")
        link, key, value = int(m[1]), m[2], m[3]
        entry = result.setdefault(link, {})
        if value.isdigit():
            require(key not in entry, "duplicate link datapath counter")
            entry[key] = int(value)
        else:
            for pair in value.split():
                name, count = pair.split(":")
                subkey = f"{key}/{name}"
                require(subkey not in entry, "duplicate link datapath counter")
                entry[subkey] = int(count)
    require(result.keys() == links.keys(), "missing link datapath counters")
    for v in result.values():
        require({"Tx Unicast Frames Enqueued", "Tx Broadcast Frames Enqueued",
                 "Tx Frames Completed", "Tx Frames Dropped"} <= v.keys(),
                "incomplete link datapath counters")
    return result


POOL_COUNTERS = {
    "alloc_fast", "alloc_slow", "alloc_slow_high_order", "alloc_empty",
    "alloc_refill", "alloc_waive", "recycle_cached", "recycle_cache_full",
    "recycle_ring", "recycle_ring_full", "recycle_released_refcnt",
}


def parse_page_pool(lines):
    counters = {}
    for line in lines:
        match = re.fullmatch(r"([a-z_]+) ([0-9]+)", line)
        require(match and match[1] not in counters, "invalid or duplicate page pool counter")
        counters[match[1]] = int(match[2])
    require(counters.keys() == POOL_COUNTERS, "incomplete page pool statistics")
    require(all(v < 2**64 for v in counters.values()), "page pool counter overflow")
    return counters


def page_pool_delta(before, after):
    require(before.keys() == after.keys(), "page pool device set changed")
    result = {}
    for dev in before:
        delta = subtract(before[dev], after[dev])
        # fast also counts pages from a preceding fresh bulk allocation.
        # It measures allocation-path cost, not the fraction of reused pages.
        cached = delta["alloc_fast"] + delta["alloc_refill"]
        total = cached + delta["alloc_slow"] + delta["alloc_slow_high_order"]
        recycled = delta["recycle_cached"] + delta["recycle_ring"]
        returned = recycled + delta["recycle_ring_full"] + delta["recycle_released_refcnt"]
        result[dev] = {
            "counters": delta,
            "allocation_calls": total,
            "cache_or_ring_served_calls": cached,
            "cache_or_ring_served_pct": 100 * cached / total if total else None,
            "recycled_returns": recycled,
            "return_events": returned,
            "recycled_return_pct": 100 * recycled / returned if returned else None,
        }
    return result


RX_ERROR_SOURCES = ("REO", "RXDMA")
RX_ERROR_CODES = 32
RX_ERROR_LINKS = 7
RX_ERROR_TIDS = 17


def parse_rx_error_stats(lines):
    header = "version=1 sources=2 codes=32 links=7 tids=17"
    require(lines and lines[0] == header, "unknown RX error attribution schema")
    result = {}
    for line in lines[1:]:
        fields = line.split()
        require(len(fields) == 3 + RX_ERROR_TIDS and all(v.isdigit() for v in fields),
                "invalid RX error attribution row")
        source, code, link, *counts = map(int, fields)
        key = (source, code, link)
        require(source < len(RX_ERROR_SOURCES) and code < RX_ERROR_CODES and
                link < RX_ERROR_LINKS and key not in result and
                all(v < 2**64 for v in counts), "invalid or duplicate RX error row")
        result[key] = tuple(counts)
    require(len(result) == len(RX_ERROR_SOURCES) * RX_ERROR_CODES * RX_ERROR_LINKS,
            "incomplete RX error attribution matrix")
    return result


def rx_error_delta(before, after):
    require(before.keys() == after.keys(), "RX error device set changed")
    result = {}
    for dev in before:
        rows = subtract(before[dev], after[dev])
        by_code = {}
        for (source, code, link), tids in rows.items():
            for tid, count in enumerate(tids):
                if not count:
                    continue
                key = f"{RX_ERROR_SOURCES[source]}/{code}"
                entry = by_code.setdefault(key, {"total": 0, "links": {}})
                entry["total"] += count
                name = str(link) if link < RX_ERROR_LINKS - 1 else "unknown"
                bucket = entry["links"].setdefault(name, {"total": 0, "descriptor_tids": {}})
                bucket["total"] += count
                name = str(tid) if tid < RX_ERROR_TIDS - 1 else "unknown"
                bucket["descriptor_tids"][name] = count
        result[dev] = by_code
    return result


MON_REFILL_COUNTERS = {"credits", "posted", "batches", "deferred"}


def parse_monitor_refill(radio):
    result = {}
    for path, lines in radio.items():
        dev = path.split("/")[-2]
        counters = {}
        for line in lines:
            if not line.startswith("mon_refill_"):
                continue
            m = re.fullmatch(r"mon_refill_(\w+): (\d+)", line)
            require(m and m[1] in MON_REFILL_COUNTERS | {"pending"} and
                    m[1] not in counters and int(m[2]) < 2**32,
                    "invalid or duplicate monitor refill counter")
            counters[m[1]] = int(m[2])
        if counters:
            require(counters.keys() == MON_REFILL_COUNTERS | {"pending"},
                    "incomplete monitor refill counters")
            require(dev not in result, "duplicate monitor refill radio")
            result[dev] = counters
    require(not result or len(result) == len(radio), "incomplete per-radio monitor refill counters")
    return result


def monitor_refill_delta(before, after):
    require(before.keys() == after.keys(), "monitor refill radio identities changed")
    result = {}
    for dev, counters in before.items():
        later = after[dev]
        delta = subtract({k: counters[k] for k in MON_REFILL_COUNTERS},
                         {k: later[k] for k in MON_REFILL_COUNTERS})
        result[dev] = dict(counters=delta,
                           pending_before=counters["pending"], pending_after=later["pending"],
                           buffers_per_publication=delta["posted"] / delta["batches"]
                           if delta["batches"] else None)
    return result


def parse_tx_matrices(radio):
    tx = {}
    for k, lines in radio.items():
        device = k.split("/")[-2]
        require(device not in tx, "duplicate radio identity")
        tx[device] = {}
        for line in lines:
            if (m := MATRIX.fullmatch(line)) and m[1] in TX_MATRIX.union(*OPTIONAL_TX_MATRICES):
                for pair in m[2].split():
                    index, value = pair.split(":")
                    field = f"{m[1]}/{index}"
                    require(field not in tx[device], "duplicate TX matrix entry")
                    tx[device][field] = int(value)
            elif (m := SCALAR.fullmatch(line)) and m[1] == "Misc Transmit Failures":
                require(m[1] not in tx[device], "duplicate TX scalar")
                tx[device][m[1]] = int(m[2])
        matrices = {k.split("/")[0] for k in tx[device] if "/" in k}
        require(TX_MATRIX <= matrices, "incomplete TX matrices")
        rings = {k.split("/")[1] for k in tx[device] if k.startswith("tx_enqueued/")}
        for group in OPTIONAL_TX_MATRICES:
            if matrices & group:
                require(group <= matrices, "incomplete optional TX matrices")
                require(all({k.split("/")[1] for k in tx[device] if k.startswith(f"{name}/")} == rings
                            for name in group), "incomplete optional TX ring matrix")
    for group in OPTIONAL_TX_MATRICES:
        require(len({bool(group & {k.split("/")[0] for k in counters}) for counters in tx.values()}) == 1,
                "incomplete per-radio optional TX statistics")
    return tx


def parse_edma_affinity(lines, irqs, cpus):
    inventory = {f'rxdesc_{i}' for i in range(12, 16)} | {f'txcmpl_{i}' for i in range(4, 16)}
    irq_names = {}
    for key in irqs:
        irq, label = key.split(':', 1)
        name = label.rsplit(' ', 1)[-1]
        if name in inventory:
            require(name not in irq_names, 'duplicate EDMA IRQ name')
            irq_names[name] = int(irq)
    require(irq_names.keys() == inventory, 'incomplete EDMA IRQ inventory')

    def cpu_set(value):
        result = set()
        for item in value.split(','):
            m = re.fullmatch(r'(\d+)(?:-(\d+))?', item)
            require(m, 'malformed EDMA affinity CPU list')
            first = int(m[1])
            last = int(m[2] or m[1])
            require(first <= last and first in cpus and last in cpus,
                    'EDMA affinity outside online CPUs')
            group = set(range(first, last+1))
            require(not (group & result) and group <= set(cpus), 'duplicate/offline affinity CPU')
            result.update(group)
        return sorted(result)

    result = {}
    for line in lines:
        irq, name, configured, effective = line.split()
        require(name in irq_names and int(irq) == irq_names[name] and name not in result,
                'EDMA IRQ affinity identity mismatch')
        configured, effective = cpu_set(configured), cpu_set(effective)
        require(set(effective) <= set(configured), 'effective EDMA affinity outside configured mask')
        result[name] = dict(configured=configured, effective=effective)
    require(result.keys() == inventory, 'incomplete EDMA affinity')
    return result


def parse(text):
    header, sections_ = sections(text)
    required = {"CPU", "SOFTIRQ", "IRQ", "STATION", "AQL"}
    require(required <= sections_.keys(), "missing required telemetry")
    cpus = {}
    for line in sections_["CPU"]:
        if m := CPU.fullmatch(line):
            values = tuple(map(int, m[2].split()))
            require(len(values) >= 8, "truncated CPU counters")
            # guest/guest_nice are already included in user/nice.
            cpus[int(m[1])] = values[:8]
    require(cpus and sorted(cpus) == list(range(len(cpus))), "noncontiguous CPU IDs")
    ncpu = len(cpus)

    def indexed(lines, regex):
        result = {}
        for line in lines:
            m = regex.fullmatch(line)
            if not m:
                continue
            fields = m[2].split()
            require(len(fields) >= ncpu and all(v.isdigit() for v in fields[:ncpu]),
                    "invalid per-CPU counter")
            key = f"{m[1]}:{' '.join(fields[ncpu:])}".rstrip(":")
            require(key not in result, "duplicate per-CPU counter")
            result[key] = tuple(map(int, fields[:ncpu]))
        return result

    softirqs = indexed(sections_["SOFTIRQ"], re.compile(r"^\s*(\w+):\s+(.*)$"))
    irqs = indexed(sections_["IRQ"], IRQ)
    sta_lines = sections_["STATION"]
    sta = [m.groups() for line in sta_lines if (m := STATION.fullmatch(line))]
    require(len(sta) == 1 and sta[0][1] == "ap-mld0", "expected exactly one lab station")
    fields = {}
    for line in sta_lines:
        if line.startswith("\t"):
            key, value = line.strip().split(":", 1)
            fields[key.strip()] = value.strip()
    require(all(fields[k] == "yes" for k in ("authorized", "authenticated", "associated")),
            "station lost authorization")
    sta_counters = {k: int(fields[k].split()[0]) for k in
                    ("rx bytes", "rx packets", "tx bytes", "tx packets",
                     "tx retries", "tx failed", "rx drop misc", "tx duration", "rx duration")}
    sta_rates = {k: fields[k] for k in ("signal", "signal avg", "tx bitrate", "rx bitrate")}
    aql = {}
    for line in sections_["AQL"]:
        if m := re.fullmatch(r"(\S+)\s+(\d+) us", line):
            aql[m[1]] = int(m[2])
    require("total" in aql, "missing AQL pending")
    radio = {k: v for k, v in sections_.items() if k.startswith("/sys/kernel/debug/ath12k/") and k.endswith("/device_dp_stats")}
    rx_text = "\n".join(header + [line for k, v in radio.items() for line in ["===" + k, *v]])
    tx = parse_tx_matrices(radio)
    extra = {}
    if "TXQ_ARRIVAL" in sections_:
        extra["txq_arrival"] = parse_txq_arrival(sections_["TXQ_ARRIVAL"], cpus)
    if "TXQ_TRYWAKE" in sections_:
        require("TXQ_ARRIVAL" not in sections_, "mixed TXQ wake experiments")
        extra["txq_trywake"] = parse_txq_trywake(sections_["TXQ_TRYWAKE"], cpus)
    if "PPE_RSS" in sections_:
        extra["ppe_rss"] = ppe_rss.parse(sections_["PPE_RSS"])
    if steering := rps.snapshot(sections_):
        extra["rps"] = steering
    if mon := parse_monitor_refill(radio):
        extra["monitor_refill"] = mon
    if "CHANNEL_SURVEY" in sections_:
        extra["channel_survey"] = survey.describe_snapshot(sections_["CHANNEL_SURVEY"])
    if any(k.startswith("REO_CMD ") for k in sections_):
        extra["reo_command"] = reo_cmd.parse_sections(sections_, tx.keys())
    if any(k.startswith("TX_ATTEMPT ") for k in sections_):
        extra["tx_attempt"] = tx_attempt.parse_sections(sections_, tx.keys())
    if "HTT_TX" in sections_:
        extra["htt_tx"] = htt.describe_snapshot(sections_["HTT_TX"], tx.keys())
    if "HTT_RATE" in sections_:
        require("htt_tx" in extra, "rate stats require pdev TX witness")
        extra["htt_rate"] = htt_rate.describe_snapshot(sections_["HTT_RATE"], extra["htt_tx"])
    if "HTT_MLO" in sections_:
        require("htt_tx" in extra, "MLO scheduler stats require pdev TX witness")
        witness = extra["htt_tx"]
        if witness["qualified"]:
            extra["htt_mlo"] = htt_mlo.describe_snapshot(sections_["HTT_MLO"], witness["radios"])
        else:
            extra["htt_mlo"] = dict(qualified=False, reason="unqualified pdev TX reset witness")
    pools = {k.split()[-1]: parse_page_pool(v) for k, v in sections_.items()
             if k.startswith("PAGE_POOL ")}
    if pools:
        require(pools.keys() == tx.keys(), "incomplete per-radio page pool statistics")
        extra["page_pool"] = pools
    errors = {k.split()[-1]: parse_rx_error_stats(v) for k, v in sections_.items()
              if k.startswith("RX_ERROR ")}
    if errors:
        require(errors.keys() == tx.keys(), "incomplete per-radio RX error attribution")
        extra["rx_error_attribution"] = errors
    if "AGGREGATION" in sections_:
        agg = sections_["AGGREGATION"]
        require(agg[0].endswith("/stations/" + sta[0][0]), "wrong aggregation station")
        tids = {}
        links = {}
        link = None
        for line in agg[1:]:
            if m := re.fullmatch(r"(\d+)\s+([01])\s+(0x[0-9a-f]+)\s+(0x[0-9a-f]+)\s+([01])\s+(0x[0-9a-f]+)\s+(\d+)", line):
                tid = int(m[1])
                require(tid not in tids, "duplicate aggregation TID")
                tids[tid] = {"rx": bool(int(m[2])), "rx_token": int(m[3], 16),
                             "rx_ssn": int(m[4], 16), "tx": bool(int(m[5])),
                             "tx_token": int(m[6], 16), "pending": int(m[7])}
            elif m := re.fullmatch(re.escape(agg[0]) + r"/link-(\d+)", line):
                link = int(m[1])
                require(link not in links, "duplicate station link")
                links[link] = {}
            elif link is not None:
                key, value = line.split("=", 1)
                require(key not in links[link], "duplicate link metadata")
                links[link][key] = value if key == "addr" else int(value)
        require(set(tids) == set(range(16)) and set(links) == {0, 1} and
                all(set(v) == {"addr", "rx_duplicates", "rx_fragments"} for v in links.values()),
                "incomplete aggregation or MLO link data")
        extra["aggregation"] = {"tids": tids, "links": links}
    require(("LINK_STATION" in sections_) == ("LINK_DATAPATH" in sections_),
            "incomplete per-link telemetry")
    if "LINK_STATION" in sections_:
        require("aggregation" in extra, "missing independent link identity")
        links = extra["aggregation"]["links"]
        extra["link_station"] = parse_link_station(sections_["LINK_STATION"], sta[0], links)
        extra["link_datapath"] = parse_link_datapath(sections_["LINK_DATAPATH"], links)
    if "AFFINITY" in sections_:
        affinity = {int(irq): cpulist for irq, cpulist in
                    (line.split() for line in sections_["AFFINITY"])}
        require(len(affinity) == len(sections_["AFFINITY"]) == 12,
                "incomplete QCN6432 DP IRQ affinities")
        extra["affinity"] = affinity
    if "EDMA_AFFINITY" in sections_:
        extra["edma_affinity"] = parse_edma_affinity(sections_["EDMA_AFFINITY"], irqs, cpus)
    if "CPUFREQ" in sections_:
        freq = {}
        for line in sections_["CPUFREQ"]:
            path, khz = line.split()
            m = re.fullmatch(r"/sys/devices/system/cpu/cpu(\d+)/cpufreq/scaling_cur_freq", path)
            require(m and int(m[1]) not in freq and int(khz) > 0, "bad CPU frequency sample")
            freq[int(m[1])] = int(khz)
        require(freq.keys() == cpus.keys(), "incomplete CPU frequency sample")
        extra["frequency_khz"] = freq
    return dict(rx=rx_text, cpu=cpus, softirq=softirqs, irq=irqs, sta=sta[0],
                assoc=fields["associated at [boottime]"], sta_counters=sta_counters,
                rates=sta_rates, aql=aql, tx=tx, extra=extra)


def subtract(a, b):
    require(a.keys() == b.keys(), "counter identities changed")
    result = {}
    for k, v in a.items():
        w = b[k]
        if isinstance(v, tuple):
            require(len(v) == len(w) and all(x <= y for x, y in zip(v, w)),
                    f"counter reset: {k}")
            result[k] = [y - x for x, y in zip(v, w)]
        else:
            require(v <= w, f"counter reset: {k}")
            result[k] = w - v
    return result


def cpu_cost(cpu_ticks, station, elapsed_s):
    # /proc/stat exports USER_HZ=100 on the arm64 AP. Guest time is
    # already included in user/nice; callers retain only the first eight fields.
    require(elapsed_s > 0, "empty measurement interval")
    busy = sum(sum(v) - v[3] - v[4] for v in cpu_ticks.values()) / 100
    softirq = sum(v[6] for v in cpu_ticks.values()) / 100
    irq = sum(v[5] for v in cpu_ticks.values()) / 100
    packets = station["rx packets"] + station["tx packets"]
    octets = station["rx bytes"] + station["tx bytes"]
    return {
        "elapsed_s": elapsed_s,
        "busy_core_seconds": busy,
        "softirq_core_seconds": softirq,
        "irq_core_seconds": irq,
        "station_packets": packets,
        "station_bytes": octets,
        "busy_ns_per_station_packet": busy * 1e9 / packets if packets else None,
        "busy_core_seconds_per_station_gbit": busy * 1e9 / (8 * octets) if octets else None,
    }


def parse_txq_counters(lines, cpus, fields, deferred):
    result = {}
    pattern = re.compile(r"(\d+)" + r" (\d+)" * len(fields))
    for line in lines:
        match = pattern.fullmatch(line)
        require(match, "invalid TXQ wake counter")
        cpu, *values = map(int, match.groups())
        counters = dict(zip(fields, values))
        require(cpu not in result and counters["rounds"] <= counters[deferred],
                "invalid TXQ wake CPU/counters")
        result[cpu] = counters
    require(set(result) == set(cpus), "TXQ wake CPU closure mismatch")
    return result


def parse_txq_arrival(lines, cpus):
    return parse_txq_counters(lines, cpus, ("arrivals", "rounds"), "arrivals")


def parse_txq_trywake(lines, cpus):
    return parse_txq_counters(lines, cpus, ("immediate", "contended", "rounds"), "contended")


def txq_counter_delta(before, after):
    require(before.keys() == after.keys(), "TXQ wake CPU closure changed")
    result = {}
    for cpu, old in before.items():
        new = after[cpu]
        require(old.keys() == new.keys() and all(new[k] >= old[k] for k in old),
                "TXQ wake counter reset/schema change")
        result[cpu] = {k: new[k] - old[k] for k in old}
    return result


def txq_arrival_delta(before, after):
    result = txq_counter_delta(before, after)
    arrivals = sum(v["arrivals"] for v in result.values())
    rounds = sum(v["rounds"] for v in result.values())
    return dict(cpus=result, arrivals=arrivals, rounds=rounds,
                arrivals_per_round=arrivals / rounds if rounds else None)


def txq_trywake_delta(before, after):
    result = txq_counter_delta(before, after)
    immediate = sum(v["immediate"] for v in result.values())
    contended = sum(v["contended"] for v in result.values())
    rounds = sum(v["rounds"] for v in result.values())
    arrivals = immediate + contended
    return dict(cpus=result, immediate=immediate, contended=contended, rounds=rounds,
                arrivals=arrivals,
                contention_fraction=contended / arrivals if arrivals else None,
                contended_per_round=contended / rounds if rounds else None)


def compare(before, after):
    a, b = parse(before), parse(after)
    require(a["sta"] == b["sta"] and a["assoc"] == b["assoc"], "station re-associated")
    radio = rx.compare(a["rx"], b["rx"])
    cpu = {}
    cpu_ticks = subtract(a["cpu"], b["cpu"])
    for k, values in cpu_ticks.items():
        total = sum(values)
        require(total > 0, "empty CPU interval")
        cpu[str(k)] = {"busy_pct": 100 * (total - values[3] - values[4]) / total,
                       "softirq_pct": 100 * values[6] / total,
                       "irq_pct": 100 * values[5] / total}
    require(a["extra"].keys() == b["extra"].keys(), "telemetry schema changed")
    extra = {}
    if "txq_arrival" in a["extra"]:
        extra["txq_arrival"] = txq_arrival_delta(a["extra"]["txq_arrival"], b["extra"]["txq_arrival"])
    if "txq_trywake" in a["extra"]:
        extra["txq_trywake"] = txq_trywake_delta(a["extra"]["txq_trywake"], b["extra"]["txq_trywake"])
    if "ppe_rss" in a["extra"]:
        extra["ppe_rss"] = ppe_rss.delta(a["extra"]["ppe_rss"], b["extra"]["ppe_rss"])
    if "rps" in a["extra"]:
        extra["rps"] = rps.delta(a["extra"]["rps"], b["extra"]["rps"])
    if "channel_survey" in a["extra"]:
        extra["channel_survey"] = survey.compare(a["extra"]["channel_survey"],
                                                 b["extra"]["channel_survey"])
    if "reo_command" in a["extra"]:
        extra["reo_command"] = reo_cmd.compare(a["extra"]["reo_command"], b["extra"]["reo_command"])
    if "tx_attempt" in a["extra"]:
        extra["tx_attempt"] = tx_attempt.compare(a["extra"]["tx_attempt"], b["extra"]["tx_attempt"])
    if "htt_tx" in a["extra"]:
        extra["htt_tx"] = htt.compare(a["extra"]["htt_tx"], b["extra"]["htt_tx"])
    if "htt_rate" in a["extra"]:
        extra["htt_rate"] = htt_rate.compare(a["extra"]["htt_rate"], b["extra"]["htt_rate"],
                                              a["extra"]["htt_tx"], b["extra"]["htt_tx"],
                                              extra["htt_tx"])
    if "htt_mlo" in a["extra"]:
        extra["htt_mlo"] = htt_mlo.compare(a["extra"]["htt_mlo"], b["extra"]["htt_mlo"],
                                           a["extra"]["htt_tx"], b["extra"]["htt_tx"],
                                           extra["htt_tx"])
    if "monitor_refill" in a["extra"]:
        extra["monitor_refill"] = monitor_refill_delta(a["extra"]["monitor_refill"],
                                                      b["extra"]["monitor_refill"])
    if "rx_error_attribution" in a["extra"]:
        extra["rx_error_attribution"] = rx_error_delta(a["extra"]["rx_error_attribution"],
                                                       b["extra"]["rx_error_attribution"])
    if "page_pool" in a["extra"]:
        extra["page_pool"] = page_pool_delta(a["extra"]["page_pool"], b["extra"]["page_pool"])
    if "aggregation" in a["extra"]:
        aa, bb = a["extra"]["aggregation"], b["extra"]["aggregation"]
        link_delta = {}
        for k, link in aa["links"].items():
            later = bb["links"][k]
            require(link["addr"] == later["addr"], "station link changed")
            link_delta[k] = subtract({k: v for k, v in link.items() if k != "addr"},
                                     {k: v for k, v in later.items() if k != "addr"})
        extra["aggregation"] = {"before": aa, "after": bb, "link_delta": link_delta}
    if "link_station" in a["extra"]:
        before_links = a["extra"]["link_station"]
        after_links = b["extra"]["link_station"]
        require(before_links.keys() == after_links.keys(), "link set changed")
        extra["link_station"] = {}
        for k, v in before_links.items():
            later = after_links[k]
            require(v["address"] == later["address"], "link peer changed")
            extra["link_station"][k] = {
                "address": v["address"],
                "delta": subtract(v["counters"], later["counters"]),
                "rates": {"before": v["rates"], "after": later["rates"]},
            }
        extra["link_datapath_delta"] = {
            k: subtract(v, b["extra"]["link_datapath"][k])
            for k, v in a["extra"]["link_datapath"].items()
        }
    if "edma_affinity" in a["extra"]:
        require(a["extra"]["edma_affinity"] == b["extra"]["edma_affinity"],
                "EDMA IRQ affinity changed during case")
        extra["edma_affinity"] = a["extra"]["edma_affinity"]
    if "affinity" in a["extra"]:
        require(a["extra"]["affinity"] == b["extra"]["affinity"],
                "IRQ affinity changed during case")
        extra["affinity"] = a["extra"]["affinity"]
    if "frequency_khz" in a["extra"]:
        extra["frequency_khz"] = {"before": a["extra"]["frequency_khz"],
                                  "after": b["extra"]["frequency_khz"]}
    station = subtract(a["sta_counters"], b["sta_counters"])
    return {"radio": radio, "cpu": cpu, "extra": extra,
            "cpu_cost": cpu_cost(cpu_ticks, station, radio["end_s"] - radio["start_s"]),
            "softirq_delta": subtract(a["softirq"], b["softirq"]),
            "irq_delta": subtract(a["irq"], b["irq"]),
            "station_delta": station,
            "station_rates": {"before": a["rates"], "after": b["rates"]},
            "aql_pending_us": {"before": a["aql"], "after": b["aql"]},
            "tx_delta": {k: subtract(v, b["tx"][k]) for k, v in a["tx"].items()}}


def parse_aql_profile(text, boot, intervals):
    """Validate bounded on/off profile, attribute samples to load phases."""
    lines = text.splitlines()
    require(len(lines) > 4, "incomplete AQL profile")
    ready = re.fullmatch(r"AQL_PROFILE_READY boot=([0-9a-f-]{36}) enabled=([01]) original=([01]) seconds=(335)", lines[0])
    require(ready and ready[1] == boot, "AQL profile boot/identity")
    require(lines[-3:] == ["AQL_PROFILE_DRAINED",
                          f"AQL_PROFILE_RESTORE enabled={ready[3]}",
                          "AQL_PROFILE_END rc=0"], "AQL profile did not drain/restore")
    fields = ("VO", "VI", "BE", "BK", "BC/MC", "total")
    rows = []
    for line in lines[1:-3]:
        m = re.fullmatch(r"AQL_PROFILE_SAMPLE (\d+\.\d+) ((?:\d+ ){5}\d+)", line)
        require(m, "invalid AQL sample")
        uptime = float(m[1])
        values = tuple(map(int, m[2].split()))
        require(all(0 <= v <= 2147483647 for v in values), "AQL counter underflow")
        require(not rows or 0 < uptime - rows[-1][0] <= 2, "AQL sample discontinuity")
        rows.append((uptime, values))
    require(rows and 334 <= rows[-1][0] - rows[0][0] <= 340,
            "AQL profile duration")
    phases = {}
    for mode, (start, end) in intervals.items():
        require(rows[0][0] <= start < end <= rows[-1][0], "AQL profile misses load phase")
        active = [(t, v) for t, v in rows if start <= t <= end]
        require(len(active) >= 2 * (end - start), "insufficient AQL phase samples")
        times = [start, *(t for t, _ in active), end]
        gap = max(b - a for a, b in zip(times, times[1:]))
        require(gap <= 2, "AQL phase sample discontinuity")
        pending = {}
        for i, key in enumerate(fields):
            values = sorted(v[i] for _, v in active)
            def percentile(p):
                return values[(len(values) * p + 99) // 100 - 1]
            pending[key] = {"p50": percentile(50), "p95": percentile(95), "max": values[-1]}
        phases[mode] = {"samples": len(active), "max_gap_s": gap, "pending_us": pending}
    return {"enabled": int(ready[2]), "original": int(ready[3]),
            "drained": True, "samples": len(rows), "phases": phases}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("run", type=Path)
    p.add_argument("--band", choices=("24", "5", "6"), required=True)
    args = p.parse_args()
    subprocess.run(["sha256sum", "-c", "SHA256SUMS", "--status"], cwd=args.run, check=True)
    prefix = args.run / f"band-{args.band}"
    result = {}
    for mode in MODES:
        result[mode] = compare(Path(f"{prefix}.load-{mode}-ap-before.txt").read_text(),
                               Path(f"{prefix}.load-{mode}-ap-after.txt").read_text())
    profile = Path(f"{prefix}.ap-aql-profile.txt")
    if profile.exists():
        intervals = {mode: (result[mode]["radio"]["start_s"], result[mode]["radio"]["end_s"])
                     for mode in MODES}
        boots = {result[mode]["radio"]["boot"] for mode in MODES}
        require(len(boots) == 1, "load phases crossed boots")
        result["aql_profile"] = parse_aql_profile(profile.read_text(), boots.pop(), intervals)
    pmu_profile = Path(f"{prefix}.ap-pmu-profile.txt")
    if pmu_profile.exists():
        spec = importlib.util.spec_from_file_location("pmu_profile", Path(__file__).with_name("pmu-profile.py"))
        pmu = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(pmu)
        intervals = {mode: (result[mode]["radio"]["start_s"], result[mode]["radio"]["end_s"])
                     for mode in MODES}
        boots = {result[mode]["radio"]["boot"] for mode in MODES}
        require(len(boots) == 1, "PMU load phases crossed boots")
        result["pmu_profile"] = pmu.parse(pmu_profile.read_text(), boots.pop(), intervals)
    event = re.compile(r"(\d+\.\d+): drv_ampdu_action: .* tid (\d+), ssn (\d+), buf_size (\d+), amsdu (\d+), timeout (\d+) action (\d+)")
    actions = ("rx_start", "rx_stop", "tx_start", "tx_stop_cont",
               "tx_stop_flush", "tx_stop_flush_cont", "tx_operational")
    for endpoint in ("ap", "client"):
        trace = Path(f"{prefix}.{endpoint}-control-trace.txt").read_text()
        events = []
        for m in event.finditer(trace):
            ts, tid, ssn, size, amsdu, timeout, action = m.groups()
            events.append(dict(monotonic_s=float(ts), tid=int(tid), ssn=int(ssn),
                               window=int(size), amsdu=bool(int(amsdu)), timeout=int(timeout),
                               action=actions[int(action)]))
        result[f"{endpoint}_ba_events"] = events
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
