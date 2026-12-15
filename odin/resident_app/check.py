#!/usr/bin/env python3
"""Verification driver for odin/resident_app.

    mise exec -- python -B odin/resident_app/check.py

Run from the repository root. It never invokes `mise run test` (run that as a
separate repository gate) and never recurses into itself. Every stage is one
foreground child process whose stdout and stderr are drained to completion; a
timeout kills and reaps the child and fails the stage. All fresh logs, binaries,
traces and scratch live under an exclusive `.raven/resident-app.<nonce>/` (R).
Each Odin invocation gets its own ODIN_BUILD_ROOT=R/<stage>; scratch (TMPDIR) is
anchored in the hashed build directory of odin/resident_app inside that root.

Gates, in order:
  1. prerequisites     odin check of tray_host, tray_host/portable and the tray_host consumer
                       (a failure blocks every dependent stage, fails the run, and leaves the
                       independent policy / Lean / Quint / replay stages running)
  2. independent       policy tests, Lean proofs and vectors, Quint, replay
  3. dependent         vet/check, debug+speed tests, deps closure, consumer, native smoke
  4. negative controls only after every baseline passed

STATUS: UNVERIFIED. This driver was written in a session that could not execute
any tool. Its first real run may expose mistakes in the commands (quint output
naming, odin flags, raven lean arguments) as well as in the code under test.
Nothing here is evidence until a run directory with a PASS manifest exists.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import secrets
import signal
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path.cwd().resolve()
PKG = Path("odin/resident_app")
RAVEN = ROOT / ".raven"
STATUS = RAVEN / "resident-app-check.log"
COLLECTION = "-collection:gekko=vendor/gekko"
ATTRS = "-custom-attribute:raven_checked,raven_wrap"
TEST_FLAGS = [
    "-define:ODIN_TEST_INLINE=true",
    "-define:ODIN_TEST_TRACK_MEMORY=true",
    "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
    "-keep-executable",
]
LEAK_RE = re.compile(r"leak|bad free|double free|use after free|out of bounds|bad memory|panic|assertion failed", re.I)
MODES = (("debug", "-debug"), ("speed", "-o:speed"))

# Bare -vet also vets upstream quint-odin and dependency test files, which fail under the
# pinned compiler and are not editable here. Vet only the packages this directory owns.
VET = ["-vet", "-vet-packages:resident_app,policy,replay,api_test,main"]
POLICY_TESTS = ",".join(
    "policy." + n
    for n in (
        "open_close_release_cycle", "release_requires_claim_and_ended", "quit_cancels_pending_during_drain",
        "failed_preparation_needs_a_fresh_open", "exhausted_serial_quits", "hook_failure_closes_without_apply",
        "done_is_absorbing", "random_walk_invariants",
    )
)
INDEP_SETS = {
    "policy": {"odin/resident_app/policy"},
    "replay": {"odin/resident_app/replay", "odin/resident_app/policy", "quint-odin"},
}
APP_DIRS = {
    "odin/resident_app", "odin/resident_app/policy", "odin/tray_host", "odin/tray_host/portable",
    "odin/tray_model", "odin/dashboard_scene", "odin/dashboard_paint", "vendor/gekko/status_item",
    "vendor/gekko/scene_paint", "vendor/gekko/window",
}
# Verified transitive dependency directories (design-review.md note 2).
TRANSITIVE_DIRS = {
    "odin/dashboard_scene/state", "odin/usage_windows", "vendor/gekko/bridge", "vendor/gekko/gpu",
    "vendor/gekko/metal", "vendor/gekko/status_item/state", "vendor/gekko/text", "vendor/gekko/ui",
}
FORBIDDEN_IN_PRODUCTION = (
    "odin/resident_app/replay", "odin/resident_app/api_test", "quint-odin", "vendor/raven/quint-odin",
)
NEG_FORBID = {  # dir entries whose imports must never contain a subtree
    "policy": ["vendor/gekko", "quint-odin"],
    "resident_app": ["quint-odin"],
    "consumer": ["quint-odin"],
}


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def hashed_dir(build_root: Path, package: Path) -> Path:
    """H(P) = <ODIN_BUILD_ROOT>/<basename>-<sha256(realpath)[:12]>."""
    p = package.resolve()
    return build_root / f"{p.name}-{hashlib.sha256(os.fsencode(p)).hexdigest()[:12]}"


class Run:
    def __init__(self) -> None:
        RAVEN.mkdir(exist_ok=True)
        self.R = RAVEN / f"resident-app.{secrets.token_hex(8)}"
        self.R.mkdir()  # exclusive: raises when it exists
        (self.R / "logs").mkdir()
        self.stages: list[dict] = []
        self.problems: list[str] = []
        self.started = time.time()
        self.tools: dict[str, str] = {}
        self.write_manifest("running")

    # ---- manifest (atomic) -------------------------------------------------
    def write_manifest(self, verdict: str) -> None:
        body = {
            "verdict": verdict,
            "run_dir": str(self.R),
            "elapsed": round(time.time() - self.started, 1),
            "tools": self.tools,
            "problems": sorted(set(self.problems)),
            "stages": self.stages,
        }
        for target in (self.R / "manifest.json", STATUS):
            tmp = target.with_suffix(target.suffix + ".tmp")
            tmp.write_text(json.dumps(body, indent=2) + "\n", encoding="utf-8")
            os.replace(tmp, target)

    def problem(self, msg: str) -> None:
        self.problems.append(msg)
        print(f"  ! {msg}", flush=True)

    # ---- one stage ------------------------------------------------------------
    def env_for(self, name: str, extra: dict | None = None) -> dict:
        build_root = self.R / name
        scratch = hashed_dir(build_root, ROOT / PKG)
        scratch.mkdir(parents=True, exist_ok=True)
        env = dict(os.environ)
        env.update({"ODIN_BUILD_ROOT": str(build_root), "TMPDIR": str(scratch), "TMP": str(scratch), "TEMP": str(scratch)})
        env.update(extra or {})
        return env

    def stage(
        self,
        name: str,
        argv: list[str],
        *,
        cwd: Path | None = None,
        env: dict | None = None,
        expect: int = 0,
        match: str | None = None,
        forbid: str | None = None,
        leak_scan: bool = False,
        timeout: int = 1800,
        artifacts: list[Path] | None = None,
    ) -> tuple[bool, str]:
        """Run one foreground child. `expect` nonzero marks a negative control."""
        log = self.R / "logs" / f"{name}.log"
        full_env = self.env_for(name, env)
        t0 = time.time()
        timed_out = False
        try:
            proc = subprocess.Popen(
                argv, cwd=cwd or ROOT, env=full_env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                text=True, errors="replace", start_new_session=True,
            )
            try:
                out, _ = proc.communicate(timeout=timeout)
            except subprocess.TimeoutExpired:
                timed_out = True
                # Quint starts TLC in a JVM. Terminate the private process group
                # so a timeout cannot orphan the model checker or its pipes.
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                out, _ = proc.communicate()  # reap and drain
                out = (out or "") + "\n[TIMEOUT]"
            rc = proc.returncode
        except OSError as ex:
            rc, out = -9998, f"cannot execute: {ex}"
        out = out or ""
        ok = rc == expect and not timed_out
        why = ""
        if ok and match and not re.search(match, out, re.M):
            ok, why = False, f"missing expected output /{match}/"
        if ok and forbid and re.search(forbid, out, re.M):
            ok, why = False, f"forbidden output /{forbid}/"
        if ok and leak_scan and expect == 0 and LEAK_RE.search(out):
            ok, why = False, "memory or panic diagnostic in output"
        if not ok and not why:
            why = "timeout" if timed_out else f"exit {rc}, expected {expect}"
        log.write_text(
            f"$ {' '.join(map(str, argv))}\n# cwd={cwd or ROOT}\n{out}\n[exit {rc}]\n[{'ok' if ok else 'FAIL: ' + why}]\nEND-OF-LOG\n",
            encoding="utf-8",
        )
        rec = {
            "stage": name, "argv": [str(a) for a in argv], "cwd": str(cwd or ROOT), "exit": rc,
            "expected_exit": expect, "timeout": timed_out, "timeout_s": timeout, "ok": ok, "why": why,
            "secs": round(time.time() - t0, 1), "log": str(log), "log_sha256": sha256_file(log),
            "artifacts": {str(a): sha256_file(a) for a in (artifacts or []) if a.is_file()},
        }
        self.stages.append(rec)
        print(f"[{'ok' if ok else 'FAIL'}] {name} (exit {rc}, {rec['secs']}s) {log}", flush=True)
        self.write_manifest("running")
        return ok, out

    # ---- odin wrappers ---------------------------------------------------------
    def odin_build(self, name: str, package: Path, opt: str, extra: list[str] | None = None, **kw) -> tuple[bool, Path]:
        argv = [sys.executable, "-B", "scripts/odin-build.py", "build", str(package), COLLECTION, ATTRS, *VET, opt, *(extra or [])]
        exe = hashed_dir(self.R / name, ROOT / package) / package.name
        ok, _ = self.stage(name, argv, artifacts=[exe], **kw)
        return ok and exe.is_file(), exe

    def odin_test(self, name: str, package: Path, opt: str, names: str, *, define: list[str] | None = None,
                  extra: list[str] | None = None, env: dict | None = None, expect: int = 0, match: str | None = None,
                  vet: bool = True, **kw) -> tuple[bool, str, Path]:
        argv = [sys.executable, "-B", "scripts/odin-build.py", "test", str(package), COLLECTION, ATTRS, opt,
                f"-define:ODIN_TEST_NAMES={names}", *TEST_FLAGS, *(define or []), *(extra or [])]
        if vet:
            argv += VET
        exe = hashed_dir(self.R / name, ROOT / package) / f"{package.name}-test"
        ok, out = self.stage(name, argv, env=env, expect=expect, match=match, leak_scan=True, artifacts=[exe], **kw)
        return ok, out, exe


def mirror(run: Run, name: str) -> Path:
    """Source mirror for CWD-sensitive tools: real directories, no escaping links."""
    dest = hashed_dir(run.R / name, ROOT / PKG) / "mirror"
    dest.mkdir(parents=True)
    skip = shutil.ignore_patterns(".git", ".raven", "__pycache__", "node_modules", ".builds", "_apalache-out")
    for entry in ("odin", "vendor", "quint-odin", "scripts", "cli", "tests", ".agents", "lean-odin", "bin"):
        src = ROOT / entry
        if src.is_dir():
            shutil.copytree(src, dest / entry, ignore=skip, symlinks=True, ignore_dangling_symlinks=True)
    for f in ("mise.toml", "mise.lock", ".mise.toml"):
        if (ROOT / f).is_file():
            shutil.copy2(ROOT / f, dest / f)
    (dest / ".raven").mkdir()
    for link in dest.rglob("*"):
        if link.is_symlink():
            target = link.resolve()
            if dest not in target.parents and target != dest:
                run.problem(f"mirror contains escaping link {link} -> {target}")
    for rel in ("odin/resident_app/check.py", "odin/resident_app/policy/transition.odin", "scripts/odin-build.py"):
        if sha256_file(ROOT / rel) != sha256_file(dest / rel):
            run.problem(f"mirror input hash differs: {rel}")
    return dest


def deps_set(report: Path) -> set[str]:
    sources = json.loads(report.read_text())["source_files"]
    out = set()
    for f in sources:
        p = Path(f).resolve().parent
        try:
            out.add(str(p.relative_to(ROOT)))
        except ValueError:
            # The Odin toolchain's own base/core packages (runtime is implicit in every
            # build) are not repository dependencies; anything else outside the tree is kept
            # so that it still fails the closure comparison.
            if p.name == "runtime" and p.parent.name == "base":
                continue
            if any(part == "installs" for part in p.parts) and "odin" in p.parts and (
                    "core" in p.parts or "vendor" in p.parts or "base" in p.parts):
                # Odin toolchain core:/vendor:/base: packages (e.g. .../installs/odin/<ver>/core/fmt).
                continue
            out.add(str(p))
    return out


def check_closure(run: Run, label: str, got: set[str], required: set[str], exact: bool, extra_ok: set[str] = frozenset()) -> None:
    if exact and got != required:
        run.problem(f"{label}: closure {sorted(got)} != {sorted(required)}")
    if not exact:
        missing = required - got
        unexpected = got - required - extra_ok
        if missing:
            run.problem(f"{label}: missing directories {sorted(missing)}")
        if unexpected:
            run.problem(f"{label}: unexpected directories {sorted(unexpected)}")
    for bad in FORBIDDEN_IN_PRODUCTION:
        if label in ("policy", "resident_app", "consumer") and any(d == bad or d.startswith(bad + "/") for d in got):
            run.problem(f"{label}: production closure includes {bad}")


# ---- native evidence ------------------------------------------------------------------

KV = re.compile(r"(\w+)=(\S+)")


def kv(line: str) -> dict[str, str]:
    return dict(KV.findall(line))


def verify_native(case: str, log: str) -> list[str]:
    """Pure function over a smoke log; returns problems. Used for real runs and controls."""
    p: list[str] = []
    lines = [l for l in log.splitlines() if l.startswith("EVIDENCE ") or l.startswith("SMOKE_")]
    if "SMOKE_END" not in log:
        p.append("log truncated: missing SMOKE_END")
    if not log.rstrip().endswith("END-OF-LOG") and "[exit " not in log:
        p.append("log incomplete: no exit trailer")
    if re.search(r"(?i)\bleak(ed)?\b|bad free|panic", log):
        p.append("memory or panic diagnostic present")
    res = [l for l in lines if l.startswith("SMOKE_RESULT")]
    if len(res) != 1:
        return p + [f"expected exactly one SMOKE_RESULT, got {len(res)}"]
    r = kv(res[0])
    for key, want in (("cleanup_complete", "true"), ("timed_out", "false"), ("attaches", "1"), ("detach_attempts", "1"),
                      ("opens", "2"), ("ended", "2"), ("serial", "2"), ("released", "2")):
        if r.get(key) != want:
            p.append(f"SMOKE_RESULT {key}={r.get(key)}, want {want}")
    inj = [l for l in lines if "source=injected" in l]
    if not inj:
        p.append("no injected-input evidence labelled source=injected")
    unlabeled = [l for l in lines if re.search(r"command=|replacement|refusal", l) and "source=injected" not in l]
    if unlabeled:
        p.append("injected input not labelled: " + unlabeled[0])
    native = [l for l in lines if "source=native" in l or "source=driver" in l]
    attach = [kv(l) for l in native if " attach " in l]
    if len(attach) != 1:
        p.append(f"want exactly one real attach, got {len(attach)}")
    pumps = [l for l in native if " pump phase=Idle" in l]
    polls = [l for l in native if " poll " in l]
    if not pumps or not polls:
        p.append("no successful idle pump and real poll observed")
    ended = [kv(l) for l in lines if "source=driver ended" in l]
    if [e.get("attempt") for e in ended] != ["1", "2"]:
        p.append(f"Ended attempts {[e.get('attempt') for e in ended]}, want distinct ['1','2']")

    def settled_frame(l: str, attempt: str) -> bool:
        d = kv(l)
        try:
            return (d["attempt"] == attempt and d["phase"] == "Live" and int(d["draw_seq"]) > 0 and d["gpu_valid"] == "true"
                    and d["settled"] == "true" and int(d["completed"]) > 0 and d["submitted"] == d["finished"] == d["completed"]
                    and d["failed"] == "0")
        except (KeyError, ValueError):
            return False

    if case == "baseline":
        live1 = [l for l in lines if " live1 " in l]
        live2 = [l for l in lines if " live2 " in l]
        if not any(settled_frame(l, "1") for l in live1):
            p.append("no completed settled frame for attempt 1")
        if not any(settled_frame(l, "2") for l in live2):
            p.append("no completed settled frame for attempt 2")
        if any(e.get("failure") != "None" for e in ended) or [e.get("reason") for e in ended][0:1] != ["Requested"]:
            p.append("baseline Ended results are not clean (attempt 1 must be Requested)")
        if ended and (ended[0].get("close_calls") != "1" or ended[0].get("accepted_inits") != "1"):
            p.append("attempt 1 did not record one accepted init and one accepted close")
        idle = [kv(l) for l in lines if " idle_after_close " in l]
        if not idle or idle[0].get("draw_seq") != "0":
            p.append("draw observed while idle after close")
        # The first update prepares a detached item. Only attach and the
        # subsequent replacement have native installed tokens.
        updates = [kv(l) for l in native if " update " in l]
        if (len(updates) != 2 or updates[0].get("committed") != "false"
                or updates[0].get("disposition") != "Accepted"):
            p.append("expected a detached initial update followed by one replacement")
        initial = attach[0] if attach else {}
        changed = updates[-1] if updates else {}
        try:
            replaced = (changed["committed"] == "true" and changed["disposition"] == "Accepted"
                        and changed["phase"] == "Idle"
                        and int(changed["installed_revision"]) > int(initial["revision"]) > 0
                        and int(changed["lifetime"]) == int(initial["lifetime"]) > 0
                        and int(changed["slot"]) == int(initial["slot"]))
        except (KeyError, ValueError):
            replaced = False
        if not replaced:
            p.append("replacement must advance the installed revision of the same status item")
        if not any(kv(l).get("accepted") == kv(l).get("applied") == "2" and settled_frame(l, "2")
                   for l in live2):
            p.append("attempt 2 did not render the accepted replacement")
        order = ["command=Open attempt=0", "live1", "command=Open attempt=1 (duplicate)", "command=Close attempt=1",
                 "idle_after_close", "replacement revision=2", "source=native update disposition=Accepted committed=true", "idle_after_update", "command=Open attempt=1 (reopen)", "live2", "command=Quit"]
        pos = -1
        for tag in order:
            nxt = next((i for i, l in enumerate(lines) if tag in l and i > pos), None)
            if nxt is None:
                p.append(f"missing or out-of-order evidence: {tag}")
                break
            pos = nxt
        if r.get("severity") != "Clean":
            p.append(f"baseline severity {r.get('severity')}")
    else:
        if not any("refusal host_on_init" in l and "source=injected" in l for l in lines):
            p.append("refusal not labelled as injected")
        if not ended or ended[0].get("failure") != "Init_Rejected":
            p.append("recovery: first attempt did not end with the Init_Rejected failure")
        elif (ended[0].get("init_calls"), ended[0].get("accepted_inits"), ended[0].get("draw_calls"), ended[0].get("close_calls")) != ("1", "0", "0", "0"):
            p.append("recovery: first attempt must have one init, no accepted init, no frame, no close")
        if any(" live" in l and "attempt=1 " in l for l in lines if "source=native" in l and "recovered" not in l):
            p.append("recovery: attempt 1 reached Live")
        rec = [l for l in lines if " live_recovered " in l]
        if not any(settled_frame(l, "2") for l in rec):
            p.append("recovery: no completed settled frame for attempt 2")
        if len(ended) > 1 and ended[1].get("failure") != "None":
            p.append("recovery: second attempt ended with a failure")
        if r.get("severity") != "Recovered" or r.get("first_error") != "Window":
            p.append(f"recovery: severity/first_error {r.get('severity')}/{r.get('first_error')}, want Recovered/Window")
    return p


# ---- main -------------------------------------------------------------------------------

def main() -> int:
    if not (ROOT / "mise.toml").exists() or not (ROOT / PKG).is_dir():
        print("CHECK FAILED: run from the repository root", file=sys.stderr)
        return 2
    run = Run()
    before = {str(p): sha256_file(p) for p in sorted((ROOT / PKG).rglob("*")) if p.is_file() and "__pycache__" not in p.parts}
    for tool in ("odin", "quint", "mise", "python3"):
        if shutil.which(tool) is None:
            run.problem(f"missing tool on PATH: {tool} (run via mise exec --)")
    if run.problems:
        return finish(run, before)
    ver = {}
    for tool, argv in (("odin", ["odin", "version"]), ("quint", ["quint", "--version"]), ("mise", ["mise", "--version"])):
        r = subprocess.run(argv, capture_output=True, text=True, timeout=60)
        ver[tool] = (r.stdout + r.stderr).strip()
    lw = subprocess.run(["mise", "where", "github:leanprover/lean4"], capture_output=True, text=True, timeout=60)
    L = Path(lw.stdout.strip()) if lw.returncode == 0 and lw.stdout.strip() else None
    if L is None or not (L / "bin" / "lean").is_file():
        run.problem("lean not found via `mise where github:leanprover/lean4`")
        return finish(run, before)
    lean = L / "bin" / "lean"
    lv = subprocess.run([str(lean), "--version"], capture_output=True, text=True, timeout=60).stdout.strip()
    ver["lean"] = lv
    run.tools = ver
    if "4.36.0" not in lv:
        run.problem(f"lean version {lv!r} is not 4.36.0")
    if "709b1cf" not in ver["odin"]:
        run.problem(f"odin version {ver['odin']!r} does not report the pinned nightly 709b1cf")
    lenv = {"PATH": str(L / "bin") + os.pathsep + os.environ["PATH"], "RAVEN_TOOL_LEAN": str(lean), "LEAN_PATH": ""}

    required = [
        "policy/transition.odin", "policy/transition_test.odin", "types.odin", "admit.odin", "app.odin", "tray.odin",
        "dashboard.odin", "tray_test.odin", "native_smoke_test.odin", "consumer/main.odin", "api_test/public_test.odin",
        "replay/replay_test.odin", "proofs/Verified.lean", "proofs/Eval.lean", "model/resident.qnt", "design.md",
        "design-review.md", "implementation.md", "ownership.md",
    ]
    for rel in required:
        if not (ROOT / PKG / rel).is_file():
            run.problem(f"required file missing: {PKG / rel}")
    for path in (ROOT / PKG).rglob("*_test.odin"):
        if path.read_text(encoding="utf-8").split("\n", 1)[0].strip() != "#+test":
            run.problem(f"test-only file without first-line #+test: {path}")
    for path in (ROOT / PKG / "replay").glob("*.odin"):
        if path.read_text(encoding="utf-8").split("\n", 1)[0].strip() != "#+test":
            run.problem(f"replay file without first-line #+test: {path}")
    if run.problems:
        return finish(run, before)

    # 1. Prerequisites. A failure blocks the dependent stages below but not the independent ones.
    pre_ok = True
    for name, pkg in (("pre-tray-host", "odin/tray_host"), ("pre-tray-host-portable", "odin/tray_host/portable")):
        ok, _ = run.stage(name, ["odin", "check", pkg, "-no-entry-point", COLLECTION, ATTRS])
        pre_ok &= ok
    ok, _ = run.stage("pre-tray-host-consumer", [sys.executable, "-B", "scripts/odin-build.py", "build", "odin/tray_host/consumer", COLLECTION, ATTRS])
    pre_ok &= ok
    if not pre_ok:
        run.problem("prerequisite gate failed: odin/tray_host does not compile; dependent stages are blocked (coordinator action)")

    # 2a. Policy tests (independent of tray_host).
    for mode, opt in MODES:
        run.odin_test(f"test-policy-{mode}", PKG / "policy", opt, POLICY_TESTS, extra=[], match=None)

    # 2b. Lean: prove, olean, audit, vectors.
    mir = mirror(run, "mirror")
    mise_env = run.env_for("mirror")
    mise_env.update(lenv)
    mise_env["RAVEN_BUILD_ROOT"] = str(run.R / "mirror" / "raven-build")
    ok_raven, _ = run.stage("raven-build", ["mise", "run", "build:port-raven"], cwd=mir, env=mise_env)
    vectors_path = run.R / "vectors.txt"
    if ok_raven:
        raven = mir / ".raven" / "raven"
        proofs = mir / PKG / "proofs"
        olean = run.R / "olean"
        olean.mkdir()
        lenv2 = dict(lenv)
        lenv2.update({"RAVEN_LEAN_SRC": str(proofs), "RAVEN_LEAN_OLEAN": str(olean), "RAVEN_LEAN_OUT": str(run.R / "lean-out")})
        run.stage("lean-prove", [str(raven), "lean", "prove", str(proofs / "Verified.lean")], cwd=mir, env=lenv2)
        ok_ol, _ = run.stage("lean-olean", [str(raven), "lean", "olean", str(proofs / "Verified.lean")], cwd=mir, env=lenv2)
        run.stage("lean-audit", [sys.executable, "-B", "lean-odin/audit_axioms.py", "axioms", str(PKG / "proofs" / "Verified.lean")],
                  cwd=mir, env=lenv, match=r"^axiom audit ok: .* [1-9]\d* theorems")
        if ok_ol and (olean / "Verified.olean").is_file():
            ev = dict(lenv)
            ev["LEAN_PATH"] = str(olean)
            ok_v, out = run.stage("lean-vectors", [str(lean), "-DwarningAsError=true", "--run", str(PKG / "proofs" / "Eval.lean")],
                                  cwd=mir, env=ev, match=r"^end \d+$", timeout=3000)
            if ok_v:
                body = "\n".join(l for l in out.splitlines() if l.startswith(("resident-vectors", "V ", "end ")))
                vectors_path.write_text(body + "\n", encoding="utf-8")
        else:
            run.problem("Verified.olean missing at the module root")
    ui_ok, _ = run.stage("ui-boundary", [sys.executable, "-B", "tests/ui_boundary.py"], cwd=mir)

    # 2c. Quint: typecheck, directed, random, near, TLC. Scratch HOME with copied runtimes.
    model = ROOT / PKG / "model" / "resident.qnt"
    qhome = run.R / "quint-home"
    (qhome / ".quint").mkdir(parents=True)
    real_q = Path(os.path.expanduser("~")) / ".quint"
    for sub in ("rust-evaluator-v0.8.0", "apalache-dist-0.62.4"):
        if (real_q / sub).is_dir():
            shutil.copytree(real_q / sub, qhome / ".quint" / sub, symlinks=True)
        else:
            run.problem(f"preinstalled quint runtime missing: {real_q / sub}")
    qenv = {"HOME": str(qhome), "JAVA_TOOL_OPTIONS": f'-Duser.home="{qhome}" -Djava.io.tmpdir="{qhome}"'}
    traces = run.R / "traces"
    for sub in ("directed", "directed-near", "seed7", "seed20261216", "near"):
        (traces / sub).mkdir(parents=True)
    qwork = {s: run.R / "qwork" / s for s in ("tc", "dir", "dirn", "r7", "r2026", "near", "tlc")}
    for d in qwork.values():
        d.mkdir(parents=True)
    run.stage("quint-typecheck", ["quint", "typecheck", str(model)], cwd=qwork["tc"], env=qenv)
    run.stage("quint-directed", ["quint", "test", str(model), "--main", "resident_normal", "--backend", "rust", "--match", ".*Test$",
                                 f"--out-itf={traces}/directed/{{test}}.itf.json"], cwd=qwork["dir"], env=qenv, match=r"[1-9]\d* passing")
    run.stage("quint-directed-near", ["quint", "test", str(model), "--main", "resident_near", "--backend", "rust", "--match", "nearLimitTest",
                                      f"--out-itf={traces}/directed-near/{{test}}.itf.json"], cwd=qwork["dirn"], env=qenv, match=r"[1-9]\d* passing")
    for seed, sub, w in ((7, "seed7", "r7"), (20261216, "seed20261216", "r2026")):
        run.stage(f"quint-random-{seed}", ["quint", "run", str(model), "--main", "resident_normal", "--backend", "rust", "--invariant", "safe",
                                           "--max-samples", "100", "--max-steps", "60", "--n-traces", "5", "--seed", str(seed),
                                           f"--out-itf={traces}/{sub}/random_{{seq}}.itf.json"], cwd=qwork[w], env=qenv)
    run.stage("quint-random-near", ["quint", "run", str(model), "--main", "resident_near", "--backend", "rust", "--invariant", "safe",
                                    "--init", "nearInit", "--max-samples", "100", "--max-steps", "40", "--n-traces", "5", "--seed", "7",
                                    f"--out-itf={traces}/near/near_{{seq}}.itf.json"], cwd=qwork["near"], env=qenv)
    run.stage("quint-tlc-near", ["quint", "verify", str(model), "--main", "resident_near", "--backend", "tlc", "--init", "nearInit",
                                 "--step", "tlcStep", "--invariant", "safe", "--max-steps", "12"], cwd=qwork["tlc"], env=qenv, timeout=3000,
                                 match=r"(?s)Model checking completed\. No error has been found\..*?\n[1-9][0-9,]* states generated, [1-9][0-9,]* distinct states found, 0 states left on queue\.\s+The depth of the complete state graph search is (?:1[2-9]|[2-9][0-9]|[1-9][0-9]{2,})\..*?\[ok\] No violation found")
    directed = sorted((traces / "directed").glob("*.itf.json"))
    needed = {"lifecycleTest", "staleRejectTest", "coalesceTest", "delayedDrainTest", "failedPreparationTest",
              "rejectedInitRecoveryTest", "committedBehindResyncTest", "quitDuringDrainTest", "detachFailureTest", "hookFailureClosesTest"}
    have = {p.name.split("::")[-1].split(".")[0] for p in directed}
    if needed - have:
        run.problem(f"missing directed traces: {sorted(needed - have)}")
    for sub, count in (("seed7", 5), ("seed20261216", 5), ("near", 5)):
        got = len(list((traces / sub).glob("*.itf.json")))
        if got != count:
            run.problem(f"{sub}: expected {count} random traces, got {got}")
    itf_lines = [("attached " if p.name.endswith("::nearLimitTest.itf.json") else "normal ") + str(p) for p in directed]
    itf_lines += [f"normal {p}" for p in sorted((traces / "seed7").glob("*.json")) + sorted((traces / "seed20261216").glob("*.json"))]
    itf_lines += [f"near {p}" for p in sorted((traces / "directed-near").glob("*.json")) + sorted((traces / "near").glob("*.json"))]
    itf_manifest = run.R / "itf-manifest.txt"
    itf_manifest.write_text("\n".join(itf_lines) + "\n", encoding="utf-8")
    vec_manifest = run.R / "vector-manifest.txt"
    vec_manifest.write_text(f"{vectors_path}\n", encoding="utf-8")

    # 2d. Replay of Lean vectors and Quint ITF against production policy.
    replay_names = "replay.replay_lean_vectors,replay.replay_quint_itf"
    renv = {"RESIDENT_ITF_MANIFEST": str(itf_manifest), "RESIDENT_VECTOR_MANIFEST": str(vec_manifest)}
    replay_ok = vectors_path.is_file() and bool(itf_lines)
    deps_file = run.R / "deps-replay.json"
    ok_rep = False
    if replay_ok:
        ok_rep, out, _ = run.odin_test("replay", PKG / "replay", "-debug", replay_names, env=renv,
                                       extra=["-export-dependencies:json", f"-export-dependencies-file:{deps_file}"],
                                       match=r"replay-vectors ok cases=[1-9]\d*[\s\S]*replay-itf ok traces=[1-9]\d* steps=[1-9]\d*")
        if deps_file.is_file():
            check_closure(run, "replay", deps_set(deps_file), INDEP_SETS["replay"], exact=True)
        m = re.search(r"replay-itf ok traces=(\d+) steps=(\d+) open=(\d+) notify=(\d+) retire=(\d+) release=(\d+) invalidate=(\d+) rollback=(\d+) resync=(\d+)", out)
        if ok_rep and m:
            traces_n = int(m.group(1))
            if traces_n != len(itf_lines):
                run.problem(f"replay covered {traces_n} traces, manifest lists {len(itf_lines)}")
            for label, idx in (("open reply", 3), ("notify", 4), ("retire", 5), ("release", 6), ("invalidate", 7), ("rollback", 8), ("resync", 9)):
                if int(m.group(idx)) < 1:
                    run.problem(f"ITF replay never exercised {label}")
    else:
        run.problem("replay inputs missing (vectors or traces); replay not run")

    # 3. Dependent stages, blocked by the prerequisite gate.
    if not pre_ok:
        run.problem("blocked: vet/check, tests, closure, consumer and native smoke were not run")
    else:
        run.stage("check-resident-app", ["odin", "check", str(PKG), "-no-entry-point", COLLECTION, ATTRS, *VET])
        run.stage("check-policy", ["odin", "check", str(PKG / "policy"), "-no-entry-point", ATTRS, *VET])
        for mode, opt in MODES:
            run.odin_test(f"test-app-{mode}", PKG, opt,
                          "resident_app.host_class_table,resident_app.intent_round_trip,resident_app.external_intents_exclude_internal_ones")
            run.odin_test(f"test-api-{mode}", PKG / "api_test", opt,
                          "api_test.config_is_validated,api_test.initial_snapshot_is_admitted,api_test.admit_accepts_bounds")
        consumers = {}
        for mode, opt in MODES:
            ok, exe = run.odin_build(f"consumer-{mode}", PKG / "consumer", opt)
            consumers[mode] = exe if ok else None
        # Closure checks: deps.py in the mirror, then compiler JSON.
        for label, entry, forbid in (("policy", "policy", NEG_FORBID["policy"]), ("resident_app", "", NEG_FORBID["resident_app"]),
                                     ("consumer", "consumer", NEG_FORBID["consumer"])):
            pkg = (PKG / entry) if entry else PKG
            argv = [sys.executable, "-B", ".agents/skills/odin-package-design/scripts/deps.py", str(pkg),
                    "--collection", "gekko=vendor/gekko", "--attribute", "raven_checked", "--attribute", "raven_wrap"]
            for f in forbid:
                argv += ["--forbid", f]
            run.stage(f"deps-{label}", argv, cwd=mir)
            jf = run.R / f"deps-{label}.json"
            obj = hashed_dir(run.R / f"deps-{label}-json", ROOT / pkg) / "entry.o"
            obj.parent.mkdir(parents=True, exist_ok=True)
            ok, _ = run.stage(f"closure-{label}", ["odin", "build", str(pkg), COLLECTION, ATTRS, "-build-mode:obj", "-no-entry-point",
                                                    f"-out:{obj}", "-export-dependencies:json", f"-export-dependencies-file:{jf}"])
            if ok and jf.is_file():
                got = deps_set(jf)
                if label == "policy":
                    check_closure(run, label, got, INDEP_SETS["policy"], exact=True)
                else:
                    need = set(APP_DIRS) | ({"odin/resident_app/consumer"} if label == "consumer" else set())
                    check_closure(run, label, got, need, exact=False, extra_ok=TRANSITIVE_DIRS | {"odin/resident_app/consumer"})
        # External consumer: finite public-API invocation.
        for mode in ("debug", "speed"):
            exe = consumers.get(mode)
            if exe:
                run.stage(f"consumer-run-{mode}", [str(exe), "--once"], timeout=30, match=r"resident consumer ok", leak_scan=True)

        # Native smoke: stage in one step, then run the exact kept binary directly.
        smoke_ok: dict[str, bool] = {}
        for case in ("baseline", "recovery"):
            names = f"resident_app.smoke_{case}"
            ok_s, out_s, exe = run.odin_test(f"smoke-{case}-stage", PKG, "-debug", names, env={"RESIDENT_SMOKE": "stage"},
                                             match=r"RESIDENT_SMOKE_STAGED")
            if not (ok_s and exe.is_file()):
                run.problem(f"smoke {case}: staging failed; no native evidence")
                continue
            ok_d, out_d = run.stage(f"smoke-{case}", [str(exe)], env={"RESIDENT_SMOKE": case}, timeout=30,
                                    match=r"SMOKE_END", leak_scan=True, artifacts=[exe])
            smoke_ok[case] = ok_d
            for prob in verify_native(case, out_d + "\nEND-OF-LOG" if ok_d else out_d):
                run.problem(f"smoke {case}: {prob}")
            if ok_d:
                (run.R / f"smoke-{case}.evidence").write_text(out_d, encoding="utf-8")
        probe_dir = run.R / "probe"
        probe_dir.mkdir()
        run.stage("probe-public-api", ["odin", "check", str(PKG / "consumer"), COLLECTION, ATTRS, "-no-entry-point"])

    # 4. Negative controls only from a clean baseline.
    if any(not s["ok"] for s in run.stages if s["expected_exit"] == 0) or run.problems:
        run.problem("negative controls skipped: baseline not clean")
    else:
        controls(run, mir, vec_manifest, itf_manifest, vectors_path, lenv, renv)
    return finish(run, before)


def make_ctl_tree(run: Run, name: str) -> Path:
    """Copy of resident_app at the same relative depth with links to the siblings it imports."""
    base = run.R / "ctl" / name
    (base / "odin").mkdir(parents=True)
    shutil.copytree(ROOT / PKG, base / "odin" / "resident_app", ignore=shutil.ignore_patterns("__pycache__"))
    for sib in ("tray_host", "tray_model", "dashboard_scene", "dashboard_paint", "usage_windows"):
        (base / "odin" / sib).symlink_to(ROOT / "odin" / sib)
    for top in ("vendor", "quint-odin", "scripts"):
        (base / top).symlink_to(ROOT / top)
    return base


def mutate(run: Run, path: Path, old: str, new: str, what: str) -> bool:
    text = path.read_text(encoding="utf-8")
    if text.count(old) != 1:
        run.problem(f"control {what}: pattern found {text.count(old)} times in {path.name}, want exactly 1")
        return False
    path.write_text(text.replace(old, new), encoding="utf-8")
    return True


def controls(run: Run, mir: Path, vec_manifest: Path, itf_manifest: Path, vectors: Path, lenv: dict, renv: dict) -> None:
    names = "replay.replay_lean_vectors,replay.replay_quint_itf"
    # Equivalent pristine copy first: must build and pass.
    pristine = make_ctl_tree(run, "pristine")
    ok, _, _ = run.odin_test("ctl-pristine", pristine / PKG / "replay", "-debug", names, env=renv, match=r"replay-itf ok")
    if not ok:
        run.problem("control tree does not reproduce the passing baseline")
        return
    # Policy mutations: each must produce the predicted first replay mismatch.
    muts = [
        ("stale-routing", "policy/transition.odin",
         "\tcase .Ended:\n\t\tif i.attempt != s.serial || s.outstanding != s.serial {",
         "\tcase .Ended:\n\t\tif s.outstanding != s.serial {",
         r"(first divergence: trace .+ step \d+ op Ended|vector \S+ \([^)]+\) op Ended)"),
        ("release-before-ended", "policy/transition.odin",
         "\t\tif s.phase != .Retired || !s.release_claimed || i.attempt != s.serial {",
         "\t\tif i.attempt != s.serial {",
         r"(first divergence: trace .+ step \d+ op Released|vector \S+ \([^)]+\) op Released)"),
        ("quit-dominance", "policy/transition.odin",
         "\tif n.quitting {\n\t\treturn\n\t}\n\tswitch n.phase {\n\tcase .Idle:",
         "\tswitch n.phase {\n\tcase .Idle:",
         r"(first divergence: trace .+ step \d+ op Decide|vector \S+ \([^)]+\) op Decide)"),
    ]
    for name, rel, old, new, expect in muts:
        tree = make_ctl_tree(run, name)
        if mutate(run, tree / PKG / rel, old, new, name):
            ok, _, _ = run.odin_test(f"ctl-{name}", tree / PKG / "replay", "-debug", names, env=renv, expect=1, match=expect)
            if not ok:
                run.problem(f"control {name}: mutated policy did not fail with the predicted divergence")
    # Falsified theorem.
    tree = make_ctl_tree(run, "theorem")
    vl = tree / PKG / "proofs" / "Verified.lean"
    if mutate(run, vl, "(quitS n src).quitting = true := by", "(quitS n src).quitting = false := by", "theorem"):
        line = next(i + 1 for i, l in enumerate(vl.read_text().splitlines()) if "theorem quitS_quitting" in l)
        proofs = tree / PKG / "proofs"
        env = dict(lenv)
        env.update({"RAVEN_LEAN_SRC": str(proofs), "RAVEN_LEAN_OLEAN": str(run.R / "ctl" / "theorem-olean")})
        ok, out = run.stage("ctl-theorem", [str(mir / ".raven" / "raven"), "lean", "prove", str(vl)], cwd=mir, env=env, expect=1,
                            match=r"Verified\.lean:\d+:\d+: error")
        m = re.search(r"Verified\.lean:(\d+):\d+: error", out)
        if not ok or not m or not (line <= int(m.group(1)) <= line + 3):
            run.problem("control theorem: Lean did not reject the falsified theorem at its declaration")
    # Corrupted vector field.
    text = vectors.read_text().splitlines()
    for i, l in enumerate(text):
        if l.startswith("V lifecycle."):
            parts = l.split(";")
            nums = parts[3].split()
            nums[1] = str(int(nums[1]) + 1)  # serial high limb of the expected post-state
            parts[3] = " ".join(nums)
            text[i] = ";".join(parts)
            break
    bad_v = run.R / "vectors-bad.txt"
    bad_v.write_text("\n".join(text) + "\n")
    bad_m = run.R / "vector-manifest-bad.txt"
    bad_m.write_text(f"{bad_v}\n")
    env = dict(renv)
    env["RESIDENT_VECTOR_MANIFEST"] = str(bad_m)
    ok, _, _ = run.odin_test("ctl-vector", pristine / PKG / "replay", "-debug", "replay.replay_lean_vectors", env=env, expect=1,
                             match=r"vector lifecycle\.\d+ \([^)]+\) op \w+: state field serial expected")
    if not ok:
        run.problem("control vector: corrupted expected vector was not rejected by the comparison")
    # Evidence-checker controls on passing native logs.
    for case in ("baseline", "recovery"):
        p = run.R / f"smoke-{case}.evidence"
        if not p.is_file():
            run.problem(f"control evidence: no passing {case} log to mutate")
            continue
        good = p.read_text()
        if verify_native(case, good + "\nEND-OF-LOG"):
            run.problem(f"control evidence: pristine {case} log does not verify")
            continue
        variants = {
            "baseline": [
                ("revision-lost", lambda t: re.sub(r"installed_revision=\d+", "installed_revision=0", t), "advance the installed revision"),
                ("item-changed", lambda t: t.replace("phase=Idle lifetime=", "phase=Idle lifetime=0 old="), "same status item"),
                ("old-dashboard", lambda t: t.replace("applied=2 ", "applied=1 "), "render the accepted replacement"),
                ("second-completion-removed", lambda t: "\n".join(l for l in t.splitlines() if " live2 " not in l), "attempt 2"),
                ("serial-reused", lambda t: t.replace("ended attempt=2", "ended attempt=1"), "Ended attempts"),
                ("truncated", lambda t: t.split("SMOKE_END")[0], "truncated"),
                ("leak-injected", lambda t: t + "\nleak of 32 bytes\n", "memory or panic"),
            ],
            "recovery": [
                ("recovery-failure-lost", lambda t: t.replace("failure=Init_Rejected", "failure=None"), "Init_Rejected"),
            ],
        }[case]
        for vname, fn, expect in variants:
            probs = verify_native(case, fn(good))
            if not any(expect in x for x in probs):
                run.problem(f"control {case}/{vname}: checker did not reject with /{expect}/ (got {probs})")


def finish(run: Run, before: dict) -> int:
    after = {str(p): sha256_file(p) for p in sorted((ROOT / PKG).rglob("*")) if p.is_file() and "__pycache__" not in p.parts}
    if after != before:
        run.problem("package sources changed during the run")
    for s in run.stages:
        if not s["ok"]:
            run.problem(f"stage failed: {s['stage']} ({s['log']})")
        elif not Path(s["log"]).read_text(encoding="utf-8", errors="replace").rstrip().endswith("END-OF-LOG"):
            run.problem(f"incomplete log: {s['log']}")
    verdict = "PASS" if not run.problems else "FAIL"
    run.write_manifest(verdict)
    for p in sorted(set(run.problems)):
        print(f"  - {p}")
    print(f"VERDICT {verdict}; run dir {run.R}; manifest {run.R / 'manifest.json'}; status {STATUS}")
    return 0 if verdict == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
