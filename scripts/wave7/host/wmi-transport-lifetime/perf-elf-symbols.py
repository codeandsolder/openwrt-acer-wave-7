#!/usr/bin/env python3
"""Resolve stripped module samples using exact, hash-verified full ELF symbols."""
import argparse
from bisect import bisect_right
from collections import defaultdict
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess

perf = runpy.run_path(str(Path(__file__).with_name('perf-hotspots.py')))
require = perf['require']
SECTION = re.compile(r'^\s*\[\s*(\d+)\]\s+(\S+)\s+\S+\s+[0-9a-f]+\s+[0-9a-f]+\s+([0-9a-f]+)\s+\S+\s+(\S+)\s+\d+\s+\d+\s+\d+\s*$')
FUNC = re.compile(r'^\s*\d+:\s+([0-9a-f]+)\s+(\d+)\s+FUNC\s+\S+\s+\S+\s+(\d+)\s+(\S+)\s*$')


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def elf_symbols(section_text, symbol_text):
    sections = {}
    for line in section_text.splitlines():
        if m := SECTION.fullmatch(line):
            idx, name, size, flags = m.groups()
            if 'A' in flags and 'X' in flags:
                sections[int(idx)] = (name, int(size,16))
    functions = defaultdict(set)
    for line in symbol_text.splitlines():
        if m := FUNC.fullmatch(line):
            offset, size, index, name = m.groups()
            index, offset, size = int(index), int(offset,16), int(size)
            if index not in sections or not size:
                continue
            require(offset+size <= sections[index][1], 'function outside ELF section')
            functions[index].add((offset,offset+size,name))
    require(functions, 'no executable function symbols')
    return sections, functions


def relocate(section_text, symbol_text, boot_symbols, dso):
    sections, functions = elf_symbols(section_text, symbol_text)
    actual = defaultdict(set)
    for line in boot_symbols.splitlines():
        if (m := perf['SYMBOL'].fullmatch(line)) and m[3] == dso and int(m[1],16):
            actual[m[2]].add(int(m[1],16))
    # Do not use a duplicate name to infer the section base.
    locations = defaultdict(set)
    for section, symbols in functions.items():
        for start,end,name in symbols:
            locations[name].add((section,start))
    anchors = defaultdict(list)
    for name, pos in locations.items():
        if len(pos)==1 and len(actual[name])==1:
            section, offset = next(iter(pos))
            anchors[section].append(next(iter(actual[name]))-offset)
    mapped = []
    evidence = {}
    for section, symbols in functions.items():
        bases = anchors[section]
        # An unanchored executable section cannot be located reliably.
        if len(bases)<2:
            continue
        require(len(set(bases))==1, f'inconsistent section relocation: {dso}/{sections[section][0]}')
        base = bases[0]
        require(base>0, 'invalid module relocation')
        evidence[sections[section][0]] = dict(base=hex(base), anchors=len(bases),
                                                functions=len(symbols))
        for start,end,name in symbols:
            mapped.append((base+start,base+end,name))
    require(mapped, f'no relocated executable functions: {dso}')
    # Aliases with identical extents are reported as such, never silently
    # chosen. Disjoint/overlapping ranges are kept for exact IP resolution.
    by_extent = defaultdict(set)
    for start,end,name in mapped:
        by_extent[start,end].add(name)
    ranges = sorted((start,end,'|'.join(sorted(names))) for (start,end),names in by_extent.items())
    starts = [r[0] for r in ranges]
    prefix_end = []
    for _,end,_ in ranges:
        prefix_end.append(max(prefix_end[-1] if prefix_end else 0,end))
    def resolve(ip):
        matches=[]
        i=bisect_right(starts,ip)-1
        while i>=0 and prefix_end[i]>ip:
            start,end,name=ranges[i]
            if start<=ip<end:
                matches.append(name)
            i-=1
        return matches[0] if len(matches)==1 else None
    return resolve,evidence


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('prefix',type=Path)
    parser.add_argument('manifest',type=Path)
    parser.add_argument('state',type=Path,help='attested diagnostic run last-state.txt')
    parser.add_argument('work',type=Path)
    parser.add_argument('--module',type=Path,action='append',required=True)
    parser.add_argument('--stripper',type=Path,required=True)
    parser.add_argument('--cross',required=True)
    args=parser.parse_args()
    args.work.mkdir(parents=True,exist_ok=False)
    manifest=json.loads(args.manifest.read_text())
    state=dict(line.split('=',1) for line in args.state.read_text().splitlines())
    require(state['rev']==manifest['revision'] and state['builder']==manifest['builder_commit'] and
            state['kernel']==manifest['kernel'], 'diagnostic image identity mismatch')
    boot=state['boot']
    def path(suffix):
        return Path(f'{args.prefix}.{suffix}')
    load=runpy.run_path(str(Path(__file__).with_name('load-ap-delta.py')))
    seal={}
    for line in (args.prefix.parent/'SHA256SUMS').read_text().splitlines():
        m=re.fullmatch(r'([0-9a-f]{64})  (.+)',line)
        require(m and m[2] not in seal,'invalid capture seal')
        seal[m[2]]=m[1]
    needed=['kallsyms','perf.samples','perf.data','perf.header','ap-perf-profile.txt']
    intervals={}
    for mode in load['MODES']:
        needed.extend(f'load-{mode}-ap-{side}.txt' for side in ('before','after'))
    for suffix in needed:
        p=path(suffix)
        require(seal.get(p.name)==digest(p), f'unsealed capture artifact: {p.name}')
    for mode in load['MODES']:
        phase=load['compare'](path(f'load-{mode}-ap-before.txt').read_text(),
                              path(f'load-{mode}-ap-after.txt').read_text())['radio']
        require(phase['boot']==boot,'load phase boot mismatch')
        intervals[mode]=(phase['start_s'],phase['end_s'])
    symbols=path('kallsyms').read_text()
    samples=path('perf.samples').read_text()
    count=perf['raw_sample_count'](path('perf.data'),path('kallsyms'))
    perf['verify_event_samples'](path('perf.data'),path('kallsyms'),samples)
    resolvers={}
    evidence={}
    for full in args.module:
        filename=full.name
        dso='['+filename.removesuffix('.ko').replace('-','_')+']'
        require(dso not in resolvers and filename in manifest['module_sha256'], 'duplicate or unpinned module')
        stripped=args.work/filename
        shutil.copyfile(full,stripped)
        subprocess.run([str(args.stripper.resolve()),str(stripped.resolve())],
                       env=os.environ|{'CROSS':args.cross,'NO_RENAME':'1'},check=True)
        require(digest(stripped)==manifest['module_sha256'][filename],
                f'full ELF does not reproduce deployed module: {filename}')
        resolve,sections=relocate(subprocess.check_output(['readelf','-W','-S',str(full)],text=True),
                                  subprocess.check_output(['readelf','-W','-s',str(full)],text=True),
                                  symbols,dso)
        resolvers[dso]=resolve
        evidence[dso]=dict(full_sha256=digest(full),stripped_sha256=digest(stripped),sections=sections)
    remapped=defaultdict(lambda:defaultdict(int))
    def resolver(ip,name,dso):
        if dso not in resolvers:
            return dso,name
        exact=resolvers[dso](ip)
        if exact is None:
            remapped[dso]['unresolved']+=1
            return perf['UNRESOLVED'],'outside_unique_elf_function'
        remapped[dso]['verified' if exact==name else 'corrected']+=1
        return dso,exact
    profile=Path(f'{args.prefix}.ap-perf-profile.txt').read_text()
    header=Path(f'{args.prefix}.perf.header').read_text()
    result=perf['parse'](profile,header,samples,symbols,boot,intervals,count,resolver=resolver)
    result['image_sha256']=manifest['image_sha256']
    result['capture_sha256']={path(suffix).name:seal[path(suffix).name] for suffix in needed}
    result['unrefined_modules_note']='Other DSOs retain kallsyms attribution, not ELF-range certification'
    result['module_elf_evidence']=evidence
    result['module_attribution']=remapped
    print(json.dumps(result,indent=2,allow_nan=False))


if __name__=='__main__':
    main()
