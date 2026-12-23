#!/usr/bin/env python3
"""Case generator and independent expected values for the Lean oracle.

    python3 -B tools/lean_oracle.py --inputs  FILE   # one case per line
    python3 -B tools/lean_oracle.py --expected FILE  # same lines, ` => result`
    python3 -B tools/lean_oracle.py --counts         # case counts per kind

`check.py` pipes the inputs through proofs/OracleDriver.lean (which runs the
proved Lean definitions) and requires the output to equal --expected byte for
byte. The Odin oracle test then compares production decisions with the Lean
output. Expected values here use Python big integers and Fractions, a third
algorithm. Standard library only; deterministic.
"""

import math
import random
import struct
import sys
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import oracle_vectors as ov  # noqa: E402

M96 = 2**96 - 1


def fl(b: bool) -> str:
    return "1" if b else "0"


# ------------------------------------------------------------------- cases
def title_inputs():
    out = []
    base = [(9995, 3, 0), (999, 3, 0), (1259, 3, 1), (1, 3, 1), (125, 2, 1), (4, 1, 1), (12, 1, 0), (5, 1, 0), (15, 1, 0),
            (25, 1, 0), (35, 1, 0), (0, 0, 0), (0, 5, 1), (7, 0, 1), (M96, 0, 0), (M96, 28, 0), (M96, 1, 1), (1, 28, 0), (1, 28, 1)]
    out.extend(base)
    for s in range(1, 29):
        for k in range(0, 4):
            mid = 5 * 10 ** (s - 1) + k * 10**s
            if mid <= M96:
                out.append((mid, s, 0))
                out.append((mid, s, 1))
                out.append((mid - 1, s, 0))
                out.append((mid + 1, s, 0))
        out.append((M96, s, 0))
    return out


def count_inputs():
    return ov.countdown_inputs()


def until_inputs():
    out = []
    deltas = [-86401, -2, -1, 0, 1, 2, 59, 60, 61, 3599, 3600, 3601, 86399, 86400, 86401, 172800, 604800, 2**31, 2**40]
    nanos = [(0, 0), (0, 1), (1, 0), (999999999, 0), (0, 999999999), (500000000, 500000000), (499999999, 500000000),
             (500000000, 499999999), (999999999, 999999999)]
    for ns in (0, 100, -5, 1_700_000_000, -2**40):
        for d in deltas:
            for rn, nn in nanos:
                out.append((ns + d, rn, ns, nn))
    return out


def frac_inputs():
    out = [(0,) + t for t in ov.fraction_inputs()]
    out += [
        (0, M96, 28, M96, 0), (0, 1, 28, M96, 0), (0, M96, 0, M96, 28), (0, M96 - 1, 0, M96, 0), (0, 1, 0, M96, 0),
        (0, M96, 28, 1, 28), (0, 1, 28, 1, 0), (0, 1, 0, 1, 28), (0, M96, 28, M96, 28), (0, M96 - 1, 28, M96, 28),
        (0, 1, 28, M96, 28), (0, 3, 0, 9, 0), (0, 1, 0, 3, 0), (0, 2, 0, 3, 0), (0, 0, 0, 5, 0), (0, 5, 0, 0, 0),
        # Exact binary64 ties: (2^53+1)/2^54 rounds down to even, (2^53+3)/2^54 up to even.
        (0, 9007199254740993, 0, 18014398509481984, 0), (0, 9007199254740995, 0, 18014398509481984, 0),
        (1, 5, 0, 10, 0), (1, 0, 0, 10, 0), (1, M96, 28, M96, 0), (1, 1, 0, 0, 0), (0, 1, 0, 0, 28),
    ]
    # Dedup, keep order.
    seen, res = set(), []
    for t in out:
        if t not in seen:
            seen.add(t)
            res.append(t)
    return res


def bar_inputs():
    xs = list(ov.bar_inputs())  # bits() below keys every case by its exact pattern
    for edge in (15.0, 35.0, 65.0):
        xs += [math.nextafter(edge, 0.0), edge, math.nextafter(edge, 1e9)]
    xs += [0.0, 5e-324, 1.7976931348623157e308, 100.0, 50.0]
    # Non-finite values: +Inf, -Inf, quiet/signalling/negative NaN (class 0).
    xs += [math.inf, -math.inf]
    xs += [struct.unpack("<d", struct.pack("<Q", b))[0]
           for b in (0x7FF8000000000000, 0x7FF0000000000001, 0xFFF8000000000000, 0x7FFFFFFFFFFFFFFF)]
    seen, res = set(), []
    for x in xs:
        b = ov.bits(x)
        if b not in seen:
            seen.add(b)
            res.append(b)
    return res


def reduce_inputs():
    blocks = [
        [(1, 2, 3, 0), (4, 5, 6, 0), (7, 8, 9, 0), (1, 1, 1, 0)],  # alpha sum 0
        [(200, 0, 0, 1), (0, 0, 0, 0), (0, 0, 0, 0), (0, 0, 0, 0)],  # sum 1
        [(200, 0, 0, 2), (0, 0, 0, 0), (0, 0, 0, 0), (0, 0, 0, 0)],  # sum 2
        [(200, 0, 0, 1), (0, 100, 0, 1), (0, 0, 0, 0), (0, 0, 0, 0)],  # sum 2 mixed
        [(255, 255, 255, 255)] * 4,  # sum 1020
        [(10, 20, 30, 255), (200, 100, 50, 255), (0, 0, 0, 255), (255, 255, 255, 255)],
        [(255, 0, 0, 255), (0, 0, 0, 0), (0, 255, 0, 128), (10, 20, 30, 1)],  # mixed transparent
        [(255, 255, 255, 0), (0, 0, 0, 255), (0, 0, 0, 0), (255, 255, 255, 0)],
        [(255, 255, 255, 1), (255, 255, 255, 1), (255, 255, 255, 1), (255, 255, 255, 0)],  # sum 3
        [(1, 1, 1, 3), (0, 0, 0, 0), (0, 0, 0, 0), (0, 0, 0, 0)],  # A = 1 from sum 3? (3+2)/4 = 1
    ]
    rng = random.Random(20261216)
    for _ in range(300):
        blk = []
        for _ in range(4):
            a = rng.choice([0, 0, 1, 2, 127, 128, 254, 255, rng.randrange(256)])
            blk.append((rng.randrange(256), rng.randrange(256), rng.randrange(256), a))
        blocks.append(blk)
    return blocks


def pie_inputs():
    out = []
    for n in range(4096):
        out.append((n, (n * 7 + 3) % 12))
    # Chart indices 10 and 11 are the hardware bits 12 and 13.
    for n in (0, 1, 2, 512, 513, 1023, 3, 341, 1024, 2048, 1025, 3072, 4095, 2049):
        for i in range(12):
            out.append((n, i))
    seen, res = set(), []
    for t in out:
        if t not in seen:
            seen.add(t)
            res.append(t)
    return res


# ---------------------------------------------------------------- expected
def bar_class(x):
    """Class of the Odin `bar_color`: every non-finite value is class 0."""
    if math.isnan(x) or math.isinf(x):
        return 0
    return rgb_class(ov.bar_expected(x))


def rgb_class(rgb):
    return {(239, 68, 68): 0, (234, 179, 8): 1, (132, 204, 22): 2, (34, 197, 94): 3}[tuple(rgb)]


def cases():
    """Yields (input line, expected result string)."""
    for m, s, neg in title_inputs():
        q = round(Fraction(m, 10**s))  # half to even
        yield f"title {m} {s} {neg}", f"{q} {fl(bool(neg) and q != 0)}"
    for m, s, neg in title_inputs():
        q = m * 100 // 10**s
        yield f"cents {m} {s} {neg}", f"{q} {fl(bool(neg) and q != 0)}"
    for secs in count_inputs():
        k, a, b = ov.countdown(secs)
        yield f"count {secs}", f"{k} {a} {b}"
    for rs, rn, ns, nn in until_inputs():
        tot = (rs - ns) * 10**9 + rn - nn
        yield f"until {rs} {rn} {ns} {nn}", str(0 if tot <= 0 else tot // 10**9)
    for neg, sm, ss, bm, bs in frac_inputs():
        spend, budget = Fraction(sm, 10**ss), Fraction(bm, 10**bs)
        if bm == 0:
            r = "absent"
        elif neg or sm == 0:
            r = "zero"
        elif spend >= budget:
            r = "one"
        else:
            n, d = sm * 10**bs, bm * 10**ss
            assert 0 < n < d and Fraction(n, d) == spend / budget
            r = f"ratio {n} {d}"
        yield f"frac {neg} {sm} {ss} {bm} {bs}", r
    for b in bar_inputs():
        x = struct.unpack("<d", struct.pack("<Q", b))[0]
        yield f"bar {b}", str(bar_class(x))
    for blk in reduce_inputs():
        flat = [v for px in blk for v in px]
        s = sum(px[3] for px in blk)
        a = (s + 2) // 4
        if a == 0:
            res = "0 0 0 0"
        else:
            ch = [(sum(px[c] * px[3] for px in blk) + s // 2) // s for c in range(3)]
            res = f"{ch[0]} {ch[1]} {ch[2]} {a}"
        yield "reduce " + " ".join(map(str, flat)), res
    for n in range(4096):
        cnt = bin(n).count("1")
        yield f"norm {n}", str(n if cnt > 0 else 1)
    for n, i in pie_inputs():
        cnt = bin(n).count("1")
        mem = (n >> i) & 1
        enabled = not (mem and cnt <= 1)
        nxt = (n ^ (1 << i)) if enabled else n
        yield f"pie {n} {i}", f"{fl(enabled)} {nxt}"


def frac_bits():
    """(input line, 0x bits) of the binary64 for every non-absent frac case."""
    for neg, sm, ss, bm, bs in frac_inputs():
        if bm == 0:
            continue
        spend, budget = Fraction(sm, 10**ss), Fraction(bm, 10**bs)
        if neg or sm == 0:
            b = 0
        elif spend >= budget:
            b = ov.bits(1.0)
        else:
            b = ov.bits(float(spend / budget))  # correctly rounded, half to even
        yield f"frac {neg} {sm} {ss} {bm} {bs}", f"0x{b:016X}"


def main() -> int:
    if "--frac-bits" in sys.argv:
        path = Path(sys.argv[sys.argv.index("--frac-bits") + 1])
        path.write_text("".join(f"{line} => {b}\n" for line, b in frac_bits()), encoding="utf-8")
        return 0
    if "--counts" in sys.argv:
        kinds = {}
        for line, _ in cases():
            k = line.split()[0]
            kinds[k] = kinds.get(k, 0) + 1
        print(" ".join(f"{k}={v}" for k, v in sorted(kinds.items())))
        return 0
    if "--inputs" in sys.argv:
        path = Path(sys.argv[sys.argv.index("--inputs") + 1])
        path.write_text("".join(line + "\n" for line, _ in cases()), encoding="utf-8")
        return 0
    if "--expected" in sys.argv:
        path = Path(sys.argv[sys.argv.index("--expected") + 1])
        path.write_text("".join(f"{line} => {res}\n" for line, res in cases()), encoding="utf-8")
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
