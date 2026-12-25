#!/usr/bin/env python3
"""Verification driver for odin/usage_snapshot.

    mise exec -- python -B odin/usage_snapshot/check.py

Run from the repository root. Every stage logs to a fresh
`.raven/usage_snapshot.<random>/` directory and any failure fails the run:
Lean proof audit -> Odin package tests (none; speed in the release check; bad-memory tracking)
-> Quint check, directed *_run tests (rust backend), randomized safe run
-> ITF trace replay through the production helpers (with a tampered-trace
negative control) -> decision-table differential against an independent
Python oracle -> external consumer over real scanner files (with a
tampered-fixture negative control) -> dependency closure -> production
ticket-guard mutant control (mutant must fail the package tests).
"""

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

ROOT = Path.cwd()
PKG = Path("odin/usage_snapshot")
SCRATCH = Path(tempfile.mkdtemp(prefix="usage_snapshot.", dir=ROOT / ".raven"))
FAILURES = []
ATTR = "-custom-attribute:raven_checked,raven_wrap"
STRICT = [
    "-vet",
    "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
    "-define:ODIN_TEST_THREADS=1",
]


def run(name, cmd, expect=0, env=None, cwd=None):
    log = SCRATCH / f"{name}.log"
    print(f"== {name}: {' '.join(str(c) for c in cmd)}", flush=True)
    e = dict(os.environ)
    if env:
        e.update(env)
    with log.open("w") as fh:
        proc = subprocess.run(cmd, cwd=cwd or ROOT, stdout=fh, stderr=subprocess.STDOUT, env=e)
    text = log.read_text(errors="replace")
    print(text[-1500:] if len(text) > 1500 else text, end="" if text.endswith("\n") else "\n")
    print(f"exit {proc.returncode} log={log.relative_to(ROOT)}", flush=True)
    ok = (proc.returncode != 0) if expect == "nonzero" else (proc.returncode == expect)
    if not ok:
        FAILURES.append(name)
    return ok, text


def raven_bin():
    p = ROOT / ".raven" / "raven"
    if p.exists():
        return str(p)
    # Build the pinned portable Raven CLI (same command mise uses).
    build = SCRATCH / "raven"
    subprocess.run(
        [shutil.which("odin") or "odin", "build", "vendor/raven/cli", f"-out:{build}"],
        cwd=ROOT, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    return str(build)


def oracle_table():
    out = {}

    def ticket(has_pending, pending, ticket_id):
        return "true" if (has_pending and pending != 0 and pending == ticket_id) else "false"

    for cid, args in {
        "t0": (True, 2, 2), "t1": (True, 2, 1), "t2": (False, 2, 2),
        "t3": (True, 0, 0), "t4": (True, 1, 2), "t5": (False, 0, 0),
    }.items():
        out[f"ticket.{cid}"] = ticket(*args)

    def mark(has_mark, mark_gen, mark_obs, new_gen, new_obs, fresh, equal_same):
        if new_gen == 0:
            return "false"
        if not has_mark:
            return "true"
        if new_gen < mark_gen:
            return "false"
        if new_gen == mark_gen:
            return "true" if equal_same else "false"
        if fresh:
            return "true" if new_obs >= mark_obs else "false"
        return "true"

    mark_cases = {
        "m0": (False, 0, 0, 1, 5, True, True),
        "m1": (True, 2, 9, 1, 10, True, True),
        "m2": (True, 2, 9, 2, 9, True, True),
        "m3": (True, 2, 9, 2, 10, True, False),
        "m4": (True, 1, 9, 2, 9, True, True),
        "m5": (True, 1, 10, 2, 9, True, True),
        "m6": (True, 1, 10, 2, 9, False, True),
        "m7": (False, 0, 0, 0, 0, True, True),
    }
    for cid, args in mark_cases.items():
        out[f"mark.{cid}"] = mark(*args)

    def round100(h):
        q, r = divmod(h, 100)
        if r > 50 or (r == 50 and q % 2 == 1):
            q += 1
        return str(q)

    for cid, h in {"r0": 0, "r1": 49, "r2": 50, "r3": 51, "r4": 150,
                   "r5": 250, "r6": 350, "r7": 199}.items():
        out[f"round.{cid}"] = round100(h)

    import math
    for cid, (num, den) in {"a0": (300, 2), "a1": (0, 7), "a2": (100, 3),
                            "a3": (6, 4), "a4": (5, 5), "a5": (0, 1)}.items():
        if num == 0:
            out[f"ratio.{cid}"] = "0/1"
        else:
            g = math.gcd(num, den)
            out[f"ratio.{cid}"] = f"{num // g}/{den // g}"

    def tier_cost(n, threshold, base, upper):
        return min(n, threshold) * base + max(n - threshold, 0) * upper

    for cid, args in {"t0": (100, 200, 3, 5), "t1": (200, 200, 3, 5),
                      "t2": (250, 200, 3, 5), "t3": (250, 200, 4, 4)}.items():
        out[f"tier.{cid}"] = str(tier_cost(*args))

    def price_pico(inp, out_t, creat, read, c5, c1):
        if c5 + c1 > creat:
            return "none"
        five = creat - c1
        total = (tier_cost(inp, 200_000, 1_000_000, 2_000_000)
                 + tier_cost(out_t, 200_000, 2_000_000, 2_000_000)
                 + tier_cost(read, 200_000, 500_000, 500_000)
                 + tier_cost(five, 200_000, 3_000_000, 3_000_000)
                 + tier_cost(c1, 200_000, 4_000_000, 4_000_000))
        return str(round100(total * 100))

    for cid, args in {"p0": (250_000, 0, 100, 40, 20, 30),
                      "p1": (0, 0, 100, 40, 0, 30),
                      "p2": (0, 0, 10, 0, 8, 8)}.items():
        out[f"price.{cid}"] = price_pico(*args)

    def budget(spent, cap):
        def red(num, den):
            if num == 0:
                return (0, 1)
            g = math.gcd(num, den)
            return (num // g, den // g)
        pn, pd = red(100 * spent, cap)
        vn, vd = red(min(spent, cap), cap)
        return f"{max(cap - spent, 0)}/{max(spent - cap, 0)}/{pn}/{pd}/{vn}/{vd}"

    for cid, args in {"b0": (0, 4), "b1": (3, 2), "b2": (1, 3), "b3": (2, 2)}.items():
        out[f"budget.{cid}"] = budget(*args)

    def finish(initialized, has_pending, pending, ticket):
        if not initialized:
            return "invalidState"
        return "ok" if (has_pending and pending != 0 and pending == ticket) else "staleTicket"

    for cid, args in {"f0": (True, True, 2, 2), "f1": (True, True, 2, 1),
                      "f2": (False, False, 0, 1), "f3": (True, False, 0, 1)}.items():
        out[f"finish.{cid}"] = finish(*args)
    for cid, steps in N4_CASES.items():
        out[f"n4.{cid}"] = n4_oracle(steps)
    for cid, (ops, start) in OWN_CASES.items():
        out[f"own.{cid}"] = own_oracle(ops, start)
    return out


# N4 sequences: (fresh, gen, obs, same_bounds). Shared by the three
# implementations (Python oracle, production Mark_HW rules, Lean markAccepts /
# markUpdate); the Odin side hardcodes the same step lists in replay/main.odin.
N4_CASES = {
    "s0": [(True, 5, 100, True), (False, 6, 50, True), (True, 7, 60, True)],
    "s1": [(True, 5, 100, True), (False, 6, 50, True), (True, 7, 100, True)],
    "s2": [(True, 5, 100, True), (False, 6, 50, True), (True, 6, 50, True), (True, 7, 60, True)],
    "s3": [(True, 5, 100, True), (False, 5, 90, False), (False, 5, 100, True)],
    "s4": [(False, 3, 40, True), (True, 4, 30, True), (True, 5, 29, True)],
}

U64_MAX = 2**64 - 1
# Owner lifecycle: ("b", rev, book) = begin, ("f", ticket_idx) = finish.
# start = Odin owner.next_serial (first serial to issue).
OWN_CASES = {
    "s0": ([("b", 5, 0), ("f", 0), ("b", 6, 0), ("b", 4, 0), ("f", 1), ("f", 2)], 1),
    "s1": ([("b", 5, 0), ("f", 0), ("b", 5, 1), ("f", 1)], 1),
    "s2": ([("b", 5, 0), ("f", 0), ("b", 5, 0), ("f", 1)], 1),
    "s3": ([("b", 1, 0), ("b", 1, 0), ("f", 0), ("f", 1)], 1),
    "s4": ([("b", 1, 0), ("b", 1, 0)], U64_MAX),
}


def n4_oracle(steps):
    has_mark = False
    gen = obs = fresh_obs = 0
    has_fresh = False
    bits = ""
    for fresh, g, o, same in steps:
        if not has_mark:
            ok = g > 0
        elif g == 0 or g < gen:
            ok = False
        elif g == gen:
            ok = same
        elif fresh:
            ok = o >= (fresh_obs if has_fresh else obs)
        else:
            ok = True
        bits += "1" if ok else "0"
        if ok:
            has_mark, gen, obs = True, g, o
            if fresh:
                fresh_obs = max(fresh_obs, o) if has_fresh else o
                has_fresh = True
    return f"{bits}/{fresh_obs if has_fresh else '-'}/{obs}"


def own_oracle(ops, start):
    nxt, exhausted = start, False
    pending = None          # (serial, rev, book)
    published = 0
    last_rev, last_book = 0, 0
    tickets, outs = [], []
    for op in ops:
        if op[0] == "b":
            _, rev, book = op
            if exhausted or rev == 0:
                tickets.append(0)
                outs.append("rejected")
                continue
            serial = nxt
            if serial == U64_MAX:
                exhausted, nxt = True, 0
            else:
                nxt = serial + 1
            pending = (serial, rev, book)
            tickets.append(serial)
            outs.append("ok")
        else:
            t = tickets[op[1]]
            if pending is None or pending[0] != t:
                outs.append("staleTicket")
            elif pending[1] < last_rev:
                pending = None
                outs.append("invalidInput")
            elif pending[1] == last_rev and pending[2] != last_book:
                pending = None
                outs.append("invalidRate")
            else:
                published, last_rev, last_book = t, pending[1], pending[2]
                pending = None
                outs.append("ok")
    return ",".join(outs) + f"|pub={published}"




def parse_table(text):
    out = {}
    for line in text.splitlines():
        line = line.strip()
        if "=" in line and not line.startswith(("replay", "==")):
            k, v = line.split("=", 1)
            out[k] = v
    return out


def lean_source():
    """Verified.lean executable functions plus a printing main (outside the
    namespace). The generated file lives only in scratch. Round cases call
    the actual Lean roundHalfToEven100 from proofs/Verified.lean; ticket /
    mark / ratio cases are the spec formulas over Nat (Nat.gcd)."""
    src = (PKG / "proofs" / "Verified.lean").read_text()
    tail = "\nend UsageSnapshot\n"
    assert src.rstrip().endswith("end UsageSnapshot"), "Verified.lean shape changed"
    src = src[: -len(tail)] if src.endswith(tail) else src.rstrip()[: -len("end UsageSnapshot")]

    def lb(v):
        return "true" if v else "false"

    lines = []
    for cid, args in {
        "t0": (True, 2, 2), "t1": (True, 2, 1), "t2": (False, 2, 2),
        "t3": (True, 0, 0), "t4": (True, 1, 2), "t5": (False, 0, 0),
    }.items():
        lines.append(f'  IO.println s!"ticket.{cid}={{ticketL {lb(args[0])} {args[1]} {args[2]}}}"')
    mark_cases = {
        "m0": (False, 0, 0, 1, 5, True, True),
        "m1": (True, 2, 9, 1, 10, True, True),
        "m2": (True, 2, 9, 2, 9, True, True),
        "m3": (True, 2, 9, 2, 10, True, False),
        "m4": (True, 1, 9, 2, 9, True, True),
        "m5": (True, 1, 10, 2, 9, True, True),
        "m6": (True, 1, 10, 2, 9, False, True),
        "m7": (False, 0, 0, 0, 0, True, True),
    }
    for cid, (hm, mg, mo, ng, no, fr, eq) in mark_cases.items():
        lines.append(
            f'  IO.println s!"mark.{cid}={{markL {lb(hm)} {mg} {mo} {ng} {no} {lb(fr)} {lb(eq)}}}"')
    for cid, steps in N4_CASES.items():
        lst = ", ".join(f"({lb(f)}, {g}, ({o} : Int), {lb(s)})" for f, g, o, s in steps)
        lines.append(f'  IO.println s!"n4.{cid}={{hwRun [{lst}]}}"')
    for cid, (ops, start) in OWN_CASES.items():
        lst = ", ".join(f"OpL.beginO {o[1]} {o[2]}" if o[0] == "b" else f"OpL.finishO {o[1]}" for o in ops)
        lean_start = start - 1
        lines.append(f'  IO.println s!"own.{cid}={{runOwn [{lst}] {lean_start}}}"')
    for cid, h in {"r0": 0, "r1": 49, "r2": 50, "r3": 51, "r4": 150,
                   "r5": 250, "r6": 350, "r7": 199}.items():
        lines.append(f'  IO.println s!"round.{cid}={{UsageSnapshot.roundHalfToEven100 {h}}}"')
    for cid, (num, den) in {"a0": (300, 2), "a1": (0, 7), "a2": (100, 3),
                            "a3": (6, 4), "a4": (5, 5), "a5": (0, 1)}.items():
        lines.append(f'  IO.println s!"ratio.{cid}={{ratioStr {num} {den}}}"')
    for cid, args in {"t0": (100, 200, 3, 5), "t1": (200, 200, 3, 5),
                      "t2": (250, 200, 3, 5), "t3": (250, 200, 4, 4)}.items():
        lines.append(f'  IO.println s!"tier.{cid}={{UsageSnapshot.tierCost {args[0]} {args[1]} {args[2]} {args[3]}}}"')
    lines.append(
        '  let pent : UsageSnapshot.RateEntry := { input := 1000000, output := 2000000,'
        ' cacheRead := some 500000, cache5m := some 3000000, cache1h := some 4000000,'
        ' inputUpper := some 2000000 }')
    for cid, args in {"p0": (250000, 0, 100, 40, 20, 30),
                      "p1": (0, 0, 100, 40, 0, 30),
                      "p2": (0, 0, 10, 0, 8, 8)}.items():
        a = " ".join(str(x) for x in args)
        lines.append(
            f'  IO.println s!"price.{cid}='
            f'{{priceResStr ((UsageSnapshot.priceEvent100 pent {a}).map UsageSnapshot.roundHalfToEven100)}}"')
    for cid, (spent, cap) in {"b0": (0, 4), "b1": (3, 2), "b2": (1, 3), "b3": (2, 2)}.items():
        lines.append(f'  let bb{cid} := UsageSnapshot.computeBudget {spent} {cap}')
        lines.append(
            f'  IO.println (s!"budget.{cid}=" ++ toString bb{cid}.remaining ++ "/"'
            f' ++ toString bb{cid}.overage ++ "/" ++ ratioStr bb{cid}.pctNum bb{cid}.pctDen'
            f' ++ "/" ++ ratioStr bb{cid}.visNum bb{cid}.visDen)')
    def lean_state(initialized, pending_serial):
        pend = "none" if pending_serial is None else f"some {{ serial := {pending_serial}, rateVer := 1, rateBook := 0 }}"
        return ("{ initialized := " + lb(initialized) + ", exhausted := false, nextSerial := 2, pending := " + pend
                + ", published := none, marks := fun _ => UsageSnapshot.HighWaterMark.empty,"
                + " lastRateVer := 1, lastRateBook := 0 }")
    for cid, (init, pend, tick) in {"f0": (True, 2, 2), "f1": (True, 2, 1),
                                     "f2": (False, None, 1), "f3": (True, None, 1)}.items():
        st = lean_state(init, pend)
        lines.append(
            f'  IO.println s!"finish.{cid}='
            f'{{finishResStr (UsageSnapshot.finishOp ({st} : UsageSnapshot.OwnerState Nat Nat)'
            f' {tick} 0 (fun _ => UsageSnapshot.HighWaterMark.empty)).2}}"')
    helpers = """
-- Differential drivers call the PROVED functions directly (no shadow copies).
def emptyOwner (start : Nat) : UsageSnapshot.OwnerState Nat Nat :=
  { initialized := true, exhausted := false, nextSerial := start, pending := none,
    published := none, marks := fun _ => UsageSnapshot.HighWaterMark.empty,
    lastRateVer := 0, lastRateBook := 0 }

def ticketL (hp : Bool) (pend tick : Nat) : Bool :=
  let st0 := emptyOwner (pend - 1)
  let st1 := if hp && pend != 0 then (UsageSnapshot.beginOp st0 1 0 true).1 else st0
  (UsageSnapshot.finishOp st1 tick 0 (fun _ => UsageSnapshot.HighWaterMark.empty)).2
    == UsageSnapshot.OpResult.ok

def markL (hm : Bool) (mg : Nat) (mo : Int) (ng : Nat) (no : Int) (fr eq : Bool) : Bool :=
  let old : UsageSnapshot.HighWaterMark :=
    { hasMark := hm, gen := mg, obs := mo, hasFresh := false, freshObserved := 0 }
  UsageSnapshot.markAccepts old (if fr then UsageSnapshot.InputStatus.fresh else UsageSnapshot.InputStatus.stale) ng no eq

def hwRun (steps : List (Bool × Nat × Int × Bool)) : String :=
  let r := steps.foldl
    (fun (acc : UsageSnapshot.HighWaterMark × String) (s : Bool × Nat × Int × Bool) =>
      let st := if s.1 then UsageSnapshot.InputStatus.fresh else UsageSnapshot.InputStatus.stale
      if UsageSnapshot.markAccepts acc.1 st s.2.1 s.2.2.1 s.2.2.2 then
        (UsageSnapshot.markUpdate acc.1 st s.2.1 s.2.2.1, acc.2 ++ "1")
      else (acc.1, acc.2 ++ "0"))
    (UsageSnapshot.HighWaterMark.empty, "")
  r.2 ++ "/" ++ (if r.1.hasFresh then toString r.1.freshObserved else "-") ++ "/" ++ toString r.1.obs

inductive OpL where
  | beginO (rev book : Nat)
  | finishO (idx : Nat)

def resStr (r : UsageSnapshot.OpResult) : String :=
  match r with
  | .ok => "ok"
  | .invalidState => "invalidState"
  | .staleTicket => "staleTicket"
  | .rejected => "rejected"
  | .invalidInput => "invalidInput"
  | .invalidRate => "invalidRate"

def runOwn (ops : List OpL) (start : Nat) : String :=
  let r := ops.foldl
    (fun (acc : UsageSnapshot.OwnerState Nat Nat × List Nat × List String) (op : OpL) =>
      match op with
      | OpL.beginO rev book =>
        let (st', t, res) := UsageSnapshot.beginOp acc.1 rev book true
        (st', acc.2.1 ++ [t.getD 0], acc.2.2 ++ [if res == UsageSnapshot.OpResult.ok then "ok" else "rejected"])
      | OpL.finishO idx =>
        let (st', res) := UsageSnapshot.finishOp acc.1 (acc.2.1.getD idx 0) 0
          (fun _ => UsageSnapshot.HighWaterMark.empty)
        (st', acc.2.1, acc.2.2 ++ [resStr res]))
    (emptyOwner start, [], [])
  String.intercalate "," r.2.2 ++ "|pub=" ++ toString ((r.1.published.map (fun p => p.serial)).getD 0)

def ratioStr (num den : Nat) : String :=
  if num == 0 || den == 0 then "0/1"
  else let g := Nat.gcd num den; s!"{num / g}/{den / g}"

def priceResStr (v : Option Nat) : String :=
  match v with
  | none => "none"
  | some x => toString x

def finishResStr (r : UsageSnapshot.OpResult) : String :=
  match r with
  | .ok => "ok"
  | .invalidState => "invalidState"
  | .staleTicket => "staleTicket"
  | .rejected => "rejected"
  | .invalidInput => "invalidInput"
  | .invalidRate => "invalidRate"

"""
    return src + "\nend UsageSnapshot\n" + helpers + "def main : IO Unit := do\n" + "\n".join(lines) + "\n"


# --- Exhaustive BFS mirror of model.qnt (TLC diagnostics) ---------------------
# Quint's TLC backend compiles via the Apalache gRPC server, which must bind
# a TCP port; sandboxes that deny all binds make that stage unrunnable even
# though the model is finite. When (and only when) the TLC log shows the
# bind denial, this mirror enumerates every reachable state of model.qnt to
# fixpoint and checks `safe` on all of them. Fidelity is bound to the real
# Quint semantics later in stage 4: every state in the directed + randomized
# ITF traces must be BFS-reachable. The mirror cannot substitute for a TLC result.

BFS_FIELDS = ["next_serial", "pending", "published", "destroyed", "gen_a", "gen_b",
              "res", "op_serial", "op_machine", "op_gen", "status_a", "status_b",
              "disp", "pending_disp", "rate_rev", "pending_rate", "op_status", "op_kind"]
BFS_REACHABLE = None


def bfs_mirror():
    def mark_ok(has_mark, mark_gen, new_gen, fresh, regressing, equal_same):
        if new_gen <= 0:
            return False
        if not has_mark:
            return True
        if new_gen < mark_gen:
            return False
        if new_gen == mark_gen:
            return equal_same
        return (not regressing) if fresh else True

    def other_of(m):
        return "b" if m == "a" else "a"

    def status_of(s, m):
        return s["status_a"] if m == "a" else s["status_b"]

    def mark_of(s, m):
        return s["gen_a"] if m == "a" else s["gen_b"]

    def norm(x):
        return "Fresh" if x == "None" else x

    def admitted(status, disp):
        return status == "Fresh" or (status == "Stale" and disp == "Historical")

    def accepted(s, machine, gen, status):
        if status == "Missing":
            return True
        return mark_ok(mark_of(s, machine) != 0, mark_of(s, machine), gen,
                       status == "Fresh", False, True)

    def other_gen(s, machine):
        o = other_of(machine)
        if norm(status_of(s, o)) == "Missing":
            return 0
        return mark_of(s, o) if mark_of(s, o) > 0 else 1

    def nxt(s, **kw):
        t = dict(s)
        t.update(kw)
        return t

    def successors(s):
        out = []
        if s["destroyed"]:
            for kind in (0, 1, 2, 3):
                out.append(nxt(s, pending=0, published=0, res="AfterDestroy",
                               op_serial=1, op_kind=kind))
            return out
        if s["next_serial"] < 3:
            ns = s["next_serial"] + 1
            out.append(nxt(s, next_serial=ns, pending=ns, res="Begin", op_serial=ns,
                           pending_disp=s["disp"], pending_rate=s["rate_rev"],
                           op_status="", op_kind=0))
            for rev in (1, 2):
                out.append(nxt(s, next_serial=ns, pending=ns, res="Begin", op_serial=ns,
                               pending_disp=s["disp"], pending_rate=rev,
                               op_status="", op_kind=0))
        rate_ok = s["pending_rate"] >= s["rate_rev"]
        if s["pending"] != 0 and rate_ok:
            out.append(nxt(s, pending=0, published=s["pending"],
                           gen_a=s["gen_a"] if s["gen_a"] > 0 else 1,
                           gen_b=s["gen_b"] if s["gen_b"] > 0 else 1,
                           res="Published", op_serial=s["pending"], op_machine="",
                           op_gen=0, status_a="Fresh", status_b="Fresh",
                           rate_rev=s["pending_rate"], pending_rate=s["pending_rate"],
                           op_status="Fresh", op_kind=0))
        if s["pending"] != 0:
            out.append(nxt(s, pending=0, res="FinishFail", op_serial=s["pending"],
                           op_machine="", op_gen=0, op_status="", op_kind=0))
            out.append(nxt(s, pending=0, res="Cancelled", op_serial=s["pending"]))
        for ticket in (1, 2, 3):
            if not (s["pending"] != 0 and s["pending"] == ticket):
                out.append(nxt(s, res="Stale", op_serial=ticket))
                out.append(nxt(s, res="CancelStale", op_serial=ticket))
        for d in ("Current", "Historical"):
            out.append(nxt(s, res="SetDisp", disp=d, op_status=d))
        for machine in ("a", "b"):
            # Generations per status exactly as enumerated in model.qnt
            # step: Fresh {0,1,2}, Stale {1,2}, Missing {1}.
            for status, gens in (("Fresh", (0, 1, 2)), ("Stale", (1, 2)), ("Missing", (1,))):
                for gen in gens:
                    other_adm = admitted(norm(status_of(s, other_of(machine))),
                                         s["pending_disp"])
                    adm = admitted(status, s["pending_disp"]) or other_adm
                    if s["pending"] != 0 and rate_ok and accepted(s, machine, gen, status):
                        if adm:
                            o = other_of(machine)
                            ga = gen if (machine == "a" and status != "Missing") else (
                                other_gen(s, machine) if (o == "a" and norm(status_of(s, "a")) != "Missing") else s["gen_a"])
                            gb = gen if (machine == "b" and status != "Missing") else (
                                other_gen(s, machine) if (o == "b" and norm(status_of(s, "b")) != "Missing") else s["gen_b"])
                            res = "Recovered" if (status == "Fresh" and status_of(s, machine) in ("Stale", "Missing")) else "Published"
                            out.append(nxt(s, pending=0, published=s["pending"], gen_a=ga, gen_b=gb,
                                           res=res, op_serial=s["pending"], op_machine=machine,
                                           op_gen=gen,
                                           status_a=status if machine == "a" else norm(status_of(s, other_of(machine))),
                                           status_b=status if machine == "b" else norm(status_of(s, other_of(machine))),
                                           rate_rev=s["pending_rate"], pending_rate=s["pending_rate"],
                                           op_status=status, op_kind=0))
                        else:
                            out.append(nxt(s, pending=0, res="NoData", op_serial=s["pending"],
                                           op_machine=machine, op_gen=gen,
                                           op_status=status, op_kind=0))
                    if status in ("Fresh", "Stale") and s["pending"] != 0:
                        tmark = mark_of(s, machine)
                        if not mark_ok(tmark != 0, tmark, gen, status == "Fresh", False, True):
                            out.append(nxt(s, pending=0, res="FinishFail", op_serial=s["pending"],
                                           op_machine=machine, op_gen=gen,
                                           op_status=status, op_kind=0))
        out.append(nxt(s, pending=0, published=0, destroyed=True, res="Destroy"))
        return out

    def safe(s, mutate=False):
        first = (s["next_serial"] < 0) if mutate else (0 <= s["next_serial"] <= 3)
        return (first and 0 <= s["published"] <= s["next_serial"]
                and (s["pending"] == 0 or (s["pending"] == s["next_serial"]
                     and s["pending"] > s["published"]))
                and 0 <= s["gen_a"] <= 2 and 0 <= s["gen_b"] <= 2
                and 1 <= s["rate_rev"] <= 2 and 1 <= s["pending_rate"] <= 2
                and s["disp"] in ("Current", "Historical")
                and s["pending_disp"] in ("Current", "Historical")
                and s["status_a"] in ("None", "Fresh", "Stale", "Missing")
                and s["status_b"] in ("None", "Fresh", "Stale", "Missing")
                and (not s["destroyed"] or (s["pending"] == 0 and s["published"] == 0)))

    def key(s):
        return tuple(s[f] for f in BFS_FIELDS)

    start = dict(next_serial=0, pending=0, published=0, destroyed=False, gen_a=0, gen_b=0,
                 res="Init", op_serial=0, op_machine="", op_gen=0, status_a="None",
                 status_b="None", disp="Current", pending_disp="Current", rate_rev=1,
                 pending_rate=1, op_status="", op_kind=0)
    seen = {key(start): start}
    frontier = [start]
    violations = 0
    max_depth = 0
    depth = {key(start): 0}
    while frontier:
        nxt_frontier = []
        for s in frontier:
            if not safe(s):
                violations += 1
            for t in successors(s):
                k = key(t)
                if k not in seen:
                    seen[k] = t
                    depth[k] = depth[key(s)] + 1
                    max_depth = max(max_depth, depth[k])
                    nxt_frontier.append(t)
        frontier = nxt_frontier
    # Negative witness: the mutated invariant (next_serial < 0) must fail.
    mutant_violations = sum(1 for s in seen.values() if not safe(s, mutate=True))
    tags = {s["res"] for s in seen.values()}
    return seen, violations, mutant_violations, tags, max_depth


def itf_state_key(st):
    def val(v):
        if isinstance(v, dict) and "#bigint" in v:
            return int(v["#bigint"])
        return v
    fields = {}
    if isinstance(st, dict) and "#map" in st:
        for e in st["#map"]:
            fields[e[0]] = val(e[1])
    elif isinstance(st, dict):
        for k, v in st.items():
            fields[k] = val(v)
    else:
        return None
    return tuple(fields.get(f, False if f == "destroyed" else "" if isinstance(
        fields.get(f), str) else 0) for f in BFS_FIELDS)


def res_tags(trace_files):
    seen = set()
    total = 0
    for tf in trace_files:
        doc = json.loads(tf.read_text(encoding="utf-8"))
        for row in doc.get("states", []):
            total += 1
            seen.add(row.get("st", {}).get("res", ""))
    return seen, total


def initial_counterexample(output):
    return ("Error: Invariant q_inv is violated by the initial state:" in output
            and "next_serial |-> 0," in output
            and "[violation]" in output
            and "[ok] No violation found" not in output)


def main():
    odin = shutil.which("odin")
    if odin is None:
        print("CHECK FAILED: odin not on PATH (run via `mise exec --`)", file=sys.stderr)
        return 1
    quint = shutil.which("quint")
    if quint is None:
        print("CHECK FAILED: quint not on PATH (run via `mise exec --`)", file=sys.stderr)
        return 1
    raven = raven_bin()
    model = str(PKG / "model.qnt")

    # 1. Lean proofs (design-stage Verified.lean, axiom audit inside raven).
    run("lean-prove", [raven, "lean", "prove", str(PKG / "proofs" / "Verified.lean")])

    # 2. Native tests, each planned mode.
    for mode in check_modes.modes():
        run(f"odin-test-{mode}",
            [odin, "test", str(PKG), ATTR, *STRICT, f"-o:{mode}",
             f"-out:{SCRATCH}/test-{mode}"])

    # 3. Quint: check, directed runs (with ITF traces), randomized safe.
    run("quint-check", [raven, "quint", "check", model])
    directed_dir = SCRATCH / "directed"
    directed_dir.mkdir()
    ok_q, qtext = run("quint-directed", [quint, "test", model, "--backend", "rust", "--match", "_run$",
                                         "--out-itf", str(directed_dir / "{test}_{seq}.itf.json")])
    n_pass = len(re.findall(r"ok \w+_run passed", qtext))
    expected_runs = len(re.findall(r"^\s*run\s+(\w+_run)\b",
                                   (PKG / "model.qnt").read_text(), re.M))
    directed_files = sorted(directed_dir.glob("*.itf.json"))
    if ok_q and n_pass < expected_runs:
        print(f"CHECK FAILED: only {n_pass} directed runs passed (want {expected_runs})", file=sys.stderr)
        FAILURES.append("quint-directed-count")
    if ok_q and len(directed_files) != expected_runs:
        print(f"CHECK FAILED: {len(directed_files)} directed traces (want {expected_runs})", file=sys.stderr)
        FAILURES.append("quint-directed-traces")

    # Keep the model filename and JVM arguments identical for both runs.
    # Only the working directory and the target predicate change.
    def verify_tlc(stage, source, expected):
        work = SCRATCH / stage
        work.mkdir()
        (work / "model.qnt").write_text(source, encoding="utf-8")
        env = dict.fromkeys(("TMPDIR", "TMP", "TEMP"), str(work))
        return run(stage, [raven, "quint", "verify", "model.qnt", "--backend", "tlc",
                           "--invariant", "safe"], expect=expected, env=env, cwd=work)

    source = Path(model).read_text(encoding="utf-8")
    ok_tlc, ttext = verify_tlc("quint-tlc", source, 0)
    if ok_tlc:
        needle = "st.next_serial >= 0"
        if "[ok] No violation found" not in ttext:
            FAILURES.append("quint-tlc-clean")
        elif source.count(needle) != 1:
            FAILURES.append("quint-tlc-mutation-target")
        else:
            mutant = source.replace(needle, "st.next_serial < 0", 1)
            failed, output = verify_tlc("quint-tlc-bad", mutant, "nonzero")
            if failed and not initial_counterexample(output):
                FAILURES.append("quint-tlc-bad-witness")
    elif "Failed to bind" in ttext:
        # Preserve the TLC failure. BFS gives additional diagnostic evidence.
        seen, violations, mutant_violations, tags, max_depth = bfs_mirror()
        globals()["BFS_REACHABLE"] = set(seen.keys())
        print(f"bfs-fallback: states={len(seen)} depth={max_depth} violations={violations} mutant_violations={mutant_violations} tags={sorted(tags)}", flush=True)
        if violations != 0:
            FAILURES.append("quint-bfs-violations")
        if mutant_violations == 0:
            FAILURES.append("quint-bfs-mutant-not-killed")
        for need in ("Init", "Begin", "Published", "Recovered", "FinishFail", "Stale",
                     "Cancelled", "CancelStale", "NoData", "SetDisp", "Destroy", "AfterDestroy"):
            if need not in tags:
                FAILURES.append(f"bfs-witness-{need}")

    # 4. Replay driver build + randomized safe traces replayed through it.
    replay_bin = SCRATCH / "replay-bin"
    run("build-replay", [odin, "build", str(PKG / "replay"), ATTR, f"-out:{replay_bin}"])
    run("replay-directed", [str(replay_bin)])
    # NOTE: `quint simulate` (not `test`) is used here for the randomized
    # traces; simulate emits the same ITF traces, which are replayed with
    # the ATTR-built binary above. The vendored windows copy (see
    # windows/VENDORED.md) carries no @(raven_checked) attributes, so the
    # stock gate's plain-built RAVEN_RUNNER replay compiles as well.
    ok_safe, stext = run("quint-safe",
                         [raven, "quint", "simulate", model, "safe", "1000", "60", "12345"])
    trace_files = []
    m = re.search(r"ITF directory (\S+)", stext)
    if ok_safe and m:
        tdir = Path(m.group(1))
        if tdir.exists():
            trace_files = sorted(tdir.glob("*.itf.json"))
    if not trace_files:
        print("CHECK FAILED: no ITF traces produced", file=sys.stderr)
        FAILURES.append("quint-traces")
    else:
        # Directed traces drive the real Owner too (recovery, NoData,
        # rate, post-destroy witnesses are guaranteed by *_run traces).
        all_trace_files = trace_files + directed_files
        run("replay-traces", [str(replay_bin), *[str(f) for f in all_trace_files]])
        tags, nstates = res_tags(all_trace_files)
        for need in ("Init", "Begin", "Published", "Recovered", "FinishFail", "Stale",
                     "Cancelled", "CancelStale", "NoData", "SetDisp", "Destroy", "AfterDestroy"):
            if need not in tags:
                print(f"CHECK FAILED: trace witness missing res={need} (have {sorted(tags)})", file=sys.stderr)
                FAILURES.append(f"trace-witness-{need}")
        print(f"traces: files={len(trace_files)} states={nstates} tags={sorted(tags)}", flush=True)
        if BFS_REACHABLE is not None:
            # Bind the BFS mirror to real Quint semantics: every directed and
            # randomized simulator state must be reachable in the mirror.
            miss = 0
            for tf in all_trace_files:
                doc = json.loads(tf.read_text(encoding="utf-8"))
                for row in doc.get("states", []):
                    k = itf_state_key(row.get("st", {}))
                    if k is not None and k not in BFS_REACHABLE:
                        miss += 1
            print(f"bfs-trace-crosscheck: states={nstates} unreachable={miss}", flush=True)
            if miss:
                FAILURES.append("quint-bfs-trace-mismatch")
        # Tampered-trace negative control.
        tampered = SCRATCH / "tampered.itf.json"
        doc = json.loads(trace_files[0].read_text(encoding="utf-8"))
        if len(doc.get("states", [])) > 1:
            st = doc["states"][1].setdefault("st", {})
            # Corrupt whichever integer field exists by +7 via #bigint form.
            for key in ("pending", "published", "next_serial"):
                if key in st:
                    v = st[key]
                    if isinstance(v, dict) and "#bigint" in v:
                        st[key] = {"#bigint": str(int(v["#bigint"]) + 7)}
                    elif isinstance(v, int):
                        st[key] = v + 7
                    break
            tampered.write_text(json.dumps(doc), encoding="utf-8")
            run("replay-tampered", [str(replay_bin), str(tampered)], expect="nonzero")

    # 5. Decision-table differential vs the independent Python oracle.
    _, ttext = run("replay-table", [str(replay_bin), "--table"])
    got = parse_table(ttext)
    want = oracle_table()
    table_ok = got == want
    if not table_ok:
        for k in sorted(set(got) | set(want)):
            if got.get(k) != want.get(k):
                print(f"table mismatch {k}: got={got.get(k)} want={want.get(k)}", file=sys.stderr)
        FAILURES.append("decision-table")
    else:
        print(f"decision table: {len(want)} entries match oracle", flush=True)

    # 5b. Lean executable differential: same decision table computed by
    # proofs/Verified.lean functions (lean --run) must match the oracle.
    diff_src = SCRATCH / "Differential.lean"
    diff_src.write_text(lean_source(), encoding="utf-8")
    # Pin the toolchain via mise (system elan lean may have no default).
    if shutil.which("mise"):
        lean_cmd = ["mise", "exec", "--", "lean", "--run", str(diff_src)]
    elif shutil.which("lean"):
        lean_cmd = [shutil.which("lean"), "--run", str(diff_src)]
    else:
        lean_cmd = None
    if lean_cmd is None:
        print("CHECK FAILED: lean not on PATH (run via `mise exec --`)", file=sys.stderr)
        FAILURES.append("lean-differential-missing")
    else:
        ok_l, ltext = run("lean-differential", lean_cmd)
        lean_table = parse_table(ltext)
        if lean_table != want:
            for k in sorted(set(lean_table) | set(want)):
                if lean_table.get(k) != want.get(k):
                    print(f"lean table mismatch {k}: got={lean_table.get(k)} want={want.get(k)}", file=sys.stderr)
            if ok_l:
                FAILURES.append("lean-differential")
        else:
            print(f"lean differential: {len(want)} entries match oracle", flush=True)

    # 6. External consumer over real scanner files (+ tamper control).
    consumer_bin = SCRATCH / "consumer-bin"
    run("build-consumer", [odin, "build", str(PKG / "consumer"), ATTR, f"-out:{consumer_bin}"])
    fixdir = SCRATCH / "fixtures"
    fixdir.mkdir()
    for f in (PKG / "consumer" / "fixtures").glob("*.jsonl"):
        shutil.copy(f, fixdir / f.name)
    run("consumer", [str(consumer_bin), str(fixdir)])
    badfix = SCRATCH / "fixtures-bad"
    badfix.mkdir()
    for f in (PKG / "consumer" / "fixtures").glob("*.jsonl"):
        shutil.copy(f, badfix / f.name)
    claude = (badfix / "claude.jsonl").read_text(encoding="utf-8")
    (badfix / "claude.jsonl").write_text(
        claude.replace('"input_tokens":4', '"input_tokens":9'), encoding="utf-8")
    run("consumer-tampered", [str(consumer_bin), str(badfix)], expect="nonzero")

    # 6b. Benchmark matrix: cold/unchanged/append latency and peak owner
    # bytes at 1k/10k/cap events; every cell verifies totals inline.
    bench_bin = SCRATCH / "bench-bin"
    # Its subject is optimized speed, so it belongs to the release check.
    if check_modes.release():
        run("build-bench", [odin, "build", str(PKG / "bench"), ATTR, f"-o:{check_modes.binary_mode()}", f"-out:{bench_bin}"])
        run("bench", [str(bench_bin)])
    else:
        print("benchmark: release check only", flush=True)

    # 7. Dependency closure via deps.py (both package and consumer),
    # production-code audits, and test-symbol leak probe on the consumer
    # binary built from production sources.
    deps_py = ROOT / ".agents" / "skills" / "odin-package-design" / "scripts" / "deps.py"
    run("deps-snapshot", [sys.executable, "-B", str(deps_py), str(PKG),
                         "--attribute", "raven_checked", "--attribute", "raven_wrap"])
    run("deps-consumer", [sys.executable, "-B", str(deps_py), str(PKG / "consumer"),
                          "--attribute", "raven_checked", "--attribute", "raven_wrap",
                          "--require", "odin/usage_snapshot",
                          "--require", "odin/usage_sources",
                          "--require", "odin/usage_snapshot/windows"])
    PROD_FORBIDDEN = ("core:testing", "context.temp_allocator", "core:os", "core:time", "core:sys")
    audit_bad = []
    for f in sorted(PKG.glob("*_test.odin")):
        first = f.read_text(encoding="utf-8").splitlines()[0].strip() if f.read_text(encoding="utf-8") else ""
        if first != "#+test":
            audit_bad.append(f"{f.name}: line 1 is not #+test")
    prod_files = [(f.name, f) for f in sorted(PKG.glob("*.odin"))
                  if not f.name.endswith("_test.odin")]
    prod_files += [(f"windows/{f.name}", f)
                   for f in sorted((PKG / "windows").glob("*.odin"))]
    for label, f in prod_files:
        text = f.read_text(encoding="utf-8")
        for needle in PROD_FORBIDDEN:
            if needle in text:
                audit_bad.append(f"{label}: production code contains {needle}")
    if audit_bad:
        print("CHECK FAILED: production audits:\n" + "\n".join(audit_bad), file=sys.stderr)
        FAILURES.append("production-audits")
    else:
        print("production audits: #+test lines ok, no testing/temp/os/time/sys in production code", flush=True)
    if consumer_bin.exists():
        blob = consumer_bin.read_bytes()
        for needle in (b"test_ag1_two_machine_conservation", b"test_pr1_pricing_vectors",
                       b"test_rf1_stepping_fail_alloc_and_stop_and_caps"):
            if needle in blob:
                print(f"CHECK FAILED: test symbol {needle!r} leaked into production consumer binary", file=sys.stderr)
                FAILURES.append("test-leak-probe")

    # 7b. Vendored-copy drift audit (test stage): windows/ must equal the
    # odin/usage_windows production sources with only @(raven_checked)
    # lines removed and header-comment lines in the first 20 lines of
    # scalar.odin adjusted (see windows/VENDORED.md). Any other drift --
    # including upstream fixes not yet re-vendored -- fails this stage.
    drift_bad = []
    upstream = ROOT / "odin" / "usage_windows"
    vendored = PKG / "windows"
    up_files = sorted(p.name for p in upstream.glob("*.odin") if not p.name.endswith("_test.odin"))
    ve_files = sorted(p.name for p in vendored.glob("*.odin"))
    if up_files != ve_files:
        drift_bad.append(f"file sets differ: upstream={up_files} vendored={ve_files}")
    for name in up_files:
        if name not in ve_files:
            continue
        # Strip @(raven_checked) lines upstream; drop the leading header
        # block (blank/comment lines before the first code line, after the
        # package clause) on both sides -- the vendored scalar header
        # paragraph differs in length -- then require exact equality.
        def normalized(lines):
            out = []
            in_header = True
            for ln in lines:
                if ln.strip() == "@(raven_checked)":
                    continue
                if in_header and (ln.strip() == "" or ln.strip().startswith("//")
                                  or ln.strip().startswith("package ")):
                    continue
                in_header = False
                out.append(ln)
            return out
        up_lines = normalized((upstream / name).read_text(encoding="utf-8").splitlines())
        ve_lines = normalized((vendored / name).read_text(encoding="utf-8").splitlines())
        if len(up_lines) != len(ve_lines):
            drift_bad.append(f"{name}: normalized line counts differ "
                             f"(upstream-stripped {len(up_lines)} vs vendored {len(ve_lines)})")
            continue
        for i, (a, b) in enumerate(zip(up_lines, ve_lines)):
            if a != b:
                drift_bad.append(f"{name}: drift at normalized line {i + 1}: upstream={a!r} vendored={b!r}")
                break
    if drift_bad:
        print("CHECK FAILED: vendored windows drift:\n" + "\n".join(drift_bad), file=sys.stderr)
        FAILURES.append("vendored-drift")
    else:
        print(f"vendored drift audit: {len(up_files)} production files match upstream "
              "modulo @(raven_checked) stripping + scalar header comment", flush=True)

    # 8. Mutant controls (each must be killed): ticket guard removed,
    # inclusive-end boundary, and an equal-generation mark mutant that
    # the replay driver must kill. Package-test mutants run in each planned
    # mode; the restored tree passes.
    def run_mutant(name, rel_file, needle, replacement, modes, also_replay=False):
        mut_root = SCRATCH / name
        (mut_root / "odin").mkdir(parents=True, exist_ok=True)
        # usage_windows is deliberately not copied: the vendored windows/
        # subpackage inside usage_snapshot must be self-sufficient here.
        for sub in ("usage_snapshot", "usage_sources"):
            shutil.copytree(ROOT / "odin" / sub, mut_root / "odin" / sub,
                            ignore=shutil.ignore_patterns("consumer", "bench", "tools"))
        target = mut_root / "odin" / "usage_snapshot" / rel_file
        text = target.read_text(encoding="utf-8")
        if text.count(needle) != 1:
            print(f"CHECK FAILED: mutant anchor for {name} not unique in {rel_file}", file=sys.stderr)
            FAILURES.append(f"mutant-anchor-{name}")
            return
        target.write_text(text.replace(needle, replacement), encoding="utf-8")
        for mode in modes:
            run(f"mutant-{name}-{mode}",
                [odin, "test", "odin/usage_snapshot", ATTR, *STRICT, f"-o:{mode}",
                 f"-out:{SCRATCH}/mutant-{name}-{mode}-bin"],
                expect="nonzero", cwd=mut_root)
        if also_replay:
            mbin = SCRATCH / f"mutant-{name}-replay-bin"
            ok_build, _ = run(f"mutant-{name}-build-replay",
                              [odin, "build", "odin/usage_snapshot/replay", ATTR, f"-out:{mbin}"],
                              cwd=mut_root)
            if ok_build:
                run(f"mutant-{name}-replay", [str(mbin)], expect="nonzero")

    run_mutant("ticket-guard", "build.odin",
               "if !ticket_may_publish(owner.has_pending, owner.pending_serial, ticket.serial)",
               "if false", check_modes.modes())
    run_mutant("inclusive-end", "view_helpers.odin",
               "return !W.instant_less(t, start) && W.instant_less(t, end)",
               "return !W.instant_less(t, start) && !W.instant_less(end, t)", check_modes.modes())
    run_mutant("mark-equal", "types.odin",
               "if new_gen == mark_gen {\n\t\treturn equal_same_bounds\n\t}",
               "if new_gen == mark_gen {\n\t\treturn true\n\t}", ("none",), also_replay=True)
    # Restored tree passes after mutant controls.
    run("odin-test-restored",
        [odin, "test", str(PKG), ATTR, *STRICT, "-o:none", f"-out:{SCRATCH}/test-restored"])

    if FAILURES:
        print(f"CHECK FAILED: {FAILURES} (logs under {SCRATCH.relative_to(ROOT)}/)", file=sys.stderr)
        return 1
    print(f"[ok] usage_snapshot check passed (logs under {SCRATCH.relative_to(ROOT)}/)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
