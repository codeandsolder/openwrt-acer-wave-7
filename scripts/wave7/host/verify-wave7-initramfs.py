#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Compare the actual linked ARM64 initramfs with the attested NAND root."""
import hashlib
import lzma
import os
from pathlib import Path
import stat
import struct
import subprocess
import sys
import tempfile


def require(ok, message):
    if not ok:
        raise ValueError(message)


def command(*args):
    return subprocess.check_output(args, text=True)


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').digest()


def linked_archive(binary, debug, scratch):
    """Use exact Kbuild symbol boundaries, never scan a production image."""
    symbols = {}
    wanted = {'_text', '__initramfs_start', '__initramfs_size'}
    for line in command('llvm-nm', '--defined-only', '--format=posix', str(debug)).splitlines():
        name, _, address, *_ = line.split()
        if name in wanted:
            require(name not in symbols, f'duplicate ELF symbol {name}')
            symbols[name] = int(address, 16)
    require(symbols.keys() == wanted, 'missing Kbuild initramfs symbols')
    # IPQ53xx Kernel/CopyImage retains the linked allocatable .notes.
    # Use its exact strip options. Verify the
    # whole independent ELF, not merely a coincidental archive occurrence.
    with tempfile.TemporaryDirectory(prefix='linked-ram-', dir=scratch) as work:
        flat = Path(work) / 'flat'
        subprocess.run(['llvm-objcopy', '-O', 'binary', '-R', '.reginfo',
                        '-R', '.note', '-R', '.comment',
                        '-R', '.mdebug', '-R', '.note.gnu.build-id', '-S',
                        str(debug), str(flat)], check=True)
        require(digest(flat) == digest(binary), 'linked ELF does not match RAM kernel binary')
    raw = binary.read_bytes()
    require(raw[56:60] == b'ARM\x64', 'not an ARM64 Image')
    start = symbols['__initramfs_start'] - symbols['_text']
    size_at = symbols['__initramfs_size'] - symbols['_text']
    require(0 <= start < size_at <= len(raw)-8 and start % 4 == 0
            and size_at % 8 == 0, 'invalid linked archive boundaries')
    size, = struct.unpack_from('<Q', raw, size_at)
    end = start + size
    require(size > 0 and ((end+7) & ~7) == size_at
            and not any(raw[end:size_at]), 'invalid linked initramfs size')
    return raw[start:end]


def decompress(blob):
    # The supported Wave7 build uses the kernel's LZMA-alone compressor.
    limit = 256 * 1024 * 1024
    decoder = lzma.LZMADecompressor(format=lzma.FORMAT_ALONE, memlimit=limit)
    data = decoder.decompress(blob, max_length=limit+1)
    require(len(data) <= limit and decoder.eof and not decoder.unused_data,
            'invalid or oversized linked LZMA archive')
    return data


def inventory(data):
    """Read kernel newc records without creating special nodes or following links."""
    entries, groups = {}, {}
    at = 0

    def aligned(end):
        next_at = (end+3) & ~3
        require(next_at <= len(data) and not any(data[end:next_at]),
                'invalid newc alignment')
        return next_at

    while True:
        require(at+110 <= len(data) and data[at:at+6] == b'070701',
                'invalid newc header or missing trailer')
        fields = [int(data[at+6+i*8:at+14+i*8], 16) for i in range(13)]
        ino, mode, uid, gid, nlink, _, size, devmaj, devmin, rmaj, rmin, namesize, check = fields
        end = at+110+namesize
        require(namesize > 1 and end <= len(data) and data[end-1] == 0,
                'invalid newc name')
        name = os.fsdecode(data[at+110:end-1])
        at = aligned(end)
        require(at+size <= len(data) and check == 0, 'invalid newc data')
        payload = data[at:at+size]
        at = aligned(at+size)
        if name == 'TRAILER!!!':
            require(size == 0 and not any(data[at:]), 'extra archive after newc trailer')
            break
        require(name not in entries and '\x00' not in name
                and all(part not in ('', '.', '..') for part in name.split('/')),
                f'invalid or duplicate newc path {name!r}')
        parent, _, _ = name.rpartition('/')
        require(not parent or (parent in entries and stat.S_ISDIR(entries[parent][0])),
                f'newc parent not yet a directory: {name}')
        require(uid == gid == 0 and nlink > 0, f'unexpected ownership: {name}')
        kind = stat.S_IFMT(mode)
        require(kind in (stat.S_IFDIR, stat.S_IFREG, stat.S_IFLNK, stat.S_IFCHR),
                f'unexpected newc inode type: {name}')
        if kind == stat.S_IFLNK:
            # gen_init_cpio stores the terminating NUL for symlinks.
            require(payload.endswith(b'\0') and b'\0' not in payload[:-1],
                    f'invalid newc symlink: {name}')
            payload = payload[:-1]
        elif kind != stat.S_IFREG:
            require(size == 0, f'unexpected newc payload: {name}')
        if kind == stat.S_IFREG and nlink > 1:
            groups.setdefault((devmaj, devmin, ino), []).append((name, nlink))
        entries[name] = (mode, payload, rmaj, rmin)
    for members in groups.values():
        require(all(count == len(members) for _, count in members),
                'incomplete newc hardlink group')
        require(len({entries[name][0] for name, _ in members}) == 1,
                'inconsistent newc hardlink mode')
        contents = [entries[name][1] for name, _ in members if entries[name][1]]
        require(len(contents) <= 1, 'multiple newc hardlink payloads')
        for name, _ in members:
            mode, _, rmaj, rmin = entries[name]
            entries[name] = (mode, contents[0] if contents else b'', rmaj, rmin)
    return entries


def compare_root(entries, root, extra_files, init):
    # The only legal differences are the generic kernel-generated init
    # entry and the explicit device-node manifest; NAND console was omitted
    # by the non-root SquashFS extractor after verifying its presence.
    extras = {'init': (stat.S_IFREG | 0o755, init.read_bytes(), 0, 0)}
    for line in extra_files.read_text().splitlines():
        fields = line.split()
        kind, name, mode, uid, gid, *device = fields
        require(uid == gid == '0' and name.startswith('/dev/')
                and name[1:] not in extras, 'invalid initramfs extra file declaration')
        if kind == 'nod':
            require(len(device) == 3 and device[0] == 'c', 'unexpected initramfs device')
            extras[name[1:]] = (stat.S_IFCHR | int(mode, 8), b'', int(device[1]), int(device[2]))
        else:
            require(kind == 'dir' and not device, 'unexpected initramfs extra file type')
            extras[name[1:]] = (stat.S_IFDIR | int(mode, 8), b'', 0, 0)
    for name, expected in extras.items():
        require(entries.get(name) == expected, f'RAM-specific file differs: {name}')
    files = {}
    for directory, dirs, names in os.walk(root, followlinks=False):
        for name in dirs + names:
            path = Path(directory) / name
            files[str(path.relative_to(root))] = path
    require(not files.keys() & extras.keys(), 'unexpected RAM-specific file in NAND root')
    missing = files.keys() - entries.keys()
    unexpected = entries.keys() - files.keys() - extras.keys()
    require(not missing and not unexpected,
            f'RAM/NAND file inventory differs: missing={sorted(missing)} extra={sorted(unexpected)}')
    for name, path in files.items():
        mode, payload, _, _ = entries[name]
        require(path.lstat().st_mode == mode, f'RAM/NAND inode mode differs: {name}')
        if stat.S_ISREG(mode):
            require(path.read_bytes() == payload, f'RAM/NAND file bytes differ: {name}')
        elif stat.S_ISLNK(mode):
            require(os.fsencode(os.readlink(path)) == payload, f'RAM/NAND link differs: {name}')
        else:
            require(stat.S_ISDIR(mode), f'unexpected NAND inode: {name}')
    print(f'Wave7 RAM/NAND roots match: {len(files)} shared entries, {len(extras)} RAM-specific entries')


def main():
    require(len(sys.argv) == 7, 'usage: RAM_BINARY RAM_DEBUG NAND_ROOT EXTRA_FILES INIT SCRATCH')
    binary, debug, root, extras, init, scratch = map(Path, sys.argv[1:])
    blob = linked_archive(binary, debug, scratch)
    compare_root(inventory(decompress(blob)), root, extras, init)
    print(f'Linked initramfs compressed SHA256: {hashlib.sha256(blob).hexdigest()}')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, lzma.LZMAError, subprocess.CalledProcessError) as error:
        sys.exit(f'Wave7 initramfs: {error}')
