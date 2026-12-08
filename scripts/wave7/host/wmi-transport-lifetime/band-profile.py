#!/usr/bin/env python3
"""Immutable Wave 7 lab RF profiles, derived from the stock mi04.1-c2 board."""
import argparse
import hashlib
import re
import runpy
import struct
import subprocess
import tempfile
from pathlib import Path

PROFILES = {
    '5g80': (5, 36, 80, 5210),
    '5g160': (5, 36, 160, 5250),
    '6g80': (6, 5, 80, 5985),
    '6g160': (6, 5, 160, 6025),
}
def read_pins(name):
    manifest = Path(__file__).resolve().parents[2] / name
    return {path: digest for digest, path in
            (line.split('  ', 1) for line in manifest.read_text().splitlines())}


base_pins = read_pins('firmware.sha256')
PINS = {path: (base_pins[path], digest)
        for path, digest in read_pins('firmware-6ghz.sha256').items()}
TLMM = '/soc@0/pinctrl@1000000'
RADIO = '/soc@0/wifi'
HOGS = ('wave7-rf-select-49', 'wave7-rf-select-50')


def require(ok, why):
    if not ok:
        raise ValueError(why)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def radio_pins(base, profile):
    band = PROFILES[profile][0]
    result = dict(base)
    for path, pair in PINS.items():
        require(result.get(path) == pair[0], 'unexpected parent pin ' + path)
        result[path] = pair[band == 6]
    return result


def profile_options(profile):
    band, channel, width, _ = PROFILES[profile or '5g80']
    options = {'band': f'{band}g', 'channel': str(channel),
               'htmode': f'EHT{width}', 'country': 'PL'}
    if band == 6:
        options['he_6ghz_reg_pwr_type'] = '0'
    else:
        options['noscan'] = '1'
    return options


def radio_section(data, profile):
    """Locate a unique canonical radio1 stanza and attest its RF policy."""
    options = profile_options(profile)
    sections = re.split(r'(?m)(?=^config )', data.decode())
    matches = [i for i, s in enumerate(sections)
               if s.startswith("config wifi-device 'radio1'\n")]
    require(len(matches) == 1, 'unique radio1')
    i = matches[0]
    s = sections[i]
    for key in ('band', 'channel', 'htmode', 'country', 'noscan',
                'he_6ghz_reg_pwr_type', 'hostapd_options'):
        # Reject duplicates, lists, and noncanonical alternative syntax
        # rather than changing just the first option of an ambiguous stanza.
        lines = re.findall(r'(?m)^\s*(?:option|list) ' + key + r'\b[^\n]*', s)
        if key in options:
            expected = f"\toption {key} '{options[key]}'\n"
            require(len(lines) == 1 and s.count(expected) == 1,
                    'unexpected source radio1 ' + key)
        else:
            require(not lines, 'unexpected radio1 override ' + key)
    return sections, i


def wireless(data, profile, source=None):
    """Change RF geometry only, from the exact declared parent profile."""
    sections, i = radio_section(data, source)
    old, new = profile_options(source), profile_options(profile)
    s = sections[i]
    for key in ('band', 'channel', 'htmode'):
        s = s.replace(f"\toption {key} '{old[key]}'\n",
                      f"\toption {key} '{new[key]}'\n")
    for previous, following in (('noscan', 'he_6ghz_reg_pwr_type'),
                                ('he_6ghz_reg_pwr_type', 'noscan')):
        if previous in old and following in new:
            s = s.replace(f"\toption {previous} '{old[previous]}'\n",
                          f"\toption {following} '{new[following]}'\n")
    sections[i] = s
    result = ''.join(sections).encode()
    radio_section(result, profile)
    return result


def properties(data):
    """Parse FDT property inventory, including large inline FIT payloads."""
    magic, total, start, strings, _, version, _, _, slen, length = struct.unpack_from('>10I', data)
    require(magic == 0xd00dfeed and total <= len(data) and version >= 17, 'FDT header')
    require(start + length <= total and strings + slen <= total, 'FDT bounds')
    result, nodes, stack = {}, set(), []
    pos = start
    while pos < start + length:
        token, = struct.unpack_from('>I', data, pos)
        pos += 4
        if token == 1:
            end = data.index(b'\0', pos, start + length)
            stack.append(data[pos:end].decode())
            pos = (end + 4) & ~3
            node = '/'.join(stack) or '/'
            require(node not in nodes, 'duplicate node')
            nodes.add(node)
        elif token == 2:
            require(bool(stack), 'FDT unbalanced')
            stack.pop()
        elif token == 3:
            size, offset = struct.unpack_from('>II', data, pos)
            pos += 8
            require(bool(stack) and offset < slen and pos + size <= start + length, 'FDT property bounds')
            end = data.index(b'\0', strings + offset, strings + slen)
            key = ('/'.join(stack) or '/', data[strings + offset:end].decode())
            require(key not in result, 'duplicate property')
            result[key] = data[pos:pos + size]
            pos = (pos + size + 3) & ~3
        elif token == 4:
            continue
        elif token == 9:
            require(not stack, 'FDT unbalanced')
            return nodes, result
        else:
            raise ValueError('unknown FDT token')
    raise ValueError('missing FDT end')


def band_id(profile):
    return 0x91 if profile and PROFILES[profile][0] == 6 else 0x53


def hog_properties(profile, index):
    name = HOGS[index]
    high = index == (PROFILES[profile][0] == 6)
    return {'gpio-hog': b'', 'gpios': struct.pack('>II', 49 + index, 0),
            'line-name': name.encode() + b'\0',
            'output-high' if high else 'output-low': b''}


def verify_rf_dtb(data, profile):
    """Check the compiled native physical board selection itself."""
    nodes, props = properties(data)
    require(profile in PROFILES, 'invalid RF profile')
    require(props[TLMM, 'compatible'] == b'qcom,ipq5332-tlmm\0',
            'wrong GPIO controller')
    require(props[RADIO, 'compatible'] == b'qcom,qcn6432-wifi\0',
            'wrong external radio')
    require(props[RADIO, 'qcom,board_id'] == struct.pack('>I', band_id(profile)),
            'wrong native RF board ID')
    require(props.get((TLMM, 'status'), b'okay\0') == b'okay\0',
            'disabled GPIO controller')
    for index, name in enumerate(HOGS):
        node = TLMM + '/' + name
        actual = {key[1]: value for key, value in props.items() if key[0] == node}
        require(node in nodes and actual == hog_properties(profile, index)
                and not any(n.startswith(node + '/') for n in nodes),
                'wrong native RF switch ' + name)
    # No other TLMM hog may drive either of the physical RF selects.
    for node in nodes:
        if node.startswith(TLMM + '/') and (node, 'gpio-hog') in props:
            cells = props[node, 'gpios']
            require(len(cells) % 8 == 0, 'unexpected GPIO hog cells')
            if node not in {TLMM + '/' + name for name in HOGS}:
                require(not any(pin in (49, 50)
                                for pin, _ in struct.iter_unpack('>II', cells)),
                        'competing RF GPIO hog')


def expected_dtb(before, profile, source=None):
    nodes, props = before
    require(props[TLMM, 'compatible'] == b'qcom,ipq5332-tlmm\0', 'wrong GPIO controller')
    require(props[RADIO, 'compatible'] == b'qcom,qcn6432-wifi\0', 'wrong external radio')
    require(props[RADIO, 'qcom,board_id'] == struct.pack('>I', band_id(source)),
            'unexpected source board ID')
    require(props.get((TLMM, 'status'), b'okay\0') == b'okay\0', 'disabled GPIO controller')
    result = dict(props)
    result[RADIO, 'qcom,board_id'] = struct.pack('>I', band_id(profile))
    expected_nodes = set(nodes)
    # A declared source profile must have the complete, exact RF switch
    # state; a plain parent must not have these hogs. Never erase unrelated
    # GPIO properties or child nodes.
    for index, name in enumerate(HOGS):
        node = TLMM + '/' + name
        actual = {key[1]: value for key, value in props.items() if key[0] == node}
        require(not any(n.startswith(node + '/') for n in nodes), 'RF hog child node')
        if source is None:
            require(node not in nodes and not actual, 'parent already has RF profile')
        else:
            require(node in nodes and actual == hog_properties(source, index),
                    'unexpected source RF hog ' + name)
            expected_nodes.remove(node)
            for key in actual:
                del result[node, key]
        if profile is not None:
            expected_nodes.add(node)
            for key, value in hog_properties(profile, index).items():
                result[node, key] = value
    return expected_nodes, result


def reservations(data):
    _, total, start, _, offset = struct.unpack_from('>5I', data)
    require(40 <= offset < start <= total <= len(data), 'FDT reservation bounds')
    result = []
    while offset + 16 <= start:
        address, size = struct.unpack_from('>QQ', data, offset)
        offset += 16
        if not (address or size):
            return result
        result.append((address, size))
    raise ValueError('missing FDT reservation terminator')


def verify_dtb(before, after, profile, source=None):
    require(properties(after) == expected_dtb(properties(before), profile, source), 'unexpected DT transition')
    require(reservations(before) == reservations(after), 'DT memory reservations changed')


def verify_fit(before, after, profile, source=None):
    helper = runpy.run_path(str(Path(__file__).with_name('build-profile-fit.py')))
    old_nodes, old = properties(before)
    new_nodes, new = properties(after)
    helper['verify_hashes'](old)
    helper['verify_hashes'](new)
    allowed = {('/', 'timestamp'), ('/images/fdt-1', 'data'),
               ('/images/fdt-1/hash-1', 'value'), ('/images/fdt-1/hash-2', 'value')}
    require(new_nodes == old_nodes and new.keys() == old.keys(), 'FIT inventory changed')
    require(all(new[k] == old[k] for k in old.keys() - allowed), 'FIT kernel/metadata changed')
    require(reservations(before) == reservations(after), 'FIT memory reservations changed')
    verify_dtb(old['/images/fdt-1', 'data'], new['/images/fdt-1', 'data'], profile, source)


def command(*args):
    subprocess.run([str(x) for x in args], check=True, stdout=subprocess.DEVNULL)


def build_fit(parent, output, profile, tools, repo, kernel, epoch, source=None):
    require(not output.exists(), 'output exists')
    helper = runpy.run_path(str(Path(__file__).with_name('build-profile-fit.py')))
    _, old = properties(parent.read_bytes())
    helper['verify_hashes'](old)
    require(old['/images/kernel-1', 'compression'] == b'lzma\0', 'kernel compression')
    require(old['/configurations', 'default'] == b'config@mi04.1-c2\0', 'board config')
    original = old['/images/fdt-1', 'data']
    with tempfile.TemporaryDirectory(prefix='.band-fit-', dir=output.parent) as tmp:
        t = Path(tmp)
        dtb = t / 'board.dtb'
        dtb.write_bytes(original)
        expected_dtb(properties(original), profile, source)
        if band_id(source) != band_id(profile):
            # libfdt can match an unaddressed node to a sibling with a
            # unit address. Recompile the unique board-ID property and
            # verify the exact node/property inventory instead.
            dts = subprocess.check_output(['dtc', '-I', 'dtb', '-O', 'dts', str(dtb)], text=True)
            before = f'qcom,board_id = <{band_id(source):#x}>;'
            after = f'qcom,board_id = <{band_id(profile):#x}>;'
            require(dts.count(before) == 1, 'unique stock board ID')
            (t / 'board.dts').write_text(dts.replace(before, after))
            command('dtc', '-I', 'dts', '-O', 'dtb', '-o', dtb, t / 'board.dts')
        for index, name in enumerate(HOGS):
            node = TLMM + '/' + name
            if source is not None:
                command('fdtput', '-r', dtb, node)
            if profile is None:
                continue
            command('fdtput', '-c', dtb, node)
            command('fdtput', dtb, node, 'gpio-hog')
            command('fdtput', '-t', 'i', dtb, node, 'gpios', 49 + index, 0)
            command('fdtput', '-t', 's', dtb, node, 'line-name', name)
            command('fdtput', dtb, node, 'output-high' if index == (PROFILES[profile][0] == 6) else 'output-low')
        verify_dtb(original, dtb.read_bytes(), profile, source)
        command('sh', repo / 'scripts/wave7/verify-boot-mode-dtb.sh', 'nand', dtb, '/usr/bin/dtc')
        (t / 'image.lzma').write_bytes(old['/images/kernel-1', 'data'])
        command('sh', repo / 'scripts/mkits.sh', '-A', 'arm64', '-C', 'lzma',
                '-a', '0x41000000', '-e', '0x41000000', '-c', 'config@mi04.1-c2',
                '-D', 'acer_wave7', '-v', kernel, '-k', t / 'image.lzma',
                '-d', dtb, '-o', t / 'image.its')
        import os
        subprocess.run([str(tools / 'mkimage'), '-f', str(t / 'image.its'), str(t / 'image.fit')],
                       env={**os.environ, 'SOURCE_DATE_EPOCH': str(epoch)}, check=True,
                       stdout=subprocess.DEVNULL)
        candidate = (t / 'image.fit').read_bytes()
        verify_fit(parent.read_bytes(), candidate, profile, source)
        output.write_bytes(candidate)


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--profile', choices=PROFILES, required=True)
    p.add_argument('--source-profile', choices=PROFILES)
    p.add_argument('--parent', type=Path, required=True)
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--host-tree', type=Path, required=True)
    p.add_argument('--kernel', required=True)
    p.add_argument('--epoch', type=int, required=True)
    a = p.parse_args()
    build_fit(a.parent, a.output, a.profile, a.host_tree / 'staging_dir/host/bin',
              Path(__file__).resolve().parents[4], a.kernel, a.epoch, a.source_profile)
    print('BAND_FIT_PASS', a.profile, sha(a.output.read_bytes()))
