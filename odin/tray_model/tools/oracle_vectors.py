#!/usr/bin/env python3
"""Independent oracle vectors for odin/tray_model.

    python3 -B odin/tray_model/tools/oracle_vectors.py --write   # rewrite oracle_vectors_test.odin
    python3 -B odin/tray_model/tools/oracle_vectors.py --check   # exit 1 on drift

Standard library only. The expected values are computed with Python big
integers and `fractions.Fraction`, i.e. by a different algorithm than the
Odin code (which uses a fixed-width long division and shifts). They state the
same contracts as proofs/TrayModel.lean:

  * countdown parts are the floors of the remaining seconds (Lean: hours_floor,
    days_floor, minutes_range);
  * the Budget fraction is the exact rational spend/budget rounded once to the
    nearest even binary64, 1 when spend >= budget, 0 for nonpositive spend,
    absent without a positive budget;
  * the percent label is f * 100 in binary64 rounded half away from zero and
    saturated to i64;
  * bar color classes use inclusive upper thresholds 15, 35, 65 (Lean:
    barClass_boundaries).

The generated `oracle_vectors_test.odin` compiles only into `odin test`, so no
oracle data enters runtime code. Vectors are deterministic (fixed seed).
"""

import math
import random
import struct
import sys
from fractions import Fraction
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "oracle_vectors_test.odin"
I64_MAX = 2**63 - 1
I64_MIN = -(2**63)


def bits(x: float) -> int:
    return struct.unpack("<Q", struct.pack("<d", x))[0]


def canonical(mag: int, scale: int):
    while scale > 0 and mag % 10 == 0:
        mag //= 10
        scale -= 1
    return mag, scale


# ---------------------------------------------------------------- countdown
def countdown(s: int):
    if s <= 0:
        return 0, 0, 0
    if s < 60:
        return 1, 0, 0
    if s < 3600:
        return 2, s // 60, 0
    if s < 86400:
        return 3, s // 3600, (s % 3600) // 60
    return 4, s // 86400, (s % 86400) // 3600


def countdown_inputs():
    pts = {-(2**70), -86400, -1, 0, 1, 2, 59, 60, 61, 119, 120, 3599, 3600, 3601, 3659, 3660, 86399, 86400, 86401,
           90000, 90061, 172799, 172800, 2**31, 2**32, 2**40, 2**63 - 1, 2**63, 2**64 - 1}
    for k in range(1, 40):
        for base in (60 * k, 3600 * k, 86400 * k):
            pts.update({base - 1, base, base + 1})
    return sorted(pts)


# ---------------------------------------------------------------- fractions
def fraction_expected(sm, ss, bm, bs):
    """(present, bits) of spend/budget as the correctly rounded binary64."""
    if bm == 0:
        return False, 0
    if sm == 0:
        return True, bits(0.0)
    spend = Fraction(sm, 10**ss)
    budget = Fraction(bm, 10**bs)
    if spend >= budget:
        return True, bits(1.0)
    return True, bits(float(spend / budget))  # float(Fraction) rounds half-even


def fraction_inputs():
    rng = random.Random(20261215)
    out = []
    fixed = [
        (25, 1, 10, 0), (1, 0, 3, 0), (1, 0, 0, 0), (0, 0, 5, 0), (5, 0, 5, 0), (6, 0, 5, 0), (1, 2, 1, 0),
        (1, 18, 1, 0), (1, 0, 7, 0), (2, 0, 3, 0), (999999999999999999, 18, 1, 0), (1, 18, 3, 0),
        (12345, 2, 99999, 2), (1, 0, 1000000000000000000, 0), (1, 0, 10**19, 0), (3, 0, 10**19, 0),
        (1, 1, 7, 18), (7, 18, 1, 1), (10**20 - 1, 0, 10**20, 0),
    ]
    out.extend(fixed)
    for _ in range(200):
        sm = rng.randrange(0, 10**rng.randrange(1, 21))
        bm = rng.randrange(1, 10**rng.randrange(1, 21))
        ss, bs = rng.randrange(0, 19), rng.randrange(0, 19)
        out.append((sm, ss, bm, bs))
    res = []
    for sm, ss, bm, bs in out:
        sm, ss = canonical(sm, ss)
        bm, bs = canonical(bm, bs)
        res.append((sm, ss, bm, bs))
    return res


# ------------------------------------------------------------------ percent
def percent_expected(x: float) -> int:
    if math.isnan(x):
        return 0
    y = x * 100.0  # binary64 multiplication, overflow to inf like Odin
    if math.isinf(y) or abs(y) >= 2.0**63:
        return I64_MAX if y > 0 else I64_MIN
    fr = Fraction(y)
    mag = math.floor(abs(fr) + Fraction(1, 2))  # ties away from zero
    v = mag if fr >= 0 else -mag
    return max(I64_MIN, min(I64_MAX, v))


def percent_inputs():
    xs = [0.0, 0.004, 0.005, 0.0049999999999999, 0.005000000000000001, 0.01, 0.125, 0.145, 0.155, 0.25, 0.3333333333333333,
          0.5, 0.995, 0.9949999999999999, 1.0, 1.005, 12.0, 1e30, -1e30, 1.7976931348623157e308, -1.7976931348623157e308,
          9.223372036854776e16, 9.223372036854775e16, 5e-324, -0.0, -0.005, -0.5, -1.0]
    rng = random.Random(7)
    xs += [rng.random() for _ in range(100)]
    return xs


# --------------------------------------------------------------------- bars
def bar_expected(p: float):
    v = min(max(p, 0.0), 100.0)
    if v <= 15:
        return (239, 68, 68)
    if v <= 35:
        return (234, 179, 8)
    if v <= 65:
        return (132, 204, 22)
    return (34, 197, 94)


def bar_inputs():
    pts = [-5.0, -0.0, 0.0, 1.0, 14.999999999999998, 15.0, math.nextafter(15.0, 100.0), 16.0, 34.99999999999999, 35.0,
           math.nextafter(35.0, 100.0), 36.0, 64.99999999999999, 65.0, math.nextafter(65.0, 100.0), 66.0, 99.0, 100.0,
           100.5, 1e300, -1e300]
    return pts


def odin_f64(x: float) -> str:
    return f"transmute(f64)u64(0x{bits(x):016X})"


def generate() -> str:
    L = []
    w = L.append
    w("#+test")
    w("package tray_model")
    w("")
    w("// Generated by tools/oracle_vectors.py. Do not edit.")
    w("// `python3 -B odin/tray_model/tools/oracle_vectors.py --check` verifies it.")
    w("// Expected values come from Python big integers and Fractions, not from the")
    w("// Odin algorithms they are compared with.")
    w("")
    w('import "core:testing"')
    w('import uw "../usage_windows"')
    w("")
    w("CountdownVector :: struct {")
    w("\tsecs:  i128,")
    w("\tkind:  u8,")
    w("\tmajor: u64,")
    w("\tminor: u64,")
    w("}")
    w("")
    w("COUNTDOWN_VECTORS := [?]CountdownVector {")
    for s in countdown_inputs():
        k, a, b = countdown(s)
        w(f"\t{{i128({s}), {k}, {a}, {b}}},")
    w("}")
    w("")
    w("FractionVector :: struct {")
    w("\tsm:      u128,")
    w("\tss:      u8,")
    w("\tbm:      u128,")
    w("\tbs:      u8,")
    w("\tpresent: bool,")
    w("\tbits:    u64,")
    w("}")
    w("")
    w("FRACTION_VECTORS := [?]FractionVector {")
    for sm, ss, bm, bs in fraction_inputs():
        pres, b = fraction_expected(sm, ss, bm, bs)
        w(f"\t{{u128({sm}), {ss}, u128({bm}), {bs}, {'true' if pres else 'false'}, 0x{b:016X}}},")
    w("}")
    w("")
    w("PercentVector :: struct {")
    w("\tbits: u64,")
    w("\tpct:  i64,")
    w("}")
    w("")
    w("PERCENT_VECTORS := [?]PercentVector {")
    for x in percent_inputs():
        p = percent_expected(x)
        lit = f"i64({p})" if p != I64_MIN else "min(i64)"
        w(f"\t{{0x{bits(x):016X}, {lit}}},")
    w("}")
    w("")
    w("BarVector :: struct {")
    w("\tbits: u64,")
    w("\trgb:  [3]u8,")
    w("}")
    w("")
    w("BAR_VECTORS := [?]BarVector {")
    for x in bar_inputs():
        r, g, b = bar_expected(x)
        w(f"\t{{0x{bits(x):016X}, {{{r}, {g}, {b}}}}},")
    w("}")
    w("")
    w("@(test)")
    w("oracle_countdown_parts :: proc(t: ^testing.T) {")
    w("\ttesting.expect(t, len(COUNTDOWN_VECTORS) > 100)")
    w("\tfor v, i in COUNTDOWN_VECTORS {")
    w("\t\tkind, major, minor := countdown_parts(v.secs)")
    w("\t\ttesting.expectf(t, u8(kind) == v.kind && major == v.major && minor == v.minor, \"countdown vector %d (secs %v): got %v %d %d\", i, v.secs, kind, major, minor)")
    w("\t}")
    w("}")
    w("")
    w("@(test)")
    w("oracle_budget_fraction :: proc(t: ^testing.T) {")
    w("\ttesting.expect(t, len(FRACTION_VECTORS) > 100)")
    w("\tfor v, i in FRACTION_VECTORS {")
    w("\t\tf, present := budget_fraction(uw.Decimal{mag = v.sm, scale = v.ss}, uw.Decimal{mag = v.bm, scale = v.bs})")
    w("\t\ttesting.expectf(t, present == v.present && (!present || transmute(u64)f == v.bits), \"fraction vector %d: got %v present=%v, want bits %x present=%v\", i, f, present, v.bits, v.present)")
    w("\t}")
    w("}")
    w("")
    w("@(test)")
    w("oracle_ratio_percent :: proc(t: ^testing.T) {")
    w("\ttesting.expect(t, len(PERCENT_VECTORS) > 100)")
    w("\tfor v, i in PERCENT_VECTORS {")
    w("\t\tx := transmute(f64)v.bits")
    w("\t\tgot := ratio_percent(x)")
    w("\t\ttesting.expectf(t, got == v.pct, \"percent vector %d (%v): got %d, want %d\", i, x, got, v.pct)")
    w("\t}")
    w("}")
    w("")
    w("@(test)")
    w("oracle_bar_color :: proc(t: ^testing.T) {")
    w("\ttesting.expect(t, len(BAR_VECTORS) > 15)")
    w("\tfor v, i in BAR_VECTORS {")
    w("\t\tx := transmute(f64)v.bits")
    w("\t\tgot := bar_color(x)")
    w("\t\ttesting.expectf(t, got == v.rgb, \"bar vector %d (%v): got %v, want %v\", i, x, got, v.rgb)")
    w("\t}")
    w("}")
    w("")
    return "\n".join(L)


def main() -> int:
    text = generate()
    if "--write" in sys.argv:
        OUT.write_text(text, encoding="utf-8")
        print(f"wrote {OUT}")
        return 0
    if "--check" in sys.argv:
        if not OUT.exists() or OUT.read_text(encoding="utf-8") != text:
            print("oracle vectors drifted or missing: run with --write", file=sys.stderr)
            return 1
        print("oracle vectors ok")
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
