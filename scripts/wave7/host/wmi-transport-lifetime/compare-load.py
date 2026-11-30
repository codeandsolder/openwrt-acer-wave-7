#!/usr/bin/env python3
"""Compare independently sealed, matched TCP load measurements across AP builds."""
import argparse
import importlib.util
import json
from pathlib import Path
import re
import runpy


def module(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + '.py'))
    obj = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(obj)
    return obj


load = module('load-ap-delta')
iperf = module('load-result')
lab_hash = module('lab-reo-hash')
seal = runpy.run_path(str(Path(__file__).with_name('verify-wbm-parent.py')))['seal']
require = load.require


def geometry(text):
    # iw reports the primary, center and width separately. An unchanged
    # 80 MHz block is not enough to establish the same control channel.
    lines = text.splitlines()
    require(lines.count('Interface ap-mld0') == 1, 'ambiguous AP interface')
    lines = lines[lines.index('Interface ap-mld0') + 1:]
    values = [v.strip() for v in lines if re.fullmatch(
        r'\s+(?:- link ID .*|channel .*|txpower .*|Radios: .*)', v)]
    require(len(values) == 7, 'missing AP link geometry')
    for link, offset in ((0, 0), (1, 3)):
        require(re.fullmatch(rf'- link ID\s+{link} link addr (?:[0-9a-f]{{2}}:){{5}}[0-9a-f]{{2}}',
                             values[offset]), 'unexpected AP link identity')
        require(re.fullmatch(r'channel \d+ \(\d+ MHz\), width: \d+ MHz, center1: \d+ MHz(?:, center2: \d+ MHz)?',
                             values[offset + 1]), 'malformed AP channel geometry')
        require(re.fullmatch(r'txpower -?\d+\.\d+ dBm', values[offset + 2]), 'malformed AP txpower')
    require(values[6] == 'Radios: 0 1', 'unexpected AP radio mapping')
    return values


def survey_geometry(lines):
    # Counter qualification is independent of geometry qualification.
    # A rejected firmware survey must not hide a changed primary channel.
    result = []
    for side in ('BEFORE', 'AFTER'):
        marker, end = f'GEOMETRY_{side}', f'GEOMETRY_{side}_END rc=0'
        require(lines.count(marker) == lines.count(end) == 1,
                'missing or failed survey geometry observation')
        i, j = lines.index(marker), lines.index(end)
        require(i < j, 'misordered survey geometry observation')
        result.append(geometry('\n'.join(lines[i+1:j])))
    require(result[0] == result[1], 'geometry changed during survey')
    return result[0]


def irq_plans():
    result = {}
    for line in Path(__file__).with_name('irq-plans.txt').read_text().splitlines():
        name, *pairs = line.split()
        plan = dict((int(group), cpu) for group, cpu in (p.split(':') for p in pairs))
        require(name not in result and len(plan) == len(pairs) and
                all(0 <= g < 12 and cpu in ('1', '2', '3') for g, cpu in plan.items()),
                'invalid IRQ plan definition')
        result[name] = plan
    return result


def irq_profile(text, boot, requested=None, group_irqs=None):
    """Attest the complete reversible IRQ profile, including boot and restore."""
    lines = text.splitlines()
    require(len(lines) >= 5 and (len(lines) - 2) % 3 == 0, 'incomplete IRQ profile')
    n = (len(lines) - 2) // 3
    original, applied, restored = {}, {}, {}
    for line in lines[:n]:
        m = re.fullmatch(r'IRQ_PROFILE_ORIGINAL irq=(\d+) group=(\d+) configured=0-3 effective=0', line)
        require(m is not None, 'invalid original IRQ affinity')
        irq, group = map(int, m.groups())
        require(irq not in original and group not in original.values(), 'duplicate IRQ group')
        require(group_irqs is None or group_irqs.get(group) == irq, 'IRQ group identity differs from load snapshot')
        original[irq] = group
    for line in lines[n:2*n]:
        m = re.fullmatch(r'IRQ_PROFILE_APPLIED irq=(\d+) cpu=([1-3])', line)
        require(m is not None, 'invalid applied IRQ affinity')
        irq, cpu = int(m[1]), m[2]
        require(irq in original and irq not in applied, 'unexpected applied IRQ')
        applied[irq] = cpu
    require(applied.keys() == original.keys(), 'incomplete IRQ application')
    plans = irq_plans()
    actual = {original[irq]: cpu for irq, cpu in applied.items()}
    require((requested in plans and actual == plans[requested]) if requested is not None
            else actual in plans.values(), 'unrecognized or incorrect IRQ plan')
    require(lines[2*n] == f'IRQ_PROFILE_READY boot={boot} seconds=335', 'IRQ profile boot mismatch')
    for line in lines[2*n+1:3*n+1]:
        m = re.fullmatch(r'IRQ_PROFILE_RESTORE irq=(\d+) configured=0-3 effective=0', line)
        require(m is not None, 'invalid restored IRQ affinity')
        irq = int(m[1])
        require(irq in applied and irq not in restored, 'unexpected restored IRQ')
        restored[irq] = '0'
    require(restored.keys() == applied.keys() and lines[-1] == 'IRQ_PROFILE_END rc=0',
            'IRQ restore not attested')
    return applied


def edma_tx_profile(text, boot, irq_inventory):
    """Prove exact completion affinity application and restoration."""
    lines = text.splitlines()
    require(len(lines) == 32, 'incomplete EDMA TX profile')
    original = {}
    changed = {}
    for line in lines[:12]:
        m = re.fullmatch(r'EDMA_TX_ORIGINAL ring=(\d+) irq=(\d+) configured=0-3 effective=0', line)
        require(m, 'invalid original EDMA TX affinity')
        ring, irq = map(int, m.groups())
        require(4 <= ring < 16 and ring not in original and irq not in original.values()
                and irq_inventory.get(f'txcmpl_{ring}') == irq, 'EDMA TX IRQ identity mismatch')
        original[ring] = irq
    expected = {ring: (ring-4)%4 for ring in original if (ring-4)%4}
    for line in lines[12:21]:
        m = re.fullmatch(r'EDMA_TX_APPLIED ring=(\d+) irq=(\d+) cpu=([1-3])', line)
        require(m, 'invalid applied EDMA TX affinity')
        ring, irq, cpu = map(int, m.groups())
        require(ring in expected and ring not in changed and original[ring] == irq
                and expected[ring] == cpu, 'unexpected EDMA TX mapping')
        changed[ring] = cpu
    require(changed == expected, 'incomplete EDMA TX application')
    require(lines[21] == f'EDMA_TX_READY boot={boot} seconds=335', 'EDMA TX profile boot mismatch')
    restored = set()
    for line in lines[22:31]:
        m = re.fullmatch(r'EDMA_TX_RESTORE ring=(\d+) irq=(\d+) configured=0-3 effective=0', line)
        require(m, 'invalid restored EDMA TX affinity')
        ring, irq = map(int, m.groups())
        require(ring in expected and ring not in restored and original[ring] == irq,
                'EDMA TX restoration identity mismatch')
        restored.add(ring)
    require(restored == expected.keys() and lines[-1] == 'EDMA_TX_END rc=0',
            'EDMA TX restore not attested')
    return {f'txcmpl_{ring}': cpu for ring,cpu in changed.items()}


def edma_tx_expected(original, plan):
    require(set(plan) == {f'txcmpl_{i}' for i in range(4,16) if i%4}
            and all(plan[k] == int(k.split('_')[1])%4 for k in plan),
            'invalid EDMA TX affinity plan')
    require(all(original.get(f'txcmpl_{i}') == dict(configured=[0,1,2,3], effective=[0])
                for i in range(4,16)), 'unexpected original EDMA TX state')
    return original | {name: dict(configured=[cpu], effective=[cpu]) for name,cpu in plan.items()}


def irq_activity(delta, affinity):
    """Report the actual IRQ distribution without equating IRQs to packets."""
    groups, edma = {}, {}
    for key, counts in delta.items():
        name = key.rsplit(' ', 1)[-1]
        irq = int(key.split(':', 1)[0])
        entry = dict(irq=irq, per_cpu=list(counts), total=sum(counts))
        if m := re.fullmatch(r'pci2_wlan_dp_(\d+)', name):
            group = int(m[1])
            require(group not in groups and group < 12, 'duplicate or invalid QCN6432 group')
            groups[group] = entry
        elif re.fullmatch(r'(?:rxdesc|txcmpl)_\d+', name):
            require(name not in edma, 'duplicate EDMA IRQ name')
            edma[name] = entry
    require(set(groups) == set(range(12)) and
            {v['irq'] for v in groups.values()} == affinity.keys(), 'QCN6432 IRQ/affinity inventory mismatch')
    return dict(qcn6432=groups, edma=edma)


def directional_balance(phases):
    """Normalize simultaneous rates to each direction's own one-way rate."""
    bidir = phases['bidirectional']['directions']
    rates = {d: bidir[d]['mbps'] for d in ('uplink', 'downlink')}
    total = sum(rates.values())
    fractions = {d: rates[d] / phases[d]['directions'][d]['mbps'] for d in rates}
    return dict(aggregate_mbps=total,
                downlink_share=rates['downlink']/total if total else None,
                fraction_of_one_way=fractions,
                normalized_jain_index=sum(fractions.values())**2/(2*sum(x*x for x in fractions.values()))
                if any(fractions.values()) else None)


def reo_seed_witness(before, after, boot):
    """Check the WMI submission witness, not assumed firmware acceptance."""
    expected = {"c000000.wifi", "soc@0:wifi"}
    observations = []
    for capture in (before, after):
        require(capture.splitlines()[0] == boot, 'REO seed capture boot mismatch')
        values = {}
        for line in capture.splitlines():
            if 'lab REO seed ' not in line:
                continue
            match = re.fullmatch(
                r'\[\s*[\d.]+\] ath12k_wifi7_ahb (\S+): lab REO seed '
                r'([0-9a-f]{64}) pdev (\d+) submitted', line)
            require(match is not None, 'malformed lab REO seed witness')
            radio, seed, pdev = match.groups()
            require(radio in expected, 'unknown REO seed radio')
            value = dict(seed=seed, pdev=int(pdev))
            require(radio not in values or values[radio] == value,
                    'REO seed changed during boot')
            values[radio] = value
        require(not values or values.keys() == expected, 'incomplete REO seed witness')
        require(not values or len({v['seed'] for v in values.values()}) == 1,
                'different lab seeds on the two radios')
        observations.append(values)
    require(observations[0] == observations[1], 'REO seed witness changed during run')
    return observations[0] or None


def reo_distribution(counts):
    """Packet shares, effective utilized ring count and dominant share."""
    total = sum(counts.values())
    require(all(v >= 0 for v in counts.values()), 'negative REO delta')
    if not total:
        return None
    shares = {str(k): v / total for k, v in counts.items()}
    return dict(packets=total, ring_shares=shares,
                effective_rings=1 / sum(v*v for v in shares.values()),
                dominant_share=max(shares.values()))


def reo_placement_change(before, after):
    """Total variation is descriptive: shares can change with goodput."""
    result = {}
    for radio in sorted(before.keys() & after.keys()):
        a, b = [reo_distribution(r[radio].get('ring_packets', {})) for r in (before, after)]
        if a is None or b is None:
            continue
        x, y = a['ring_shares'], b['ring_shares']
        result[radio] = dict(before=a, after=b,
                             total_variation=0.5*sum(abs(x.get(k, 0)-y.get(k, 0))
                                                     for k in x.keys() | y.keys()))
    return result


def read_run(path, band):
    names = seal(path)
    prefix = path / f'band-{band}'
    require((path / 'status').read_text().strip() == 'exit=0', 'failed run')
    require('verified=1' in (path / 'client-restore-status.txt').read_text().splitlines(),
            'client restoration not verified')
    require('STACK_ORIGINAL_PASS' in (path / 'client-original-after.txt').read_text(),
            'client restoration not attested')
    tag = Path(f'{prefix}.tag').read_text().strip()
    archive = iperf.load_archive(f'{prefix}.client.tar', tag)
    result = iperf.summarize(f'{prefix}.client.tar', tag, prefix)
    stack = dict(re.findall(r'^candidate (\w+) sha256=([0-9a-f]{64})$', archive['module-stack.txt'], re.M))
    require(stack.keys() == {'mt76', 'mt76_connac_lib', 'mt792x_lib', 'mt7925_common', 'mt7925e'} and
            'STACK_CANDIDATE_PASS' in archive['module-stack.txt'], 'missing client module identity')
    kernel = re.findall(r'^kernel=(\S+)$', archive['firmware.txt'], re.M)
    firmware = sorted(set(re.findall(r'WM Firmware Version: (.*)$', archive['firmware.txt'], re.M)))
    require(len(kernel) == 1 and len(firmware) == 1, 'ambiguous client firmware')
    before = (path / 'ap-before.txt').read_text()
    boot = before.splitlines()[0]
    seed = reo_seed_witness(before, Path(f'{prefix}.ap-after.txt').read_text(), boot)
    ap_geometry = geometry(before)
    state = dict(line.split('=', 1) for line in (path.parent / 'last-state.txt').read_text().splitlines())
    manifest = json.loads((path.parents[2] / 'native-manifest.json').read_text())
    require(state['boot'] == boot and state['rev'] == manifest['revision'] and
            state['builder'] == manifest['builder_commit'] and
            (path.parent / 'status').read_text().strip() == 'SOAK_PASS', 'AP identity mismatch')
    profile = manifest.get('band_profile')
    if profile is not None:
        bands = runpy.run_path(str(Path(__file__).with_name('band-profile.py')))
        high, ch, width, center = bands['PROFILES'][profile]
        freq = (5000 if high == 5 else 5950) + 5*ch
        require(ap_geometry[1] == 'channel 1 (2412 MHz), width: 20 MHz, center1: 2412 MHz' and
                ap_geometry[4] == f'channel {ch} ({freq} MHz), width: {width} MHz, center1: {center} MHz',
                'unexpected RF profile geometry')
        require(band in ('24', str(high)), 'wrong band label')
    else:
        require(band != '6', '6 GHz requires RF profile')
    pm = iperf.pm_values(archive['pm-selected.txt'])
    pm_profile = result['pm_load_profile']
    requested_pm = path / 'client-pm-profile.txt'
    require((requested_pm.read_text().strip() if requested_pm.exists() else None) == pm_profile,
            'requested client PM profile not attested')
    identity = dict(stack=stack, kernel=kernel[0], firmware=firmware[0], geometry=ap_geometry, wireless_policy=manifest['policy_sha256']['etc/config/wireless'],
                    preference=archive['association-preference.txt'], pm=pm, pm_control_profile=pm_profile,
                    variant=(path / 'client-variant.txt').read_text().strip(),
                    iperf_source=result['source'], flow_plan=result['flow_plan'],
                    tcp_source_ports={mode: {d: t['source_ports'] for d, t in traffic.items()
                                            if d in ('uplink', 'downlink')}
                                      for mode, traffic in result['cases'].items()},
                    active_link_mask=result['active_link_mask'], kernel_ap=state['kernel'], radio_ap=state['radio'])
    if seed is not None:
        identity['reo_seed_witness'] = seed
    if profile is not None:
        identity['band_profile'] = profile
    if 'kernel_notes_sha256' in manifest:
        identity['kernel_notes_sha256'] = manifest['kernel_notes_sha256']
    phases = {}
    intervals = {}
    group_irqs = None
    edma_irqs = None
    ppe_witnesses = []
    series_path = Path(f'{prefix}.ap-load-series.txt')
    series_module = None
    prepared_series = None
    if series_path.exists():
        series_text = series_path.read_text()
        # Old sealed observations predate AQL sampling. Requalify all new
        # observations from the raw series, not the derived JSON alone.
        if series_text.splitlines()[0].endswith(' schema=2'):
            series_module = module('load-series')
            prepared_series = series_module.prepare(series_text)
            require(prepared_series[0] == boot and prepared_series[2] is not None,
                    'AQL series identity')
            identity['load_series_schema'] = 2
            identity['aql_policy'] = prepared_series[2]
    for mode in load.MODES:
        pre = Path(f'{prefix}.load-{mode}-ap-before.txt').read_text()
        post = Path(f'{prefix}.load-{mode}-ap-after.txt').read_text()
        for snapshot in (pre, post):
            _, sections = load.sections(snapshot)
            if 'CHANNEL_SURVEY' in sections:
                require(survey_geometry(sections['CHANNEL_SURVEY']) == ap_geometry,
                        'AP geometry changed from preflight')
        lab_before = lab_hash.sections(load.sections(pre)[1])
        lab_after = lab_hash.sections(load.sections(post)[1])
        if lab_before or lab_after:
            require(lab_before.keys() == lab_after.keys() ==
                    {'ahb-c000000.wifi', 'ahb-soc@0:wifi'}, 'incomplete lab REO hash radio set')
        d = load.compare(pre, post)
        require(d['radio']['boot'] == boot, 'phase boot mismatch')
        intervals[mode] = (d['radio']['start_s'], d['radio']['end_s'])
        extra = d['extra']
        require('affinity' in extra, 'missing effective IRQ affinity')
        identity[f'affinity_{mode}'] = extra['affinity']
        activity = irq_activity(d['irq_delta'], extra['affinity'])
        if 'edma_affinity' in extra:
            identity[f'edma_affinity_{mode}'] = extra['edma_affinity']
        current_irqs = {group: entry['irq'] for group, entry in activity['qcn6432'].items()}
        require(group_irqs is None or current_irqs == group_irqs, 'QCN6432 IRQ groups changed between phases')
        group_irqs = current_irqs
        current_edma = {name: entry['irq'] for name,entry in activity['edma'].items()}
        require(edma_irqs is None or edma_irqs == current_edma, 'EDMA IRQ inventory changed')
        edma_irqs = current_edma
        identity[f'link_stats_{mode}'] = 'link_station' in extra
        identity[f'rx_error_stats_{mode}'] = 'rx_error_attribution' in extra
        identity[f'channel_survey_{mode}'] = 'channel_survey' in extra
        identity[f'htt_tx_{mode}'] = 'htt_tx' in extra
        identity[f'htt_rate_{mode}'] = 'htt_rate' in extra
        identity[f'htt_mlo_{mode}'] = 'htt_mlo' in extra
        identity[f'reo_command_{mode}'] = 'reo_command' in extra
        identity[f'tx_attempt_{mode}'] = 'tx_attempt' in extra
        traffic = result['cases'][mode]
        station = d['station_delta']
        reo = {}
        for dev, counters in d['radio']['increments'].items():
            received = sum(v for k, v in counters.items() if k.startswith('REO Rx Received/'))
            oor = counters.get('REO errors/Frame OOR', 0)
            ring_counts = {}
            for key, n in counters.items():
                if m := re.fullmatch(r'REO Rx Received/Ring(\d+)/\d+', key):
                    ring = int(m[1]) - 1
                    ring_counts[ring] = ring_counts.get(ring, 0) + n
            require(sum(ring_counts.values()) == received, 'unrecognized REO ring counter')
            reo[dev] = dict(received=received, ring_packets=ring_counts,
                            oor=oor, ba_dup=counters.get('REO errors/BA dup', 0),
                            oor_per_1000_received=1000 * oor / received if received else None)
        directions = {}
        for direction in ('uplink', 'downlink'):
            if direction in traffic:
                t = traffic[direction]
                directions[direction] = dict(mbps=t['receiver_mbps'], retransmits=t['sender_retransmits'],
                    retransmits_per_MiB=t['sender_retransmits'] * 2**20 / t['receiver_bytes'])
        phases[mode] = dict(directions=directions, latency=traffic['latency'], reo=reo,
                            tx_failed=station['tx failed'], tx_packets=station['tx packets'],
                            tx_failed_per_1000=1000 * station['tx failed'] / station['tx packets'] if station['tx packets'] else None,
                            tx_airtime_us=station['tx duration'], cpu=d['cpu'], cpu_cost=d['cpu_cost'],
                            rates=d['station_rates'], irq_activity=activity)
        if prepared_series is not None:
            series_report = series_module.summarize_prepared(prepared_series, d)
            saved = json.loads(Path(f'{prefix}.load-{mode}-series.json').read_text())
            require(json.loads(json.dumps(series_report)) == saved,
                    'derived load series differs from raw evidence')
            phases[mode]['aql'] = series_report['aql']
        if 'rps' in extra:
            identity[f'rps_{mode}'] = extra['rps']['identity']
            phases[mode]['softnet'] = extra['rps']['cpus']
        ppe = extra.get("ppe_rss")
        ppe_witnesses.append(ppe["identity"] if ppe else None)
        if ppe:
            phases[mode]["ppe_rss"] = ppe
        if "txq_arrival" in extra:
            phases[mode]["txq_arrival"] = extra["txq_arrival"]
        if "txq_trywake" in extra:
            phases[mode]["txq_trywake"] = extra["txq_trywake"]
        if lab_before:
            phases[mode]['lab_reo_hash'] = lab_hash.delta(lab_before, lab_after)
            identity[f'lab_reo_hash_{mode}'] = True
        if doorbells := doorbell_summary(d['tx_delta']):
            phases[mode]['tx_doorbells'] = doorbells
        if retirement := retirement_summary(d['tx_delta']):
            phases[mode]['tx_retirement'] = retirement
        if tso := tso_summary(d['tx_delta']):
            phases[mode]['tx_tso'] = tso
        if 'monitor_refill' in extra:
            phases[mode]['monitor_refill'] = extra['monitor_refill']
        if 'tx_attempt' in extra:
            phases[mode]['tx_attempt'] = extra['tx_attempt']
        if 'reo_command' in extra:
            phases[mode]['reo_command'] = extra['reo_command']
        if 'htt_rate' in extra:
            phases[mode]['htt_rate'] = extra['htt_rate']
        if 'htt_mlo' in extra:
            phases[mode]['htt_mlo'] = extra['htt_mlo']
        if 'htt_tx' in extra:
            phases[mode]['htt_tx'] = extra['htt_tx']
        if 'channel_survey' in extra:
            phases[mode]['channel_survey'] = extra['channel_survey']
    phases['bidirectional']['directional_balance'] = directional_balance(phases)
    pmu = Path(f'{prefix}.ap-pmu-profile.txt')
    if pmu.exists():
        require('kernel_notes_sha256' in manifest, 'PMU profile without diagnostic kernel')
        report = module('pmu-profile').parse(pmu.read_text(), boot, intervals)
        for mode, profile in report['phases'].items():
            phases[mode]['pmu_profile'] = profile
    if Path(f'{prefix}.ap-perf-profile.txt').exists():
        require('kernel_notes_sha256' in manifest and not pmu.exists(), 'invalid perf diagnostic profile')
        report = module('perf-hotspots').read(prefix, boot, intervals)
        for mode, profile in report['phases'].items():
            phases[mode]['perf_hotspots'] = profile
    identity['diagnostic_profiles'] = sorted(n.split('.ap-', 1)[1] for n in names
        if n.startswith(f'band-{band}.ap-') and
        (n.endswith('-profile.txt') or n.endswith('-series.txt')))
    # AQL on/off, if used, must actually agree, not just share a filename.
    aql = Path(f'{prefix}.ap-aql-profile.txt')
    if aql.exists():
        m = re.search(r'^AQL_PROFILE_READY .* enabled=([01]) ', aql.read_text(), re.M)
        require(m, 'missing AQL profile state')
        identity['aql_enabled'] = int(m[1])
    aql_limit = Path(f'{prefix}.ap-aql-limit-profile.txt')
    if aql_limit.exists():
        require(not aql.exists() and 'aql_policy' in identity, 'AQL limit requires series and no enable toggle')
        identity['aql_limit_profile'] = module('aql-limit-profile').parse(
            aql_limit.read_text(), boot, intervals, identity['aql_policy'])
    irq = Path(f'{prefix}.ap-irq-profile.txt')
    plan = Path(f'{prefix}.irq-plan.txt')
    require(not plan.exists() or irq.exists(), 'requested IRQ plan without attestation')
    applied = irq_profile(irq.read_text(), boot, plan.read_text().strip() if plan.exists() else None, group_irqs) if irq.exists() else None
    if applied is not None:
        for mode in load.MODES:
            affinity = identity[f'affinity_{mode}']
            require(applied.keys() <= affinity.keys() and
                    affinity == (dict.fromkeys(affinity, '0') | applied),
                    'measured affinity does not match applied IRQ profile')
    edma_trace = Path(f'{prefix}.ap-edma-tx-profile.txt')
    edma_applied = None
    if edma_trace.exists():
        edma_applied = edma_tx_profile(edma_trace.read_text(), boot, edma_irqs)
        for mode in load.MODES:
            affinity = identity.get(f'edma_affinity_{mode}')
            require(affinity is not None, 'missing measured EDMA affinity')
            original = affinity | {name: dict(configured=[0,1,2,3], effective=[0])
                                   for name in edma_applied}
            require(edma_tx_expected(original, edma_applied) == affinity,
                    'EDMA profile differs from measured affinity')
    rps_trace = Path(f'{prefix}.ap-rps-profile.txt')
    rps_plan = Path(f'{prefix}.rps-plan.txt')
    require(rps_trace.exists() == rps_plan.exists(), 'incomplete RPS profile evidence')
    rps_mask = None
    if rps_trace.exists():
        rps_mask = load.rps.witness(rps_trace.read_text(), boot, rps_plan.read_text().strip())
        for mode in load.MODES:
            rps_state = identity.get(f'rps_{mode}')
            require(rps_state is not None, 'missing RPS load-boundary state')
            for dev in ('lan','switch'):
                require(rps_state['devices'].get(dev) == dict.fromkeys(
                    ('0','1','2','3'), {'mask':rps_mask,'flows':0}),
                    'RPS profile differs from measured steering')
    require(all(w == ppe_witnesses[0] for w in ppe_witnesses),
            "PPE RSS witness changed or missing between phases")
    if ppe_witnesses[0] is not None:
        identity["ppe_rss_witness"] = ppe_witnesses[0]
    return dict(path=str(path), boot=boot, revision=state['rev'], image_sha256=manifest['image_sha256'],
                identity=identity, phases=phases, irq_profile=applied, rps_profile=rps_mask, edma_tx_profile=edma_applied)


def doorbell_summary(tx_delta):
    """Report actual TCL publications, including full-ring retry writes."""
    result = {}
    for dev, counters in tx_delta.items():
        rings = {k.split("/")[1]: v for k, v in counters.items()
                 if k.startswith("tx_doorbells/")}
        if not rings:
            continue
        def summary(queued, writes):
            return dict(enqueued=queued, doorbells=writes,
                        doorbells_per_descriptor=writes / queued if queued else None)
        result[dev] = dict(
            total=summary(sum(counters[f"tx_enqueued/{r}"] for r in rings), sum(rings.values())),
            rings={r: summary(counters[f"tx_enqueued/{r}"], v) for r, v in rings.items()})
    return result


def tso_summary(tx_delta):
    """Per-radio TSO activity; completions can straddle the load interval."""
    result = {}
    for dev, counters in tx_delta.items():
        rings = {k.split('/')[1] for k in counters if k.startswith('tx_tso_batches/')}
        if not rings:
            continue

        def summary(selected):
            batches = sum(counters[f'tx_tso_batches/{r}'] for r in selected)
            segments = sum(counters[f'tx_tso_segments/{r}'] for r in selected)
            completed = sum(counters[f'tx_tso_completed/{r}'] for r in selected)
            enqueued = sum(counters[f'tx_enqueued/{r}'] for r in selected)
            return dict(batches=batches, segments=segments, completed=completed,
                        segments_per_batch=segments / batches if batches else None,
                        fraction_of_descriptors=segments / enqueued if enqueued else None)

        result[dev] = dict(total=summary(rings),
                           rings={r: summary((r,)) for r in sorted(rings)})
    return result



def retirement_summary(tx_delta):
    """Report actual WBM batch occupancy and cookie-pool lock acquisitions."""
    result = {}
    for dev, counters in tx_delta.items():
        rings = {k.split('/')[1] for k in counters if k.startswith('tx_retire_batches/')}
        if not rings:
            continue

        def summary(selected):
            records, batches, locks, completed = (
                sum(counters[f'{name}/{ring}'] for ring in selected)
                for name in ('tx_retire_records', 'tx_retire_batches',
                             'tx_cookie_pool_locks', 'tx_completed'))
            return dict(records=records, batches=batches, cookie_pool_locks=locks,
                        completed=completed, records_per_batch=records / batches if batches else None,
                        pool_locks_per_completion=locks / completed if completed else None)

        result[dev] = dict(total=summary(rings),
                           rings={r: summary((r,)) for r in sorted(rings)})
    return result

def ethernet_rps_off(run):
    states = [run['identity'].get(f'rps_{mode}') for mode in load.MODES]
    return all(state and state['sock_flow_entries'] == 0 and
               all(set(state['devices'].get(dev, {})) == {'0', '1', '2', '3'} and
                   all(q == {'mask': 0, 'flows': 0} for q in state['devices'][dev].values())
                   for dev in ('lan', 'switch')) for state in states)


def check_ppe_seed(run, seed):
    witness = run['identity'].get('ppe_rss_witness')
    require(re.fullmatch(r'[0-9a-f]{8}', seed) and witness and witness['seed'] == seed,
            'required PPE RSS register seed not attested')


def compare(a, b, *, describe_unmatched=False, compare_pm=False, compare_irq=False, compare_rps=False, compare_edma_tx=False, compare_aql_limit=False, compare_flow=False, require_reo_seed=None, require_ppe_seed=None):
    seeds = [r['identity'].get('reo_seed_witness') for r in (a, b)]
    same_boot = bool(a.get('boot')) and a.get('boot') == b.get('boot')
    if require_reo_seed is not None:
        require(re.fullmatch(r'[0-9a-f]{64}', require_reo_seed) and all(
            seed and len(seed) == 2 and all(v['seed'] == require_reo_seed for v in seed.values())
            for seed in seeds), 'required lab REO seed not attested')
    seed_status = ('same_boot' if same_boot else
                   'same_submitted_lab_seed' if seeds[0] and seeds[0] == seeds[1] else
                   'uncontrolled_across_boots')
    ppe = [r['identity'].get('ppe_rss_witness') for r in (a, b)]
    if require_ppe_seed is not None:
        for run in (a, b):
            check_ppe_seed(run, require_ppe_seed)
    ppe_status = ('same_boot' if same_boot else
                  'same_attested_config' if ppe[0] and ppe[0] == ppe[1] else
                  'uncontrolled_across_boots')
    mismatches = sorted(k for k in a['identity'].keys() | b['identity'].keys()
                        if a['identity'].get(k) != b['identity'].get(k))
    if ppe_status == "uncontrolled_across_boots" and any(ethernet_rps_off(r) for r in (a,b)):
        mismatches = sorted(set(mismatches) | {"uncontrolled_ppe_rss"})
    if compare_pm:
        require(a.get('boot') == b.get('boot') and a.get('image_sha256') == b.get('image_sha256'),
                'PM contrast requires the same AP image and boot')
        require(mismatches == ['pm', 'pm_control_profile'] and all(
            x['identity'].get('pm_control_profile') in iperf.PM_POLICIES for x in (a,b)),
                f'PM contrast has uncontrolled differences: {mismatches}')
    elif compare_flow:
        require(same_boot and a.get('image_sha256') == b.get('image_sha256'),
                'flow contrast requires same image and boot')
        require(mismatches == ['flow_plan','tcp_source_ports'],
                f'flow contrast uncontrolled differences: {mismatches}')
        plans = iperf.flow_plans()
        for r in (a,b):
            ident = r['identity']
            name = ident['flow_plan']
            require(name in plans and ident['tcp_source_ports'] == iperf.flow_ports(plans[name]),
                    'flow contrast differs from registered tuples')
    elif compare_aql_limit:
        require(same_boot and a.get('image_sha256') == b.get('image_sha256'),
                'AQL limit contrast requires same image and boot')
        before, after = a['identity'], b['identity']
        require(mismatches == ['aql_limit_profile', 'aql_policy', 'diagnostic_profiles'],
                f'AQL limit contrast uncontrolled differences: {mismatches}')
        treatment = after['aql_limit_profile']
        require(treatment['original'] == before['aql_policy'] and
                module('aql-limit-profile').expected_policy(before['aql_policy'], treatment['requested_high_us']) ==
                after['aql_policy'], 'AQL limit treatment differs from control')
        require('aql-limit-profile.txt' not in before['diagnostic_profiles'] and
                sorted(before['diagnostic_profiles']+['aql-limit-profile.txt']) == after['diagnostic_profiles'],
                'unexpected diagnostic profile changes')
    elif compare_edma_tx:
        require(same_boot and a.get('image_sha256') == b.get('image_sha256'),
                'EDMA TX contrast requires same image and boot')
        plan = b.get('edma_tx_profile')
        require(a.get('edma_tx_profile') is None and plan, 'missing EDMA TX profile')
        expected = ['diagnostic_profiles', *(f'edma_affinity_{mode}' for mode in load.MODES)]
        require(mismatches == sorted(expected), f'EDMA TX contrast uncontrolled differences: {mismatches}')
        before, after = a['identity'], b['identity']
        require('edma-tx-profile.txt' not in before['diagnostic_profiles'] and
                sorted(before['diagnostic_profiles']+['edma-tx-profile.txt']) == after['diagnostic_profiles'],
                'unexpected diagnostic profile changes')
        for mode in load.MODES:
            require(edma_tx_expected(before[f'edma_affinity_{mode}'], plan) ==
                    after[f'edma_affinity_{mode}'], 'unexpected EDMA affinity change')
    elif compare_rps:
        require(same_boot and a.get('image_sha256') == b.get('image_sha256'),
                'RPS contrast requires same image and boot')
        require(a.get('rps_profile') is None and b.get('rps_profile') in (0,15),
                'expected baseline vs attested RPS profile')
        expected = ['diagnostic_profiles', *(f'rps_{mode}' for mode in load.MODES)]
        require(mismatches == sorted(expected), f'RPS contrast has uncontrolled differences: {mismatches}')
        before, after = a['identity'], b['identity']
        require('rps-profile.txt' not in before['diagnostic_profiles'] and
                sorted(before['diagnostic_profiles']+['rps-profile.txt']) == after['diagnostic_profiles'],
                'unexpected diagnostic profile changes')
        for mode in load.MODES:
            require(load.rps.expected_state(before[f'rps_{mode}'], b['rps_profile']) ==
                    after[f'rps_{mode}'], 'unexpected RPS steering change')
    elif compare_irq:
        require(a.get('boot') == b.get('boot') and a.get('image_sha256') == b.get('image_sha256'),
                'IRQ contrast requires the same AP image and boot')
        pa, pb = a.get('irq_profile'), b.get('irq_profile')
        require(pa != pb and (pa or pb), 'missing distinct IRQ experiment attestations')
        expected = [f'affinity_{mode}' for mode in load.MODES]
        if bool(pa) != bool(pb):
            expected.append('diagnostic_profiles')
        require(mismatches == sorted(expected), f'IRQ contrast has uncontrolled differences: {mismatches}')
        before, after = a['identity'], b['identity']
        for identity, profile in ((before, pa), (after, pb)):
            require(('irq-profile.txt' in identity['diagnostic_profiles']) == bool(profile),
                    'IRQ diagnostic profile mismatch')
        require([p for p in before['diagnostic_profiles'] if p != 'irq-profile.txt'] ==
                [p for p in after['diagnostic_profiles'] if p != 'irq-profile.txt'],
                'unexpected diagnostic profile changes')
        for mode in load.MODES:
            original, applied = before[f'affinity_{mode}'], after[f'affinity_{mode}']
            require(original.keys() == applied.keys(), 'IRQ inventory changed')
            zero = dict.fromkeys(original, '0')
            require((pa or {}).keys() <= zero.keys() and (pb or {}).keys() <= zero.keys() and
                    original == (zero | (pa or {})) and applied == (zero | (pb or {})),
                    'uncontrolled IRQ affinity changes')
    else:
        require(not mismatches or describe_unmatched, f'unmatched experimental conditions: {mismatches}')
    changes = {}
    for mode in load.MODES:
        p, q = a['phases'][mode], b['phases'][mode]
        changes[mode] = dict(goodput_pct={k: 100 * (q['directions'][k]['mbps'] / v['mbps'] - 1)
            for k, v in p['directions'].items()}, rtt_ms={family: {
                'before': p['latency'][family]['rtt_ms'], 'after': q['latency'][family]['rtt_ms']}
                for family in ('v4', 'v6')},
            reo_placement=reo_placement_change(p.get('reo', {}), q.get('reo', {})))
    return dict(reo_seed_status=seed_status, ppe_rss_status=ppe_status, matched=not mismatches, matched_except_pm=compare_pm, matched_except_irq=compare_irq, matched_except_rps=compare_rps, matched_except_edma_tx=compare_edma_tx, matched_except_aql_limit=compare_aql_limit, matched_except_flow=compare_flow, mismatches=mismatches,
                baseline=a, candidate=b, changes=changes)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('baseline', type=Path)
    parser.add_argument('candidate', type=Path, nargs='?')
    parser.add_argument('--describe-run', action='store_true', help='qualify a new independent baseline')
    parser.add_argument('--band', required=True, choices=('24', '5', '6'))
    parser.add_argument('--describe-unmatched', action='store_true',
                        help='report descriptive contrasts, explicitly identifying unmatched conditions')
    parser.add_argument('--candidate-band', choices=('24', '5', '6'),
                        help='explicitly unmatched cross-band contrast')
    parser.add_argument('--compare-pm', action='store_true',
                        help='compare explicit requested PM policies on the same AP boot')
    parser.add_argument('--compare-irq', action='store_true',
                        help='compare an attested reversible IRQ profile on the same AP boot')
    parser.add_argument('--compare-rps', action='store_true', help='compare an attested reversible Ethernet RPS profile on the same AP boot')
    parser.add_argument('--compare-edma-tx', action='store_true', help='compare an attested EDMA completion-only profile on the same AP boot')
    parser.add_argument('--compare-aql-limit', action='store_true', help='compare a reversible same-boot BE high limit')
    parser.add_argument('--compare-flow', action='store_true', help='compare distinct registered TCP tuple/stream plans on the same boot')
    parser.add_argument('--require-reo-seed', help='require identical boot-log witness of submitted lab seed')
    parser.add_argument('--require-ppe-seed', help='require identical PPE RSS hardware seed')
    args = parser.parse_args()
    require(sum((args.compare_pm, args.compare_irq, args.compare_rps, args.compare_edma_tx, args.compare_aql_limit, args.compare_flow, args.describe_unmatched)) <= 1, 'choose one comparison mode')
    require(args.candidate_band is None or (args.describe_unmatched and not args.describe_run),
            'cross-band contrast must be explicitly unmatched')
    if args.describe_run:
        require(args.candidate is None and not args.describe_unmatched and not args.compare_pm and not args.compare_irq and not args.compare_rps and not args.compare_edma_tx and not args.compare_aql_limit and not args.compare_flow, 'baseline mode takes one run')
        result = read_run(args.baseline.resolve(), args.band)
        if args.require_reo_seed:
            seed = result['identity'].get('reo_seed_witness')
            require(seed and all(v['seed'] == args.require_reo_seed for v in seed.values()),
                    'required lab REO seed not attested')
        if args.require_ppe_seed:
            check_ppe_seed(result, args.require_ppe_seed)
        print(json.dumps(result, indent=2))
        return
    require(args.candidate is not None, 'comparison requires two runs')
    print(json.dumps(compare(read_run(args.baseline.resolve(), args.band),
                             read_run(args.candidate.resolve(), args.candidate_band or args.band),
                             describe_unmatched=args.describe_unmatched, compare_pm=args.compare_pm,
                             compare_irq=args.compare_irq, compare_rps=args.compare_rps, compare_edma_tx=args.compare_edma_tx, compare_aql_limit=args.compare_aql_limit, compare_flow=args.compare_flow, require_reo_seed=args.require_reo_seed, require_ppe_seed=args.require_ppe_seed), indent=2))


if __name__ == '__main__':
    main()
