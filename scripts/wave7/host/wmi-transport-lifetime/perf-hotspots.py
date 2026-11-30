#!/usr/bin/env python3
"""Attribute kernel-cycle samples to the exact guarded TCP phase envelopes."""
from collections import Counter, defaultdict
from decimal import Decimal
from pathlib import Path
import re
import subprocess
import tempfile

NS = 1_000_000_000
PERIOD = 5_000_000
SAMPLE = re.compile(r'\s*\[00([0-3])\]\s+K\s+(\d+\.\d{9}):\s+(\d+)\s+([0-9a-f]+)\s+(\S+)\s+\(([^\n]+)\)\s*')
RECORD = re.compile(r'\[0x[0-9a-f]+\]: PERF_RECORD_([A-Z0-9_]+)\b')
SYMBOL = re.compile(r'([0-9a-f]+) [tTwW] (\S+)(?:\s+(\[\S+\]))?')
OFFSET = re.compile(r'(.+)\+0x([0-9a-f]+)')
KERNEL_DSO = '[kernel.kallsyms]'
UNRESOLVED = '[unresolved]'


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def ns(value):
    return int(Decimal(str(value)) * NS)


def record_counts(lines):
    counts = Counter()
    for line in lines:
        if m := RECORD.search(line):
            counts[m[1]] += 1
    require(counts['SAMPLE'] > 0, 'no raw sample records')
    require(not any(counts[k] for k in ('LOST', 'LOST_SAMPLES', 'THROTTLE', 'UNTHROTTLE')),
            'lost or throttled kernel samples')
    return counts['SAMPLE']


def raw_sample_count(data, kallsyms):
    # Decode the raw perf record stream on the host without saving the
    # verbose dump. This also catches LOST_SAMPLES, not only LOST records.
    with tempfile.TemporaryFile() as err:
        with subprocess.Popen(['perf', 'script', '-D', '-i', str(data),
                               '--kallsyms', str(kallsyms)],
                              stdout=subprocess.PIPE, stderr=err, text=True) as p:
            count = record_counts(p.stdout)
            require(p.wait() == 0, 'raw perf decode failed')
        err.seek(0)
        require(not re.search(rb'(?i)lost [1-9][0-9]*|truncated|corrupt|failed to process',
                              err.read()), 'raw perf decode warning')
    return count


def parse(profile, header, samples, symbols, boot, intervals, count):
    lines = profile.splitlines()
    require(len(lines) == 3 and lines[-1] == 'PERF_END rc=0', 'incomplete perf profile')
    begin = re.fullmatch(r'PERF_READY boot=([0-9a-f-]{36}) uptime=(\d+\.\d{2}) period=5000000', lines[0])
    stop = re.fullmatch(r'PERF_STOP boot=([0-9a-f-]{36}) uptime=(\d+\.\d{2})', lines[1])
    require(begin and stop and begin[1] == stop[1] == boot, 'perf boot mismatch')
    ready, end = ns(begin[2]), ns(stop[2])
    require(300*NS <= end-ready <= 360*NS, 'perf sampling duration')
    require(header.splitlines().count('# clockid: boottime (7)') == 1, 'perf clock not BOOTTIME')
    # Match the reported function, DSO and exact symbol-start address.
    # A name alone is not unique across modules or even within one module.
    entries = defaultdict(set)
    for line in symbols.splitlines():
        if m := SYMBOL.fullmatch(line):
            address = int(m[1], 16)
            if address:
                entries[m[3] or KERNEL_DSO, m[2]].add(address)
    require((KERNEL_DSO, '_stext') in entries and len(entries) > 1,
            'missing boot symbol table')

    def attribute(ip, token, dso):
        match = OFFSET.fullmatch(token)
        if not match:
            return UNRESOLVED, 'missing_symbol_offset'
        name, offset = match[1], int(match[2], 16)
        # perf can print a different kernel DSO alias with a vmlinux map.
        owner = KERNEL_DSO if dso == '[kernel.vmlinux]' else dso
        if (owner, name) not in entries:
            return UNRESOLVED, 'unknown_symbol_or_dso'
        if offset > ip or ip - offset not in entries[owner, name]:
            return UNRESOLVED, 'symbol_address_mismatch'
        return owner, name
    phases = {}
    for mode, (a, b) in intervals.items():
        lo, hi = ns(a) + NS//100, ns(b)
        require(ready+NS//100 <= lo < hi <= end, 'perf observer does not enclose load phase')
        phases[mode] = (lo, hi, defaultdict(Counter), Counter())
    last = [-1]*4
    seen = 0
    for line in samples.splitlines():
        if not line.strip():
            continue
        m = SAMPLE.fullmatch(line)
        require(m, 'invalid or non-kernel perf sample')
        cpu, time, period, ip, symbol, dso = m.groups()
        cpu, time, period, ip = int(cpu), ns(time), int(period), int(ip,16)
        require(period == PERIOD and ip > 0 and last[cpu] <= time <= end+NS//100,
                'invalid sample period, address or timestamp')
        last[cpu] = time
        seen += 1
        for lo, hi, by_cpu, by_dso in phases.values():
            if lo <= time < hi:
                key = attribute(ip, symbol, dso)
                by_cpu[cpu][key] += period
                by_dso[key[0]] += period
    require(seen == count, 'raw and decoded perf sample counts differ')

    def describe(values):
        total = sum(values.values())
        unresolved = {sym: cycles for (dso, sym), cycles in values.items() if dso == UNRESOLVED}
        return dict(sampled_cycles=total, samples=total//PERIOD,
                    unresolved_pct=100*sum(unresolved.values())/total if total else None,
                    unresolved_reasons={k: v//PERIOD for k,v in unresolved.items()},
                    functions=[dict(dso=dso, symbol=sym, sampled_cycles=cycles,
                                    pct=100*cycles/total)
                               for (dso,sym),cycles in values.most_common() if dso != UNRESOLVED])

    result = {}
    for mode, (lo, hi, by_cpu, by_dso) in phases.items():
        total = Counter()
        for values in by_cpu.values():
            total.update(values)
        require(sum(total.values()) >= 100*PERIOD, 'insufficient phase cycle samples')
        result[mode] = dict(window_s=(hi-lo)/NS, total=describe(total),
                            cpus={str(c):describe(by_cpu[c]) for c in range(4)},
                            modules=dict(by_dso.most_common()))
    return dict(period_cycles=PERIOD, raw_samples=count, boot=boot, phases=result)


def read(prefix, boot, intervals):
    def path(suffix):
        return Path(f'{prefix}.{suffix}')
    count = raw_sample_count(path('perf.data'), path('kallsyms'))
    return parse(path('ap-perf-profile.txt').read_text(), path('perf.header').read_text(),
                 path('perf.samples').read_text(), path('kallsyms').read_text(),
                 boot, intervals, count)
