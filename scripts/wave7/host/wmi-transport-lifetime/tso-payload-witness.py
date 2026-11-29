#!/usr/bin/env python3
"""Verify TCP payloads and native TSO use on a pinned Wi-Fi association."""
import argparse
import hashlib
import ipaddress
import json
from pathlib import Path
import runpy
import socket
import struct
import subprocess
import time

LENGTH = 1024**2 + 123
MSS = (0, 256, 536, 1200, 1440)
PORT = 52232
MASK = (1 << 64) - 1


def pattern(length):
    def byte(pos):
        x = (pos + 0x9e3779b97f4a7c15) & MASK
        x = ((x ^ (x >> 30)) * 0xbf58476d1ce4e5b9) & MASK
        x = ((x ^ (x >> 27)) * 0x94d049bb133111eb) & MASK
        return (x ^ (x >> 31)) & 255
    return bytes(byte(i) for i in range(length))


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def transfer(source, target, dev, mss, payload, port=PORT):
    family = socket.AF_INET if source.version == 4 else socket.AF_INET6
    require(source.version == target.version, 'address family mismatch')
    with socket.socket(family, socket.SOCK_STREAM) as s:
        s.settimeout(10)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, dev.encode() + b'\0')
        if mss:
            s.setsockopt(socket.IPPROTO_TCP, socket.TCP_MAXSEG, mss)
        s.bind((str(source), 0))
        s.connect((str(target), port))
        negotiated = s.getsockopt(socket.IPPROTO_TCP, socket.TCP_MAXSEG)
        require(negotiated > 0 and (not mss or negotiated <= mss), 'negotiated MSS')
        require(s.getpeername()[0] == str(target) and s.getsockname()[0] == str(source), 'endpoint mismatch')
        start = time.monotonic()
        s.sendall(payload)
        s.shutdown(socket.SHUT_WR)
        ack = bytearray()
        while len(ack) < 8:
            chunk = s.recv(8 - len(ack))
            require(chunk, 'receiver did not verify payload')
            ack.extend(chunk)
        require(struct.unpack('!Q', ack)[0] == len(payload) and not s.recv(1), 'invalid acknowledgement')
        tcp_info = s.getsockopt(socket.IPPROTO_TCP, socket.TCP_INFO, 104)
        require(len(tcp_info) == 104, 'TCP_INFO truncated')
        retransmits, = struct.unpack_from('=I', tcp_info, 100)
        return dict(mss_requested=mss, mss_negotiated=negotiated, bytes=len(payload),
                    retransmits=retransmits, seconds=time.monotonic() - start)


def witness(source, target, dev, port=PORT):
    payload = pattern(LENGTH)
    cases = [transfer(source, target, dev, mss, payload, port) for mss in MSS]
    return dict(source=str(source), target=str(target), interface=dev,
                bytes_per_case=LENGTH, payload_sha256=hashlib.sha256(payload).hexdigest(),
                cases=cases, qualified=True)


def qualify(mode, data, expected_radio):
    require(set(data) == {'ahb-c000000.wifi', 'ahb-soc@0:wifi'}, 'missing complete TSO telemetry')
    for dev, stats in data.items():
        total = stats['total']
        b, s, c = (total[k] for k in ('batches', 'segments', 'completed'))
        require(0 <= b <= s <= 511 * b and c >= 0, 'invalid TSO counters')
        if mode == 'off':
            require(not (b or s or c), 'unexpected hardware TSO while disabled')
        elif dev == expected_radio:
            require(b > 0 and s > b and c > 0, 'no witnessed multi-segment hardware TSO')
        else:
            require(not (b or s or c), 'TSO activity on unexpected radio')
    return data


def attest(mode, before, after, peer_log, client_report, expected_radio):
    payload = json.loads(client_report)
    require(payload['qualified'] and payload['bytes_per_case'] == LENGTH, 'payload report')
    require(payload['payload_sha256'] == hashlib.sha256(pattern(LENGTH)).hexdigest(), 'payload digest')
    require([c['mss_requested'] for c in payload['cases']] == list(MSS) and
            all(c['bytes'] == LENGTH and c['mss_negotiated'] > 0 for c in payload['cases']), 'incomplete MSS matrix')
    require(peer_log.splitlines() == ['READY'] + [f'PASS bytes={LENGTH}'] * len(MSS), 'peer verification')
    m = runpy.run_path(str(Path(__file__).with_name('compare-load.py')))
    delta = m['load'].compare(before, after)
    return dict(mode=mode, payload=payload, tso=qualify(mode, m['tso_summary'](delta['tx_delta']), expected_radio),
                boot=delta['radio']['boot'], qualified=True)


def selftest(peer):
    for source in (ipaddress.ip_address('127.0.0.1'), ipaddress.ip_address('::1')):
        family = socket.AF_INET if source.version == 4 else socket.AF_INET6
        with socket.socket(family) as reserve:
            reserve.bind((str(source), 0))
            port = reserve.getsockname()[1]
        with subprocess.Popen([str(peer), str(source), str(port), str(source), str(LENGTH), str(len(MSS))],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as p:
            require(p.stdout.readline() == 'READY\n', 'peer readiness')
            report = witness(source, source, 'lo', port)
            out, err = p.communicate(timeout=10)
            require(p.returncode == 0 and not err and out.splitlines() == [f'PASS bytes={LENGTH}'] * len(MSS),
                    'peer verification')
            require(len(report['cases']) == len(MSS), 'missing cases')
        with subprocess.Popen([str(peer), str(source), str(port), str(source), '10', '1'],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as p:
            require(p.stdout.readline() == 'READY\n', 'negative peer readiness')
            with socket.socket(family) as s:
                s.connect((str(source), port))
                s.sendall(bytes(10))
                s.shutdown(socket.SHUT_WR)
                require(not s.recv(1), 'corrupt payload accepted')
            _, err = p.communicate(timeout=10)
            require(p.returncode != 0 and 'payload mismatch' in err, 'corruption not rejected')
    print('TSO_PAYLOAD_WITNESS_PASS ipv4=5 ipv6=5 corrupt=2')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest='command', required=True)
    c = sub.add_parser('client')
    for a in ('source', 'target'):
        c.add_argument(a, type=ipaddress.ip_address)
    c.add_argument('interface')
    a = sub.add_parser('attest')
    a.add_argument('mode', choices=('off', 'on'))
    for name in ('before', 'after', 'peer_log', 'client_report'):
        a.add_argument(name, type=Path)
    a.add_argument('radio', choices=('ahb-c000000.wifi', 'ahb-soc@0:wifi'))
    t = sub.add_parser('selftest')
    t.add_argument('peer', type=Path)
    args = p.parse_args()
    if args.command == 'selftest':
        selftest(args.peer)
    elif args.command == 'client':
        print(json.dumps(witness(args.source, args.target, args.interface), indent=2))
    else:
        print(json.dumps(attest(args.mode, args.before.read_text(), args.after.read_text(),
                                args.peer_log.read_text(), args.client_report.read_text(), args.radio), indent=2))


if __name__ == '__main__':
    main()
