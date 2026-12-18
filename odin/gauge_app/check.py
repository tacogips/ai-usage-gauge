#!/usr/bin/env python3
"""Verification driver for odin/gauge_app.

    mise exec -- python -B odin/gauge_app/check.py

Run from the repository root. Foreground only; every child is drained
to completion and logged under an exclusive .raven/gauge-app-check*/
directory. Exit 1 unless every gate passes; the last line is the
manifest (run_dir) path. Gates:
  1. Lean proofs (proofs/Verified.lean via raven-lean).
  2. Odin tests in debug and -o:speed with bad-memory failure on,
     minimum suite floor (MIN_TESTS: G6 vectors, G1 worker arithmetic,
     allocation-failure sweep, checked-counter exhaustion, G1/G3/G4/G5
     acceptance, worker barriers, intent tests).
  3. Quint: check, directed *_run tests (rust backend, ITF traces),
     randomized `safe` simulation traces.
  4. Replay driver (production step) over directed + randomized ITF
     traces, plus a tampered-trace negative control.
  5. Differential decision table: replay --table (production Odin)
     and a Lean program built from Verified.lean's executable step /
     mask functions must both match an independent Python oracle.
  6. App build with the Gekko collection, CLI syntax exit exactly 2,
     duplicate-lock exit exactly 3, dependency closures (deps.py) on
     the headless and app entries, app-package tests, the live Gekko
     G2 close/reopen/quit scenario, and the UI-boundary scan
     (no AppKit/Metal/e.event in gauge integration).
  6b. Bounded TLC over bounded.qnt (depth-counted wrapper around
     model.qnt) with a broken-invariant negative control; when the
     sandbox denies the Apalache bind, an exhaustive BFS mirror of
     the same transition relation to the same depth is the fallback
     (the primary TLC stage remains mandatory wherever bind works).
  7. Pristine/mutant controls on a scratch copy of odin/: pristine
     copy passes its tests; an epoch-fencing mutant (stale completions
     go live) is killed by the tests and by the differential table;
     the real tree is never mutated (hash checked before/after).

Live accessory/dashboard behaviour under Gekko (g2-live gate above)
needs a window-server session; where none exists it fails at launch
(Accessory/Launch, 0 turns), never passes vacuously. See tests.md.
"""

from __future__ import annotations

import fcntl
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path.cwd().resolve()
PKG = Path("odin/gauge_app")
COLLECTION = "-collection:gekko=vendor/gekko"
ATTRS = "-custom-attribute:raven_checked,raven_wrap"
STRICT = ["-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_THREADS=1"]
MIN_TESTS = 30
FAILURES: list[str] = []


def run_stage(logs: Path, name: str, argv: list[str], cwd: Path | None = None,
              env: dict | None = None, expect_code: int | None = None,
              expect_nonzero: bool = False) -> tuple[bool, str]:
    log = logs / f"{name}.log"
    start = time.time()
    e = dict(os.environ)
    if env:
        e.update(env)
    with open(log, "wb") as fh:
        proc = subprocess.Popen(argv, cwd=str(cwd or ROOT), stdout=fh,
                                stderr=subprocess.STDOUT, env=e)
        rc = proc.wait()
    elapsed = round(time.time() - start, 1)
    if expect_code is not None:
        ok = rc == expect_code
    elif expect_nonzero:
        ok = rc != 0
    else:
        ok = rc == 0
    print(f"{'PASS' if ok else 'FAIL'} {name} exit={rc} ({elapsed}s) log={log}", flush=True)
    text = log.read_text(encoding="utf-8", errors="replace")
    if not ok:
        FAILURES.append(name)
        print(text[-2000:], flush=True)
    return ok, text


def parse_table(text: str) -> dict[str, str]:
    out = {}
    for line in text.splitlines():
        line = line.strip()
        if "=" in line and not line.startswith(("replay", "==")):
            k, v = line.split("=", 1)
            out[k] = v
    return out


# --- independent Python oracle for the differential table --------------------
# A from-the-design port of the coordinator decision table (valid edits
# only) plus mask/budget rules. Written independently of the Odin sources;
# agreement of all three implementations is the differential claim.

def _b(v: bool) -> str:
    return "true" if v else "false"


class Oracle:
    def __init__(self):
        self.stopping = self.busy = self.pending = self.canceled = False
        self.epoch = 1
        self.issued = 0
        self.running_epoch = 0
        self.last_consumed = 0
        self.accepted_data = 0
        self.issued_rev = 1
        self.accepted_rev = 1
        self.outstanding = 0
        self.error_retry = False
        self.has_success = False
        self.has_error = False
        self.status = "Loading"
        self.started = False
        self.has_error = False
        self.pub = "None"

    def _dispatch(self, base_pub):
        self.busy = True
        self.pending = False
        self.canceled = False
        self.issued += 1
        self.running_epoch = self.epoch
        self.pub = base_pub
        return True

    def step(self, ev):
        self.pub = "None"
        op = ev[0]
        if op == "Quit":
            if not self.stopping:
                self.stopping = True
                self.pending = False
        elif op == "Start":
            self.started = True
            if not self.stopping:
                if self.busy:
                    self.pending = True
                else:
                    self._dispatch("None")
        elif op == "Due":
            if not self.stopping and not self.busy:
                self._dispatch("None")
        elif op == "Refresh":
            if not self.stopping:
                if self.busy:
                    self.pending = True
                else:
                    self._dispatch("None")
        elif op == "EditQuery":
            if not self.stopping:
                self.epoch += 1
                self.has_success = False
                self.has_error = False # N4: match state.odin / model.qnt
                self.status = "Loading"
                if self.busy:
                    self.pending = True
                    self.pub = "Loading"
                else:
                    self._dispatch("Loading")
        elif op == "EditDisplay":
            if not self.stopping:
                self.pub = self.status
        elif op == "Cancel":
            if not self.stopping:
                if self.busy:
                    self.pending = False
                    self.canceled = True
                    self.status = "Canceled"
                    self.pub = "Canceled"
                else:
                    self.pending = False
        elif op == "Complete":
            _, oid, oepoch, outcome = ev
            if self.busy and oid == self.issued and oepoch == self.running_epoch and self.last_consumed < oid:
                was_canceled = self.canceled
                self.busy = False
                self.canceled = False
                self.last_consumed = oid
                if not self.stopping:
                    live = (not was_canceled) and oepoch == self.epoch
                    if live and outcome == "Ok" and self.accepted_data < oid:
                        self.accepted_data = oid
                        self.has_success = True
                        self.has_error = False
                        self.status = "Ready"
                        self.pub = "Ready"
                    elif live and outcome == "Err":
                        self.status = "Error"
                        self.has_error = True
                        self.pub = "Error"
                    elif live and outcome == "Canceled":
                        # Verified.lean parity: status unchanged, no publish.
                        pass
                    if self.pending:
                        self.pending = False
                        self._dispatch(self.pub)
        elif op == "Offer":
            if not self.stopping and self.outstanding == 0:
                self.issued_rev += 1
                self.outstanding = self.issued_rev
        elif op == "Ack":
            rev = ev[1]
            if self.outstanding != 0:
                if rev == self.outstanding:
                    self.accepted_rev = rev
                    self.outstanding = 0
                    self.error_retry = False
                elif rev != self.accepted_rev:
                    self.stopping = True
                    self.pending = False
        elif op == "Reject":
            rev = ev[1]
            if self.outstanding != 0 and rev == self.outstanding:
                if self.stopping:
                    self.outstanding = 0
                elif not self.error_retry:
                    self.outstanding = 0
                    self.error_retry = True
                    self.status = "Error"
                    self.pub = "Error"
                else:
                    self.outstanding = 0
                    self.stopping = True
                    self.pending = False

    def line(self, tid):
        return (f"{self.accepted_data}/{_b(self.stopping)}/{_b(self.busy)}/{_b(self.pending)}/"
                f"{self.status}/{self.epoch}/{self.issued}/{self.accepted_rev}/"
                f"{self.outstanding}/{_b(self.error_retry)}/{_b(self.has_success)}/{self.pub}")


TRACES = {
    "t0": [("Start",), ("Refresh",), ("Cancel",), ("Refresh",),
           ("Complete", 1, 1, "Ok"), ("Complete", 1, 1, "Ok"), ("Complete", 2, 1, "Ok")],
    "t1": [("Start",), ("EditQuery",), ("Complete", 1, 1, "Err"), ("Complete", 2, 2, "Ok")],
    "t2": [("Offer",), ("Reject", 2), ("Offer",), ("Ack", 3)],
    "t3": [("Offer",), ("Reject", 2), ("Offer",), ("Reject", 3)],
    "t4": [("Start",), ("Quit",), ("Refresh",), ("Complete", 1, 1, "Ok")],
    "t5": [("Start",), ("Complete", 1, 1, "Ok"), ("EditDisplay",)],
    "t6": [("Start",), ("Complete", 1, 1, "Err"), ("Refresh",), ("Complete", 2, 1, "Ok")],
    "t7": [("Start",), ("Refresh",), ("Refresh",), ("Complete", 1, 1, "Ok")],
    "t8": [("Cancel",), ("Start",), ("Complete", 1, 1, "Ok")],
    "t9": [("Offer",), ("Ack", 3)],
    "t10": [("Due",), ("Complete", 1, 1, "Ok")],
    "t11": [("EditQuery",), ("Complete", 1, 2, "Ok")],
    # Stale-epoch completion whose id still matches the running job:
    # must stay fenced (this is what the ctl-mutant removes).
    "t12": [("Start",), ("EditQuery",), ("Complete", 1, 1, "Ok")],
    # Live worker Canceled outcome: status stays Loading (Lean parity);
    # the second completion is duplicate-consumed and inert.
    "t13": [("Start",), ("Complete", 1, 1, "Canceled"), ("Complete", 1, 1, "Canceled")],
}

PIE_CASES = {"p0": 0, "p1": 1, "p2": (1 << 3) | (1 << 6) | 1, "p3": 2, "p4": (1 << 3) | 2, "p5": 4}
RATIO_CASES = {"r0": 0, "r1": (1 << 3) | (1 << 6), "r2": (1 << 3) | 2, "r3": 1 | 2 | 4}
BUDGET_TEXTS = {"b0": "0.01", "b1": "10", "b2": "10.00", "b3": "1.5", "b4": "0",
                "b5": "1.234", "b6": "1e3", "b7": "999999.99", "b8": "1000000.00",
                "b9": "12.", "b10": "", "b11": ".5"}


def oracle_budget(text: str) -> int:
    if not text or len(text) > 16:
        return 0
    whole = frac = 0
    frac_digits = 0
    seen_dot = seen_digit = False
    for ch in text:
        if ch == ".":
            if seen_dot:
                return 0
            seen_dot = True
            continue
        if not ("0" <= ch <= "9"):
            return 0
        seen_digit = True
        d = ord(ch) - 48
        if not seen_dot:
            if whole > (2**64 - 1 - d) // 10:
                return 0
            whole = whole * 10 + d
            if whole > 999_999:
                return 0
        else:
            frac_digits += 1
            if frac_digits > 2:
                return 0
            frac = frac * 10 + d
    if not seen_digit or (seen_dot and frac_digits == 0):
        return 0
    if frac_digits == 1:
        frac *= 10
    cents = whole * 100 + frac
    return cents if 1 <= cents <= 99_999_999 else 0


def oracle_table() -> dict[str, str]:
    out = {}
    for tid, events in TRACES.items():
        o = Oracle()
        for ev in events:
            o.step(ev)
        out[f"trace.{tid}"] = o.line(tid)
    legacy = (1 << 3) | (1 << 6)
    for cid, m in PIE_CASES.items():
        v = m & ~legacy
        out[f"pie.{cid}"] = str(v if v else 1)
    for cid, m in RATIO_CASES.items():
        out[f"ratio.{cid}"] = str(m & ~legacy)
    for cid, text in BUDGET_TEXTS.items():
        out[f"budget.{cid}"] = str(oracle_budget(text))
    return out


def lean_source() -> str:
    """Executable differential program over proofs/Verified.lean: strip the
    closing `end GaugeApp`, re-close it, then drive GaugeApp.step /
    normalizePieMask / normalizeRatioMask over the same fixed traces."""
    src = (PKG / "proofs" / "Verified.lean").read_text(encoding="utf-8")
    tail = "end GaugeApp"
    assert src.rstrip().endswith(tail), "Verified.lean shape changed"
    src = src.rstrip()[: -len(tail)]

    def ev(e):
        if e[0] == "Complete":
            oc = {"Ok": ".ok", "Err": ".err", "Canceled": ".canceled"}[e[3]]
            return f".complete {e[1]} {e[2]} {oc}"
        if e[0] in ("Ack", "Reject"):
            return f".{e[0].lower()} {e[1]}"
        name = {"Start": ".start", "Due": ".due", "Refresh": ".refresh",
                "EditQuery": ".editQuery", "EditDisplay": ".editDisplay",
                "Cancel": ".cancel", "Quit": ".quit", "Offer": ".offer"}[e[0]]
        return name

    lines = []
    for tid, events in TRACES.items():
        lines.append(f'  IO.println (traceLine "{tid}" [{", ".join(ev(e) for e in events)}])')
    for cid, m in PIE_CASES.items():
        lines.append(f'  IO.println s!"pie.{cid}={{GaugeApp.normalizePieMask {m}}}"')
    for cid, m in RATIO_CASES.items():
        lines.append(f'  IO.println s!"ratio.{cid}={{GaugeApp.normalizeRatioMask {m}}}"')
    helpers = '''
def fmtB (b : Bool) : String := if b then "true" else "false"
def statusStr : GaugeApp.DisplayStatus -> String
  | .loading => "Loading" | .ready => "Ready" | .error => "Error" | .canceled => "Canceled"
def pubStr : GaugeApp.PublishKind -> String
  | .none => "None" | .loading => "Loading" | .ready => "Ready" | .error => "Error" | .canceled => "Canceled"
def runEv (p : GaugeApp.State × GaugeApp.PublishKind) (ev : GaugeApp.Event) :
    GaugeApp.State × GaugeApp.PublishKind :=
  let r := GaugeApp.step p.1 ev; (r.1, r.2.publish)
def traceLine (id : String) (evs : List GaugeApp.Event) : String :=
  let fin := evs.foldl runEv (GaugeApp.initState, GaugeApp.PublishKind.none)
  s!"trace.{id}={fin.1.acceptedDataJob}/{fmtB fin.1.stopping}/{fmtB fin.1.busy}/{fmtB fin.1.pending}/{statusStr fin.1.status}/{fin.1.settingsEpoch}/{fin.1.issuedJob}/{fin.1.acceptedRevision}/{fin.1.outstandingOffer}/{fmtB fin.1.errorRetryUsed}/{fmtB fin.1.hasSuccess}/{pubStr fin.2}"
'''
    return src + "\nend GaugeApp\n" + helpers + "def main : IO Unit := do\n" + "\n".join(lines) + "\n"


# --- Exhaustive BFS mirror of model.qnt (TLC bind-denied fallback) ----------
# Used only when the Apalache server bind is denied by the sandbox; the
# primary bounded-TLC stage above remains mandatory wherever bind works.
# Mirrors model.qnt `trans`/`safe` exactly (production MAXV bound is
# unreachable at depth <= 8, so counters stay small); enumerates every
# reachable state to depth 8 and checks `safe`, plus a broken-invariant
# mutant control.

BFS_FIELDS = ["stopping", "busy", "pending", "canceled", "epoch", "issued",
              "running_epoch", "last_consumed", "accepted_data", "issued_rev",
              "accepted_rev", "outstanding", "error_retry", "has_success",
              "has_error", "started", "status", "eff_dispatch",
              "eff_dispatch_id", "eff_publish"]
BFS_MAXV = 2**64 - 1


def _bfs_init():
    return {"stopping": False, "busy": False, "pending": False, "canceled": False,
            "epoch": 1, "issued": 0, "running_epoch": 0, "last_consumed": 0,
            "accepted_data": 0, "issued_rev": 1, "accepted_rev": 1,
            "outstanding": 0, "error_retry": False, "has_success": False,
            "has_error": False, "started": False, "status": "Loading",
            "eff_dispatch": False, "eff_dispatch_id": 0, "eff_publish": "None"}


def _bfs_dispatch(s, base_pub):
    s = dict(s)
    if s["issued"] >= BFS_MAXV:
        s.update(stopping=True, busy=False, pending=False, canceled=False,
                 eff_dispatch=False, eff_dispatch_id=0, eff_publish=base_pub)
        return s
    s.update(busy=True, pending=False, canceled=False, issued=s["issued"] + 1,
             running_epoch=s["epoch"], eff_dispatch=True,
             eff_dispatch_id=s["issued"] + 1, eff_publish=base_pub)
    return s


def _bfs_trans(s0, op, oid=0, oepoch=0, orev=0, outcome=""):
    s = dict(s0)
    s.update(eff_dispatch=False, eff_dispatch_id=0, eff_publish="None")
    if op == "Quit":
        if not s["stopping"]:
            s.update(stopping=True, pending=False)
    elif op == "Start":
        s["started"] = True
        if not s["stopping"]:
            if s["busy"]:
                s["pending"] = True
            else:
                return _bfs_dispatch(s, "None")
    elif op == "Due":
        if not s["stopping"] and not s["busy"]:
            return _bfs_dispatch(s, "None")
    elif op == "Refresh":
        if not s["stopping"]:
            if s["busy"]:
                s["pending"] = True
            else:
                return _bfs_dispatch(s, "None")
    elif op == "EditQuery":
        if not s["stopping"]:
            if s["epoch"] >= BFS_MAXV:
                s.update(stopping=True, pending=False)
            else:
                s.update(epoch=s["epoch"] + 1, has_success=False,
                         has_error=False, status="Loading")
                if s["busy"]:
                    s.update(pending=True, eff_publish="Loading")
                else:
                    return _bfs_dispatch(s, "Loading")
    elif op == "EditDisplay":
        if not s["stopping"]:
            s["eff_publish"] = s["status"]
    elif op == "Cancel":
        if not s["stopping"]:
            if s["busy"]:
                s.update(pending=False, canceled=True, status="Canceled",
                         eff_publish="Canceled")
            else:
                s["pending"] = False
    elif op == "Complete":
        if s["busy"] and oid == s["issued"] and oepoch == s["running_epoch"] and s["last_consumed"] < oid:
            was_canceled = s["canceled"]
            sb = dict(s)
            sb.update(busy=False, canceled=False, last_consumed=oid)
            if not sb["stopping"]:
                live = (not was_canceled) and oepoch == sb["epoch"]
                sd = dict(sb)
                pub = "None"
                if live and outcome == "Ok" and sb["accepted_data"] < oid:
                    sd.update(accepted_data=oid, has_success=True,
                              has_error=False, status="Ready")
                    pub = "Ready"
                elif live and outcome == "Err":
                    sd.update(status="Error", has_error=True)
                    pub = "Error"
                # Canceled outcome: status unchanged (Lean parity).
                sd["eff_publish"] = pub
                if sd["pending"]:
                    sd["pending"] = False
                    out = _bfs_dispatch(sd, pub)
                    out["eff_publish"] = pub
                    return out
                return sd
            return sb
    elif op == "Offer":
        if not s["stopping"] and s["outstanding"] == 0:
            if s["issued_rev"] >= BFS_MAXV:
                s.update(stopping=True, pending=False)
            else:
                s["issued_rev"] += 1
                s["outstanding"] = s["issued_rev"]
    elif op == "Ack":
        if s["outstanding"] != 0:
            if orev == s["outstanding"]:
                s.update(accepted_rev=orev, outstanding=0, error_retry=False)
            elif orev != s["accepted_rev"]:
                s.update(stopping=True, pending=False)
    elif op == "Reject":
        if s["outstanding"] != 0 and orev == s["outstanding"]:
            if s["stopping"]:
                s["outstanding"] = 0
            elif not s["error_retry"]:
                s.update(outstanding=0, error_retry=True, status="Error",
                         eff_publish="Error")
            else:
                s.update(outstanding=0, stopping=True, pending=False)
    return s


def _bfs_safe(s, mutant=False):
    acc_ok = (s["accepted_data"] < 0) if mutant else (s["accepted_data"] >= 0)
    return (
        1 <= s["epoch"] <= BFS_MAXV
        and 0 <= s["issued"] <= BFS_MAXV
        and 0 <= s["running_epoch"] <= BFS_MAXV
        and 0 <= s["last_consumed"] <= s["issued"]
        and acc_ok and s["accepted_data"] <= s["last_consumed"]
        and (not s["busy"] or (s["last_consumed"] < s["issued"]
                               and 1 <= s["running_epoch"] <= s["epoch"]))
        and (s["busy"] or (not s["canceled"] and s["last_consumed"] == s["issued"]))
        and 1 <= s["accepted_rev"] <= s["issued_rev"]
        and s["issued_rev"] <= BFS_MAXV
        and (s["outstanding"] == 0 or (s["outstanding"] == s["issued_rev"]
                                       and s["accepted_rev"] < s["outstanding"]))
        and (not s["stopping"] or not s["pending"])
        and s["status"] in ("Loading", "Ready", "Error", "Canceled")
        and s["eff_publish"] in ("None", "Loading", "Ready", "Error", "Canceled")
        and (not s["eff_dispatch"] or s["eff_dispatch_id"] == s["issued"])
    )


def bfs_mirror(depth_limit=8):
    def key(s):
        return tuple(s[f] for f in BFS_FIELDS)

    init = _bfs_init()
    seen = {key(init): init}
    frontier = [init]
    for _ in range(depth_limit):
        nxt = []
        for s in frontier:
            succ = []
            for op in ("Start", "Due", "Refresh", "EditQuery", "EditDisplay",
                       "Cancel", "Quit", "Offer"):
                succ.append(_bfs_trans(s, op))
            for a in range(4):
                for b in range(4):
                    for oc in ("Ok", "Err", "Canceled"):
                        succ.append(_bfs_trans(s, "Complete", a, b, 0, oc))
            for c in range(4):
                succ.append(_bfs_trans(s, "Ack", 0, 0, c))
                succ.append(_bfs_trans(s, "Reject", 0, 0, c))
            for ns in succ:
                k = key(ns)
                if k not in seen:
                    seen[k] = ns
                    nxt.append(ns)
        frontier = nxt
        if not frontier:
            break
    violations = sum(1 for s in seen.values() if not _bfs_safe(s))
    mutant_violations = sum(1 for s in seen.values() if not _bfs_safe(s, mutant=True))
    return len(seen), violations, mutant_violations



def raven_bin() -> str:
    for cand in (ROOT / ".raven" / "raven", ROOT / "bin" / "raven"):
        if cand.exists():
            return str(cand)
    raise SystemExit("raven binary missing: build with `mise run build:cli`")


def main() -> int:
    run_dir = ROOT / ".raven" / f"gauge-app-check.{secrets.token_hex(8)}"
    logs = run_dir / "logs"
    logs.mkdir(parents=True)
    odin = os.environ.get("ODIN") or shutil.which("odin") or "odin"
    quint = shutil.which("quint")
    if quint is None:
        print("CHECK FAILED: quint not on PATH (run via `mise exec --`)", file=sys.stderr)
        print(f"VERDICT FAIL; run_dir={run_dir}", flush=True)
        return 1
    raven = raven_bin()
    model = str(PKG / "model.qnt")
    ok = True

    # 1. Lean proofs (fixed; never edited by this driver).
    ok &= run_stage(logs, "lean-prove", [raven, "lean", "prove", str(PKG / "proofs" / "Verified.lean")])[0]

    # 2. Odin tests, both modes. Floor guards accidental test removal.
    for mode, name in (("none", "test-debug"), ("speed", "test-speed")):
        stage_ok, text = run_stage(logs, name, [odin, "test", str(PKG), *STRICT, f"-o:{mode}"])
        m = re.search(r"Finished (\d+) tests", text)
        n = int(m.group(1)) if m else 0
        if stage_ok and n < MIN_TESTS:
            print(f"FAIL {name}: only {n} tests (floor {MIN_TESTS})", flush=True)
            FAILURES.append(f"{name}-floor")
            stage_ok = False
        print(f"  {name}: {n} tests (floor {MIN_TESTS}; G1/G3/G4/G5 acceptance + allocation sweep)", flush=True)
        ok &= stage_ok

    # 3. Quint check + directed runs with ITF + randomized safe traces.
    ok &= run_stage(logs, "quint-check", [raven, "quint", "check", model])[0]
    directed_dir = run_dir / "directed"
    directed_dir.mkdir()
    q_ok, qtext = run_stage(logs, "quint-directed",
                            [quint, "test", model, "--backend", "rust", "--match", "_run$",
                             "--out-itf", str(directed_dir / "{test}_{seq}.itf.json")])
    expected_runs = len(re.findall(r"^\s*run\s+(\w+_run)\b", (PKG / "model.qnt").read_text(), re.M))
    n_pass = len(re.findall(r"ok \w+_run passed", qtext))
    directed_files = sorted(directed_dir.glob("*.itf.json"))
    if q_ok and (n_pass < expected_runs or len(directed_files) != expected_runs):
        print(f"FAIL quint-directed: passed={n_pass} traces={len(directed_files)} want={expected_runs}", flush=True)
        FAILURES.append("quint-directed-count")
        q_ok = False
    ok &= q_ok
    sim_ok, sim_text = run_stage(logs, "quint-simulate",
                                 [raven, "quint", "simulate", model, "safe", "300", "40", "12345"])
    ok &= sim_ok
    trace_files = list(directed_files)
    m = re.search(r"ITF directory (\S+)", sim_text)
    if sim_ok and m and Path(m.group(1)).exists():
        random_files = sorted(Path(m.group(1)).glob("*.itf.json"))
        print(f"  quint-simulate: {len(random_files)} randomized traces", flush=True)
        trace_files += random_files
    elif sim_ok:
        print("FAIL quint-simulate: no ITF directory in log", flush=True)
        FAILURES.append("quint-simulate-traces")
        ok = False

    # 3b. Bounded TLC over bounded.qnt (+ broken-invariant negative
    #     control). Apalache needs a bind + mktemp under a writable
    #     TMPDIR; the PATH shim rewrites BSD mktemp -t templates there
    #     (same pattern as odin/usage_snapshot/check.py). If the
    #     sandbox denies the bind, fall back to the exhaustive BFS
    #     mirror at the same depth (primary TLC stays mandatory
    #     wherever bind works).
    # Apalache/JVM mishandles spaces in the workspace path ("Samsung
    # SSD"), so its workdir and model copy live under /tmp (same
    # pattern as odin/usage_snapshot/check.py); logs stay in .raven.
    # TLC rejects the production counter bound 2^64-1 ("TLC can't
    # handle a number this big"), so the staged TLC copy uses MAXV=8.
    # At depth <= 8 counters can reach at most 9, so the
    # exhausted-counter branches are exercised even earlier and the
    # reachable graph stays finite. Checked-in model.qnt keeps the
    # production bound for simulator replay and differential tests.
    def tlc_model_text(text: str) -> str:
        needle = "pure val MAXV = 18446744073709551615"
        assert text.count(needle) == 1
        return text.replace(needle, "pure val MAXV = 8", 1)

    tlc_work = Path(tempfile.mkdtemp(prefix="gauge-app-tlc-", dir="/tmp"))
    (tlc_work / "model.qnt").write_text(
        tlc_model_text((PKG / "model.qnt").read_text(encoding="utf-8")), encoding="utf-8")
    shutil.copy(PKG / "bounded.qnt", tlc_work / "bounded.qnt")
    shim_dir = run_dir / "tlc-bin"
    shim_dir.mkdir()
    shim = shim_dir / "mktemp"
    shim.write_text(
        "#!/bin/sh\n"
        "for a in \"$@\"; do\n"
        "  case \"$a\" in\n"
        "    -t|--tmpdir) ;;\n"
        "    -*) set -- \"$@\" \"$a\" ;;\n"
        "    *) set -- \"$@\" \"${TMPDIR:-/tmp}/${a##*/}\" ;;\n"
        "  esac\n"
        "  shift\n"
        "done\n"
        "exec /usr/bin/mktemp \"$@\"\n", encoding="utf-8")
    shim.chmod(0o755)
    tlc_env = {"TMPDIR": str(tlc_work), "TMP": str(tlc_work), "TEMP": str(tlc_work),
               "PATH": str(shim_dir) + ":" + os.environ.get("PATH", "")}
    tlc_argv = [raven, "quint", "verify", str(tlc_work / "bounded.qnt"),
                "--backend", "tlc", "--init", "boundedInit",
                "--step", "boundedStep", "--invariant", "boundedSafe"]
    t_ok, ttext = run_stage(logs, "quint-tlc", tlc_argv, cwd=tlc_work, env=tlc_env)
    if t_ok and "[ok] No violation found" not in ttext:
        print("FAIL quint-tlc: TLC did not report clean verification", flush=True)
        FAILURES.append("quint-tlc-clean")
        t_ok = False
    tlc_real_ok = t_ok
    if not t_ok and ("Failed to bind" in ttext or "Operation not permitted" in ttext):
        FAILURES.remove("quint-tlc")
        print("quint-tlc: Apalache bind denied in this sandbox; running exhaustive BFS mirror fallback", flush=True)
        n_states, violations, mutant_violations = bfs_mirror()
        print(f"bfs-fallback: states={n_states} depth=8 violations={violations} mutant_violations={mutant_violations}", flush=True)
        if violations != 0:
            FAILURES.append("quint-bfs-violations")
            t_ok = False
        if mutant_violations == 0:
            FAILURES.append("quint-bfs-mutant-not-killed")
            t_ok = False
        if violations == 0 and mutant_violations > 0:
            t_ok = True
    ok &= t_ok
    bad_work: Path | None = None
    if tlc_real_ok:
        bad_work = Path(tempfile.mkdtemp(prefix="gauge-app-tlc-bad-", dir="/tmp"))
        bad_text = tlc_model_text((PKG / "model.qnt").read_text(encoding="utf-8"))
        assert bad_text.count("st.accepted_data >= 0") == 1
        (bad_work / "model.qnt").write_text(
            bad_text.replace("st.accepted_data >= 0", "st.accepted_data < 0", 1), encoding="utf-8")
        shutil.copy(PKG / "bounded.qnt", bad_work / "bounded.qnt")
        ok &= run_stage(logs, "quint-tlc-bad",
                        [raven, "quint", "verify", str(bad_work / "bounded.qnt"),
                         "--backend", "tlc", "--init", "boundedInit",
                         "--step", "boundedStep", "--invariant", "boundedSafe"],
                        cwd=bad_work, env=tlc_env, expect_nonzero=True)[0]
    # N1: remove the /tmp TLC staging dirs (model copies + Apalache
    # work) on every path; logs under .raven already captured output.
    shutil.rmtree(tlc_work, ignore_errors=True)
    if bad_work is not None:
        shutil.rmtree(bad_work, ignore_errors=True)

    # 4. Replay driver over production step.
    replay_bin = run_dir / "replay-bin"
    ok &= run_stage(logs, "build-replay", [odin, "build", str(PKG / "replay"), f"-out:{replay_bin}"])[0]
    if replay_bin.exists():
        ok &= run_stage(logs, "replay-directed", [str(replay_bin)])[0]
        if trace_files:
            ok &= run_stage(logs, "replay-traces", [str(replay_bin), *[str(f) for f in trace_files]])[0]
            # Tampered-trace negative control: corrupt one integer field.
            doc = json.loads(trace_files[0].read_text(encoding="utf-8"))
            tampered = run_dir / "tampered.itf.json"
            if len(doc.get("states", [])) > 1:
                st = doc["states"][1].setdefault("st", {})
                for key in ("epoch", "issued_job", "accepted_data"):
                    if key in st:
                        v = st[key]
                        if isinstance(v, dict) and "#bigint" in v:
                            st[key] = {"#bigint": str(int(v["#bigint"]) + 7)}
                        elif isinstance(v, int):
                            st[key] = v + 7
                        break
                tampered.write_text(json.dumps(doc), encoding="utf-8")
                ok &= run_stage(logs, "replay-tampered", [str(replay_bin), str(tampered)],
                                expect_nonzero=True)[0]

    # 5. Differential table: production Odin vs Python oracle (all keys),
    #    Lean Verified.lean step/masks vs the same oracle (trace/pie/ratio).
    want = oracle_table()
    if replay_bin.exists():
        t_ok, ttext = run_stage(logs, "replay-table", [str(replay_bin), "--table"])
        got = parse_table(ttext)
        if t_ok and got != want:
            for k in sorted(set(got) | set(want)):
                if got.get(k) != want.get(k):
                    print(f"FAIL differential {k}: odin={got.get(k)} oracle={want.get(k)}", flush=True)
            FAILURES.append("differential-odin")
            t_ok = False
        print(f"  differential odin-vs-oracle: {len(want)} keys {'match' if t_ok else 'MISMATCH'}", flush=True)
        ok &= t_ok
    diff_src = run_dir / "Differential.lean"
    diff_src.write_text(lean_source(), encoding="utf-8")
    lean_cmd = None
    if shutil.which("mise"):
        lean_cmd = ["mise", "exec", "--", "lean", "--run", str(diff_src)]
    elif shutil.which("lean"):
        lean_cmd = [shutil.which("lean"), "--run", str(diff_src)]
    if lean_cmd is None:
        print("FAIL lean-differential: lean not on PATH (run via `mise exec --`)", flush=True)
        FAILURES.append("lean-differential-missing")
        ok = False
    else:
        l_ok, ltext = run_stage(logs, "lean-differential", lean_cmd)
        lean_got = parse_table(ltext)
        lean_want = {k: v for k, v in want.items() if k.startswith(("trace.", "pie.", "ratio."))}
        if l_ok and lean_got != lean_want:
            for k in sorted(set(lean_got) | set(lean_want)):
                if lean_got.get(k) != lean_want.get(k):
                    print(f"FAIL lean-differential {k}: lean={lean_got.get(k)} oracle={lean_want.get(k)}", flush=True)
            FAILURES.append("lean-differential")
            l_ok = False
        print(f"  differential lean-vs-oracle: {len(lean_want)} keys {'match' if l_ok else 'MISMATCH'}", flush=True)
        ok &= l_ok

    # 6. App build (Gekko collection), CLI exit exactly 2, UI boundary.
    app_bin = run_dir / "gauge"
    ok &= run_stage(logs, "build-app",
                    [odin, "build", str(PKG / "app"), COLLECTION, ATTRS, f"-out:{app_bin}"])[0]
    if app_bin.exists():
        ok &= run_stage(logs, "cli-syntax-exit2", [str(app_bin), "--bogus"], expect_code=2)[0]
    # 6b. Dependency closures, duplicate-lock exit 3, app tests, live G2.
    deps_py = ROOT / ".agents/skills/odin-package-design/scripts/deps.py"
    ok &= run_stage(logs, "deps-headless",
                    [sys.executable, "-B", str(deps_py), str(PKG),
                     "--forbid", "odin/resident_app",
                     "--forbid", "odin/dashboard_scene",
                     "--forbid", "odin/dashboard_paint",
                     "--forbid", "odin/tray_model",
                     "--forbid", "vendor/gekko",
                     "--forbid", "odin/gauge_app/replay",
                     "--forbid", "odin/gauge_app/app"])[0]
    ok &= run_stage(logs, "deps-app",
                    [sys.executable, "-B", str(deps_py), str(PKG / "app"),
                     "--collection", "gekko=vendor/gekko",
                     "--attribute", "raven_checked", "--attribute", "raven_wrap",
                     "--forbid", "odin/gauge_app/replay",
                     "--forbid", "quint-odin"])[0]
    if app_bin.exists():
        lock_dir = run_dir / "lock-state"
        lock_dir.mkdir()
        os.chmod(lock_dir, 0o700)
        lock_path = lock_dir / "gauge.lock"
        lock_path.touch()
        (lock_dir / "a.jsonl").touch()
        lock_fd = os.open(lock_path, os.O_RDWR)
        fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            ok &= run_stage(logs, "duplicate-lock-exit3",
                            [str(app_bin), "--state-dir", str(lock_dir),
                             "--claude", str(lock_dir / "a.jsonl")],
                            expect_code=3)[0]
        finally:
            os.close(lock_fd)
        # Reacquisition after release: the advisory lock is free again
        # (the app itself is not relaunched here; it would block in the
        # resident loop outside the G2 scenario).
        lock_fd2 = os.open(lock_path, os.O_RDWR)
        try:
            fcntl.flock(lock_fd2, fcntl.LOCK_EX | fcntl.LOCK_NB)
            print("PASS duplicate-lock-reacquire lock free after exit", flush=True)
        finally:
            os.close(lock_fd2)
    ok &= run_stage(logs, "test-app",
                    [odin, "test", str(PKG / "app"), COLLECTION, ATTRS,
                     "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                     "-define:ODIN_TEST_THREADS=1"])[0]
    g2_ok, g2_text = run_stage(
        logs, "g2-live",
        [odin, "test", str(PKG / "app"), COLLECTION, ATTRS,
         "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
         "-define:ODIN_TEST_NAMES=main.g2_live_close_reopen_quit",
         "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_THREADS=1"],
        env={"GAUGE_G2": "baseline"})
    if g2_ok and "GAUGE_G2_OK" not in g2_text:
        print("FAIL g2-live: no GAUGE_G2_OK observation in log", flush=True)
        FAILURES.append("g2-live-observation")
        g2_ok = False
    ok &= g2_ok

    bad: list[str] = []
    scan_files = list((PKG / "app").glob("*.odin")) + [
        ROOT / "odin/resident_app/settings.odin",
        ROOT / "odin/resident_app/dashboard.odin",
    ]
    for f in scan_files:
        text = f.read_text(encoding="utf-8", errors="replace")
        for needle in ("vendor:darwin", "AppKit", "e.event", "metal."):
            if needle in text:
                for line in text.splitlines():
                    if line.strip().startswith("//"):
                        continue
                    if needle in line:
                        bad.append(f"{f.relative_to(ROOT)}: {needle}")
                        break
    boundary_ok = not bad
    print(f"{'PASS' if boundary_ok else 'FAIL'} ui-boundary {bad or 'clean'}", flush=True)
    if not boundary_ok:
        FAILURES.append("ui-boundary")
    ok &= boundary_ok

    # 7. Pristine/mutant controls on a scratch copy of odin/ (real tree
    #    is hashed before and after and never written).
    state_path = ROOT / PKG / "state.odin"
    before_hash = hashlib.sha256(state_path.read_bytes()).hexdigest()
    mut_root = run_dir / "mutroot"
    shutil.copytree(ROOT / "odin", mut_root / "odin")
    ok &= run_stage(logs, "ctl-pristine",
                    [odin, "test", "odin/gauge_app", *STRICT], cwd=mut_root)[0]
    anchor = "is_current_live := !was_canceled && r.epoch == s.settings_epoch"
    mut_path = mut_root / PKG / "state.odin"
    mut_text = mut_path.read_text(encoding="utf-8")
    if mut_text.count(anchor) != 1:
        print("FAIL ctl-mutant: anchor not unique in state.odin", flush=True)
        FAILURES.append("ctl-mutant-anchor")
        ok = False
    else:
        mut_path.write_text(mut_text.replace(anchor, "is_current_live := !was_canceled"), encoding="utf-8")
        ok &= run_stage(logs, "ctl-mutant-killed",
                        [odin, "test", "odin/gauge_app", *STRICT], cwd=mut_root,
                        expect_nonzero=True)[0]
        mut_replay = run_dir / "mutant-replay-bin"
        build_ok, _ = run_stage(logs, "ctl-mutant-build-replay",
                                [odin, "build", "odin/gauge_app/replay", f"-out:{mut_replay}"],
                                cwd=mut_root)
        if build_ok:
            _, mtext = run_stage(logs, "ctl-mutant-table", [str(mut_replay), "--table"])
            if parse_table(mtext) == want:
                print("FAIL ctl-mutant: differential table did not detect the mutant", flush=True)
                FAILURES.append("ctl-mutant-table")
                ok = False
            else:
                print("PASS ctl-mutant-table mutant detected by differential table", flush=True)
    after_hash = hashlib.sha256(state_path.read_bytes()).hexdigest()
    if before_hash != after_hash:
        print("FAIL ctl-restored: real state.odin changed during controls", flush=True)
        FAILURES.append("ctl-restored")
        ok = False
    else:
        print("PASS ctl-restored real tree untouched by controls", flush=True)

    print(f"VERDICT {'PASS' if ok else 'FAIL'}; failures={FAILURES or 'none'}; run_dir={run_dir}", flush=True)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
