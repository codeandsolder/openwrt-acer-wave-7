#!/usr/bin/env python3
"""Resolve stripped module samples using exact, hash-verified full ELF symbols."""
import argparse
from bisect import bisect_right
from collections import Counter, defaultdict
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
                                                functions=len(symbols), size=sections[section][1])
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


def decode_lines(text, offsets):
    """Parse addr2line -a -f -i, keeping all inline frames."""
    result = {}
    current = None
    body = []
    def finish():
        require(current not in result and len(body) >= 2 and len(body)%2==0,
                'invalid DWARF frame inventory')
        result[current] = [dict(function=f, location=l)
                           for f,l in zip(body[::2],body[1::2])]
    for line in text.splitlines():
        if re.fullmatch(r'0x[0-9a-fA-F]+',line):
            if current is not None:
                finish()
            current = int(line,16)
            body = []
        else:
            require(current is not None and line, 'missing DWARF address')
            body.append(line)
    if current is not None:
        finish()
    require(result.keys() == set(offsets), 'DWARF address inventory changed')
    return result


def instruction_report(positions, modules, sections, cross):
    groups = defaultdict(set)
    locations = {}
    for dso, name, ip in positions:
        hits = [(section,ip-int(v['base'],16)) for section,v in sections[dso].items()
                if int(v['base'],16) <= ip < int(v['base'],16)+v['size']]
        require(len(hits)==1, 'sample outside unique ELF section')
        section, offset = hits[0]
        groups[dso,section].add(offset)
        locations[dso,name,ip] = (section,offset)
    frames = {}
    for (dso,section), offsets in sorted(groups.items()):
        text = subprocess.check_output([cross+'addr2line','-a','-f','-i','-j',section,
                                        '-e',str(modules[dso])],
                                       input=''.join(f'{o:#x}\n' for o in sorted(offsets)),
                                       text=True)
        for offset, stack in decode_lines(text,offsets).items():
            frames[dso,section,offset] = stack
    result = []
    for (dso,name,ip), counts in positions.items():
        section, offset = locations[dso,name,ip]
        stack = frames[dso,section,offset]
        result.append(dict(dso=dso,symbol=name,section=section,offset=hex(offset),
                           frames=stack,counts={mode:{str(cpu):n for cpu,n in sorted(by_cpu.items())}
                                               for mode,by_cpu in counts.items()},
                           samples=sum(sum(v.values()) for v in counts.values())))
    return sorted(result,key=lambda r:(-r['samples'],r['dso'],r['section'],int(r['offset'],16)))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('prefix',type=Path)
    parser.add_argument('manifest',type=Path)
    parser.add_argument('state',type=Path,help='attested diagnostic run last-state.txt')
    parser.add_argument('work',type=Path)
    parser.add_argument('--module',type=Path,action='append',required=True)
    parser.add_argument('--stripper',type=Path,required=True)
    parser.add_argument('--cross',required=True)
    parser.add_argument('--source-lines',action='store_true',help='include per-instruction DWARF inline stacks and per-phase CPU counts')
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
    modules={}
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
        modules[dso]=full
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
    positions=defaultdict(lambda:defaultdict(Counter))
    def observe(mode,cpu,ip,key,period):
        dso,name=key
        if dso in resolvers:
            require(period==perf['PERIOD'], 'unexpected sample period')
            positions[dso,name,ip][mode][cpu]+=1
    result=perf['parse'](profile,header,samples,symbols,boot,intervals,count,resolver=resolver,
                         observer=observe if args.source_lines else None)
    if args.source_lines:
        instructions=instruction_report(positions,modules,{k:v['sections'] for k,v in evidence.items()},args.cross)
        # Exact agreement with the primary function aggregation for every
        # CPU and phase; no independent timestamp or filtering logic.
        counts=Counter()
        for row in instructions:
            for mode,cpus in row['counts'].items():
                for cpu,n in cpus.items():
                    counts[mode,cpu,row['dso'],row['symbol']]+=n
        expected=Counter()
        for mode,phase in result['phases'].items():
            for cpu,entry in phase['cpus'].items():
                for f in entry['functions']:
                    if f['dso'] in resolvers:
                        expected[mode,cpu,f['dso'],f['symbol']]=f['sampled_cycles']//perf['PERIOD']
        require(counts==expected,'instruction and function sample counts differ')
        result['instructions']=instructions
        result['instruction_note']='Sampled instruction pointers; PMU skid means this is not a measured per-instruction latency.'
    result['image_sha256']=manifest['image_sha256']
    result['capture_sha256']={path(suffix).name:seal[path(suffix).name] for suffix in needed}
    result['unrefined_modules_note']='Other DSOs retain kallsyms attribution, not ELF-range certification'
    result['module_elf_evidence']=evidence
    result['module_attribution']=remapped
    print(json.dumps(result,indent=2,allow_nan=False))


if __name__=='__main__':
    main()
