#!/usr/bin/env python3
"""Parse lab-only per-ring hardware flow-id histograms, without inventing routes."""
import re

RINGS = 4
SELECTORS = 4
NIBBLES = 8
BINS = 16
U32 = (1 << 32) - 1
PREFIX = "LAB_REO_HASH "


def require(ok, message):
    if not ok:
        raise ValueError(message)


def parse(lines):
    require(lines and lines[0] == "version=1 rings=4 selectors=4 nibbles=8 bins=16",
            "lab REO hash schema")
    scalars, selectors, bins = {}, {}, {}
    for line in lines[1:]:
        if m := re.fullmatch(r"ring (\d+) seen (\d+) valid (\d+) zero (\d+)", line):
            ring, *values = map(int, m.groups())
            require(0 <= ring < RINGS and ring not in scalars, "duplicate/unknown ring")
            require(all(0 <= v <= U32 for v in values), "ring counter range")
            scalars[ring] = values
        elif m := re.fullmatch(r"selector (\d+) (\d+) (\d+)", line):
            ring, sel, value = map(int, m.groups())
            require(0 <= ring < RINGS and 0 <= sel < SELECTORS and
                    (ring, sel) not in selectors and value <= U32, "selector counter")
            selectors[ring, sel] = value
        elif m := re.fullmatch(r"bins (\d+) (\d+) (\d+)((?: \d+){16})", line):
            ring, sel, nibble = map(int, m.groups()[:3])
            values = list(map(int, m[4].split()))
            key = ring, sel, nibble
            require(0 <= ring < RINGS and 0 <= sel < SELECTORS and 0 <= nibble < NIBBLES and
                    key not in bins and all(v <= U32 for v in values), "hash bin counter")
            bins[key] = values
        else:
            raise ValueError("unrecognized lab REO hash counter")
    require(len(scalars) == RINGS and len(selectors) == RINGS*SELECTORS and
            len(bins) == RINGS*SELECTORS*NIBBLES, "incomplete lab REO hash capture")
    return dict(scalars=scalars, selectors=selectors, bins=bins)


def sections(snapshot):
    return {name[len(PREFIX):]: parse(lines) for name, lines in snapshot.items()
            if name.startswith(PREFIX)}


def delta(a, b):
    """Snapshot reads are individual u32 counters, not a simultaneous sample.

    Report residuals rather than correcting bins to force conservation.
    """
    require(a.keys() == b.keys(), "lab REO hash radio inventory changed")
    result = {}
    for radio, before in a.items():
        after = b[radio]
        rings = {}
        # 32-bit modular delta within one guarded boot and bounded load phase.
        diff = lambda old, new: (new-old) & U32
        for ring in range(RINGS):
            seen, valid, zero = [diff(x,y) for x,y in
                                 zip(before["scalars"][ring], after["scalars"][ring])]
            sels = [diff(before["selectors"][ring,s],after["selectors"][ring,s])
                    for s in range(SELECTORS)]
            hist = [[
                [diff(x,y) for x,y in zip(before["bins"][ring,s,n],after["bins"][ring,s,n])]
                for n in range(NIBBLES)] for s in range(SELECTORS)]
            rings[ring] = dict(seen=seen, valid=valid, zero=zero, selectors=sels,
                               valid_fraction=valid/seen if seen else None,
                               selector_residual=valid-sum(sels),
                               bin_residuals=[[sum(h)-sels[s] for h in hs] for s,hs in enumerate(hist)],
                               bins=hist)
        # Selector 2 chooses flow_id_toeplitz. Other selectors' histograms
        # describe the flow-id field, not the actual selected routing hash.
        samples = sum(r["selectors"][2] for r in rings.values())
        match = [sum(sum(r["bins"][2][n][v] for v in range(BINS) if v % RINGS == ring)
                     for ring,r in rings.items()) for n in range(NIBBLES)]
        totals = [sum(sum(r["bins"][2][n]) for r in rings.values()) for n in range(NIBBLES)]
        result[radio] = dict(rings=rings, selector2_samples=samples,
                             repeated_map_agreement_by_nibble=[m/t if t else None for m,t in zip(match,totals)])
    return result
