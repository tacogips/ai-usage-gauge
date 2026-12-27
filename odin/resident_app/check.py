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
  3. dependent         vet/check, debug (+speed in release) tests, deps closure, consumer, native smoke
  4. negative controls only after every baseline passed

Evidence is the PASS manifest of a run directory, nothing else. Expected test
names and counts are derived from the *_test.odin sources (see discover_tests)
and bounded below by MIN_TESTS, so deleting a test fails the run.
"""

from __future__ import annotations

import contextlib
import hashlib
import importlib.util
import json
import os
import re
import secrets
import signal
import socket
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

ROOT = Path.cwd().resolve()
PKG = Path("odin/resident_app")
RAVEN = ROOT / ".raven"
STATUS = RAVEN / "resident-app-check.log"
COLLECTION = "-collection:gekko=vendor/gekko"
ATTRS = "-custom-attribute:raven_checked,raven_wrap"
TEST_FLAGS = [
    "-define:ODIN_TEST_INLINE=true",
    "-define:ODIN_TEST_THREADS=1",
    "-define:ODIN_TEST_TRACK_MEMORY=true",
    "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
    "-keep-executable",
]
LEAK_RE = re.compile(r"leak|bad free|double free|use after free|out of bounds|bad memory|panic|assertion failed", re.I)
MODES = check_modes.select(("debug", "-debug"), ("speed", "-o:speed"))
QUINT_RUNTIMES = ("rust-evaluator-v0.8.0", "apalache-dist-0.62.4")
# Installed Quint runtimes, captured at import time before any HOME override.
QUINT_SOURCE = Path(os.path.expanduser("~")) / ".quint"

# Bare -vet also vets upstream quint-odin and dependency test files, which fail under the
# pinned compiler and are not editable here. Vet only the packages this directory owns.
VET = ["-vet", "-vet-packages:resident_app,policy,replay,api_test,main"]
# Lower bounds on the number of @(test) procedures per package (one table to update).
# The exact executed names are discovered from the sources and the `Finished N tests`
# line of every test stage must equal the discovered count.
MIN_TESTS = {"policy": 21, "app": 40, "api": 3}
# Native smoke scenarios are staged and run one per process, never in the inline suites.
SMOKE_FILES = {"native_smoke_test.odin", "dashboard_surface_live_test.odin"}
# Settings resize publication: proof, model and replay. The replay runs only in its
# own define-gated stage, so it is not part of the inline app suites.
GEOMETRY_PROOF = PKG / "proofs" / "SettingsGeometry.lean"
GEOMETRY_MODEL = PKG / "model" / "settings_geometry.qnt"
GEOMETRY_REPLAY_FILE = "settings_geometry_replay_test.odin"
GEOMETRY_REPLAY = "resident_app.settings_geometry_replay"
GEOMETRY_REGRESSION = "resident_app.settings_geometry_revokes_queued_input"
GEOMETRY_DEFINE = "-define:SETTINGS_GEOMETRY_REPLAY=true"
GEOMETRY_WITNESSES = (
    "drainBeforePublishTest", "pointerKeyBeforeResizeTest", "draftBeforeResizeTest",
    "recoveryAfterEnlargeTest", "identicalRepaintKeepsPressTest", "awayAndBackTest",
)
GEOMETRY_REVOCATION = """\tif !settings_size_current(a) {
\t\tif settings_input_pending(a) { revoke_settings_input(a) }
\t\treturn false
\t}
"""
TEST_RE = re.compile(r"@\(test\)\s*\n\s*(\w+)\s*::\s*proc", re.M)


def discover_tests(directory: Path, package: str, skip_files: set[str] = frozenset()) -> list[str]:
    names: list[str] = []
    for f in sorted(directory.glob("*_test.odin")):
        if f.name in skip_files:
            continue
        names += [f"{package}.{n}" for n in TEST_RE.findall(f.read_text(encoding="utf-8"))]
    return names
INDEP_SETS = {
    "policy": {"odin/resident_app/policy"},
    "replay": {"odin/resident_app/replay", "odin/resident_app/policy", "vendor/raven/quint-odin"},
}
APP_DIRS = {
    "odin/resident_app", "odin/resident_app/policy", "odin/tray_host", "odin/tray_host/portable",
    "odin/sys_metrics", "odin/tray_model", "odin/dashboard_scene", "odin/dashboard_scene/panel_order",
    "odin/dashboard_paint", "odin/dashboard_surface", "vendor/gekko/status_item",
    "vendor/gekko/scene_paint", "vendor/gekko/window", "vendor/gekko/accessibility",
}
# Verified transitive dependency directories (design-review.md note 2).
TRANSITIVE_DIRS = {
    "vendor/gekko/window/backdrop", "vendor/gekko/window/retirement",
    "odin/dashboard_scene/state", "odin/dashboard_scene/chart_pan", "odin/usage_windows", "vendor/gekko/bridge", "vendor/gekko/gpu",
    "vendor/gekko/metal", "vendor/gekko/status_item/state", "vendor/gekko/text", "vendor/gekko/ui",
    "vendor/gekko/window/backdrop",
}
# Directories that enter a `-test` closure only through dependency packages' own `#+test` files
# (observed in verify attempt 5 for api_test in both modes). They are never in the production
# closures, which stay checked without this allowance (closure-resident_app, closure-consumer).
DEP_TEST_ONLY_DIRS = {
    "vendor/gekko/vendor/raven/quint-odin", "vendor/gekko/window/fixture", "vendor/gekko/window/fixture/policy",
    # Imported by `odin/dashboard_scene/replay_test.odin`, `vendor/gekko/text/interleave_test.odin` and
    # `vendor/gekko/window/backdrop_darwin_window_test.odin` respectively (deps-api-{debug,speed}.json).
    "odin/dashboard_scene/replay/decode", "vendor/gekko/paths", "vendor/gekko/ime",
}
FORBIDDEN_IN_PRODUCTION = (
    "odin/resident_app/replay", "odin/resident_app/api_test", "quint-odin", "vendor/raven/quint-odin",
    "odin/dashboard_scene/replay/decode", "vendor/gekko/paths", "vendor/gekko/ime",
) + tuple(sorted(DEP_TEST_ONLY_DIRS))
NEG_FORBID = {  # dir entries whose imports must never contain a subtree
    "policy": ["vendor/gekko", "quint-odin", "vendor/raven/quint-odin"],
    "resident_app": ["odin/sys_metrics/darwin", "quint-odin", "vendor/raven/quint-odin", "odin/dashboard_scene/replay/decode", "vendor/gekko/paths", "vendor/gekko/ime", *sorted(DEP_TEST_ONLY_DIRS)],
    "consumer": ["quint-odin", "vendor/raven/quint-odin", "odin/dashboard_scene/replay/decode", "vendor/gekko/paths", "vendor/gekko/ime", *sorted(DEP_TEST_ONLY_DIRS)],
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
        self.notes: dict[str, object] = {}
        self.write_manifest("running")

    def record_note(self, key: str, value: object) -> None:
        self.notes[key] = value
        self.write_manifest("running")

    # ---- manifest (atomic) -------------------------------------------------
    def write_manifest(self, verdict: str) -> None:
        body = {
            "verdict": verdict,
            "run_dir": str(self.R),
            "elapsed": round(time.time() - self.started, 1),
            "tools": self.tools,
            "problems": sorted(set(self.problems)),
            "notes": self.notes,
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
        env.update({"ODIN_BUILD_ROOT": str(build_root), "TMPDIR": str(scratch), "TMP": str(scratch), "TEMP": str(scratch),
                    "MISE_STATE_DIR": str(scratch / "mise-state"), "MISE_CACHE_DIR": str(scratch / "mise-cache"),
                    "MISE_TRUSTED_CONFIG_PATHS": str(ROOT)})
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
                text=True, errors="replace", process_group=0,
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

    def synthetic(self, name: str, ok: bool, detail: str, *, rejected: bool = True) -> bool:
        """Record an in-process checker control as a manifest stage with a complete log.

        `rejected` controls: the checker is expected to reject the mutated evidence, so a
        stage is `ok` when it did (exit 1 == expected 1)."""
        log = self.R / "logs" / f"{name}.log"
        exit_code = 1 if rejected else 0
        log.write_text(f"$ (in-process evidence checker) {name}\n{detail}\n[exit {exit_code}]\n[{'ok' if ok else 'FAIL'}]\nEND-OF-LOG\n",
                       encoding="utf-8")
        rec = {
            "stage": name, "argv": ["(in-process)", name], "cwd": str(ROOT), "exit": exit_code if ok else 0,
            "expected_exit": exit_code, "timeout": False, "timeout_s": 0, "ok": ok, "why": "" if ok else detail,
            "secs": 0.0, "log": str(log), "log_sha256": sha256_file(log), "artifacts": {},
        }
        self.stages.append(rec)
        print(f"[{'ok' if ok else 'FAIL'}] {name} (in-process) {log}", flush=True)
        self.write_manifest("running")
        return ok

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
    # deps.py resolves each --forbid directory before compiling. Keep the
    # historical verification package visible as well as Raven's pinned one.
    for entry in ("odin", "vendor", "quint-odin", "scripts", "tests", "bench", "examples", ".agents", "lean-odin", "bin"):
        src = ROOT / entry
        if src.is_symlink():  # a link into vendor/raven stays one and reaches the mirror's own copy
            (dest / entry).symlink_to(src.readlink(), target_is_directory=True)
        elif src.is_dir():
            shutil.copytree(src, dest / entry, ignore=skip, symlinks=True, ignore_dangling_symlinks=True)
    for f in ("mise.toml", "mise.lock", ".mise.toml"):
        if (ROOT / f).is_file():
            shutil.copy2(ROOT / f, dest / f)
    mirror_root = dest.resolve(strict=True)
    for link in dest.rglob("*"):
        if link.is_symlink():
            target = link.resolve()
            if not target.is_relative_to(mirror_root):
                run.problem(f"mirror contains escaping link {link} -> {target}")
    for rel in ("odin/resident_app/check.py", "odin/resident_app/policy/transition.odin", "scripts/odin-build.py"):
        if sha256_file(ROOT / rel) != sha256_file(dest / rel):
            run.problem(f"mirror input hash differs: {rel}")
    return dest


def ui_boundary(run, root: Path, build_root: str):
    return run.stage("ui-boundary", [sys.executable, "-B", "tests/ui_boundary.py"],
                     cwd=root, env={"RAVEN_BUILD_ROOT": build_root})


def dependency_stage(run, label: str, pkg: Path, forbid: list[str], root: Path, build_root: str):
    return run.stage(f"deps-{label}", dependency_command(pkg, forbid), cwd=root,
                     env={"RAVEN_BUILD_ROOT": build_root})


def dependency_command(pkg: Path, forbid: list[str]) -> list[str]:
    argv = [sys.executable, "-B", ".agents/skills/odin-package-design/scripts/deps.py", str(pkg),
            "--collection", "gekko=vendor/gekko", "--attribute", "raven_checked", "--attribute", "raven_wrap"]
    for path in forbid:
        argv += ["--forbid", path]
    return argv


def deps_set(report: Path) -> set[str]:
    sources = json.loads(report.read_text())["source_files"]
    toolchain = Path(subprocess.check_output(["odin", "root"], text=True).strip()).resolve(strict=True)
    out = set()
    for f in sources:
        p = Path(f).resolve().parent
        try:
            out.add(str(p.relative_to(ROOT)))
        except ValueError:
            # The Odin toolchain's own base/core packages (runtime is implicit in every
            # build) are not repository dependencies; anything else outside the tree is kept
            # so that it still fails the closure comparison.
            if any(p.is_relative_to(toolchain / name) for name in ("core", "vendor", "base")):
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


# ---- public API probes -----------------------------------------------------------------

GAUGE_COLLECTION = f"-collection:gauge={ROOT / 'odin'}"
# Valid importing probe: public vocabulary only.
PUBLIC_PROBE = """package probe

import ra "gauge:resident_app"

main :: proc() {
	cfg: ra.Config
	snap: ra.Snapshot
	in_ := ra.Input{command = .Open}
	view: ra.View
	ev: ra.Event
	rep: ra.Report
	f: ra.Failure
	runner := ra.run
	_, _, _, _, _, _, _ = cfg, snap, in_, view, ev, rep, f
	_ = runner
	_ = ra.WINDOW_TITLE
	_ = ra.MAX_SESSIONS
}
"""
# Internal symbols that must be package-private: (name, kind) with kind in type|const|proc.
PRIVATE_SYMBOLS = (
    ("Scope", "type"), ("MAX_EFFECT_DEPTH", "const"), ("admit", "proc"), ("tray_input", "proc"),
    ("host_class", "proc"), ("policy_intent", "proc"), ("tray_intent", "proc"), ("external_intent", "proc"),
    ("Mailbox", "type"), ("Attempt", "type"), ("attempt_hooks", "proc"), ("apply_content", "proc"),
    ("Prepare_Result", "type"), ("prepare_attempt", "proc"), ("release_attempt", "proc"),
)


def private_probe(sym: str, kind: str) -> str:
    body = {
        "type": f"\tv: ra.{sym}\n\t_ = v\n",
        "const": f"\tv := ra.{sym}\n\t_ = v\n",
        "proc": f"\tp := ra.{sym}\n\t_ = p\n",
    }[kind]
    return f"package probe\n\nimport ra \"gauge:resident_app\"\n\nmain :: proc() {{\n{body}}}\n"


def probe_dir(run: Run, stage: str) -> Path:
    return hashed_dir(run.R / stage, ROOT / PKG) / "probe"


def write_probe(run: Run, stage: str, source: str) -> None:
    d = probe_dir(run, stage)
    d.mkdir(parents=True, exist_ok=True)
    (d / "probe.odin").write_text(source, encoding="utf-8")


def probe_argv(run: Run, stage: str) -> list[str]:
    return ["odin", "check", str(probe_dir(run, stage)), COLLECTION, GAUGE_COLLECTION, ATTRS]


def itf_effect_counts(paths: list[Path]) -> dict[str, int]:
    """Count lifecycle effects (Open replies, retirements, releases) in exported ITF traces."""
    counts = {"open": 0, "retire": 0, "release": 0, "states": 0}
    for path in paths:
        try:
            states = json.loads(path.read_text(encoding="utf-8")).get("states", [])
        except (OSError, ValueError):
            continue
        for st in states:
            eff = next((v for k, v in st.items() if k == "eff" or k.endswith("::eff")), None)
            if not isinstance(eff, dict):
                continue
            counts["states"] += 1
            counts["open"] += eff.get("reply") == "Open"
            counts["retire"] += eff.get("retire") is True
            counts["release"] += eff.get("release") is True
    return counts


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
        # Healthy driver results report completed == submitted == finished with no failure.
        for e in ended:
            try:
                if not (int(e["submitted"]) == int(e["finished"]) == int(e["completed"]) > 0 and int(e["failed"]) == 0):
                    p.append(f"Ended attempt {e.get('attempt')}: completed != submitted or failed frames")
            except (KeyError, ValueError):
                p.append(f"Ended attempt {e.get('attempt')}: incomplete GPU counters")
        # The scene aggregate observed through ds.query_view must follow the accepted snapshot:
        # attempt 1 renders A, attempt 2 renders the different aggregate B.
        queries: dict[str, str] = {}
        for l in lines:
            if "scene-query" in l:
                d = kv(l)
                if "attempt" in d and "total" in d:
                    queries.setdefault(d["attempt"], d["total"])
        if set(queries) != {"1", "2"}:
            p.append(f"scene-query evidence for attempts {sorted(queries)}, want ['1', '2']")
        elif queries["1"] == queries["2"]:
            p.append("scene-query: attempt 2 aggregate equals attempt 1 (replacement not rendered)")
        # Positive-wait pumps while Live (not only while Idle).
        live_pumps = 0
        for l in native:
            m_live = re.search(r"\bpump\b.*\blive=(\d+)", l)
            if m_live:
                live_pumps += int(m_live.group(1))
            elif " pump phase=Live" in l:
                live_pumps += 1
        if live_pumps < 1:
            p.append("no successful positive-wait pump observed while Live")
        # Idle draw counts are observed, not asserted by a constant string.
        idle_draws = [kv(l).get("idle_draws") for l in lines if "idle_draws=" in l]
        if not idle_draws or any(v != "0" for v in idle_draws):
            p.append(f"idle draw counts {idle_draws}, want at least one observation and all 0")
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


# ---- Quint tool staging: one private, disposable tree per invocation ---------------------

class QuintScratchError(RuntimeError):
    """Quint tools are missing or incomplete, or scratch could not be released."""


def _odin_paths():
    spec = importlib.util.spec_from_file_location("odin_paths", ROOT / "scripts" / "odin_paths.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _entries(tree: Path) -> list[Path]:
    return [p for p in tree.rglob("*") if p.is_symlink() or not p.is_dir()]


def verify_quint_runtime(sub: str, tree: Path) -> None:
    """Fail closed unless `tree` is a complete runtime whose links stay inside it."""
    if not tree.is_dir():
        raise QuintScratchError(f"preinstalled quint runtime missing: {tree}")
    base = Path(os.path.realpath(tree))
    for p in tree.rglob("*"):
        if p.is_symlink():
            target = Path(os.path.realpath(p))
            if target != base and base not in target.parents:
                raise QuintScratchError(f"quint runtime link escapes {sub}: {p}")
    files = [p for p in tree.rglob("*") if p.is_file()]
    if sub.startswith("rust-evaluator"):
        if not any(os.access(p, os.X_OK) for p in files):
            raise QuintScratchError(f"quint runtime incomplete: no evaluator executable in {tree}")
    else:
        if not any(p.name == "apalache-mc" and os.access(p, os.X_OK) for p in files):
            raise QuintScratchError(f"quint runtime incomplete: no apalache-mc in {tree}")
        if not any(p.suffix == ".jar" for p in files):
            raise QuintScratchError(f"quint runtime incomplete: no jar in {tree}")


def _force_rmtree(owned: Path) -> None:
    def fix(func, path, _exc):
        if not os.path.islink(path):
            os.chmod(path, 0o700)
        func(path)
    shutil.rmtree(owned, onerror=fix)
    if os.path.lexists(owned):
        raise QuintScratchError(f"quint scratch still present after cleanup: {owned.name}")


@contextlib.contextmanager
def quint_scratch(run: "Run", *, runtimes: bool = True, source: Path | None = None):
    """Yield (child env overrides, work root) for Quint children.

    Allocates one private run.XXXXXXXX under this checkout's configured build
    directory and removes exactly that directory on every exit path. A release
    failure is a failure; with another exception active that one stays primary."""
    source = QUINT_SOURCE if source is None else source
    paths = _odin_paths()
    logical = paths.logical_build_dir(ROOT)
    owned = Path(tempfile.mkdtemp(prefix="run.", dir=paths.build_dir(ROOT)))
    pending: BaseException | None = None
    try:
        lown = logical / owned.name
        for d in ("home", "tmp", "deno", "cache", "config", "data", "state", "work"):
            (owned / d).mkdir()
        if runtimes:
            if shutil.which("quint") is None:
                raise QuintScratchError("missing tool on PATH: quint")
            for sub in QUINT_RUNTIMES:
                verify_quint_runtime(sub, source / sub)
            (owned / "home" / ".quint").mkdir()
            for sub in QUINT_RUNTIMES:
                dest = owned / "home" / ".quint" / sub
                shutil.copytree(source / sub, dest, symlinks=True)
                verify_quint_runtime(sub, dest)
                if len(_entries(source / sub)) != len(_entries(dest)):
                    raise QuintScratchError(f"quint runtime copy incomplete: {sub}")
        h, t = str(lown / "home"), str(lown / "tmp")
        props = f'-Duser.home="{h}" -Djava.io.tmpdir="{t}"'
        env = {
            "HOME": h, "TMPDIR": t, "TMP": t, "TEMP": t, "DENO_DIR": str(lown / "deno"),
            "XDG_CACHE_HOME": str(lown / "cache"), "XDG_CONFIG_HOME": str(lown / "config"),
            "XDG_DATA_HOME": str(lown / "data"), "XDG_STATE_HOME": str(lown / "state"),
            "npm_config_cache": str(lown / "cache" / "npm"),
            "JAVA_TOOL_OPTIONS": props, "_JAVA_OPTIONS": props,
        }
        yield env, lown / "work"
    except BaseException as ex:
        pending = ex
        raise
    finally:
        try:
            _force_rmtree(owned)
        except Exception as cleanup:
            if pending is None:
                raise QuintScratchError(f"quint scratch cleanup failed: {cleanup}") from cleanup
            run.problem(f"quint scratch cleanup failed after {type(pending).__name__}: {cleanup}")
            pending.add_note(f"quint scratch cleanup also failed: {cleanup}")


def quint_gate(run: "Run", model: Path) -> None:
    """Section 2c: typecheck, directed, random, near and TLC Quint stages in private scratch."""
    traces = run.R / "traces"
    for sub in ("directed", "directed-near", "seed7", "seed20261216", "near"):
        (traces / sub).mkdir(parents=True, exist_ok=True)
    try:
        with quint_scratch(run) as (qenv, work):
            qwork = {s: work / s for s in ("tc", "dir", "dirn", "r7", "r2026", "near", "tlc")}
            for d in qwork.values():
                d.mkdir(parents=True)
            quint_stages(run, model, traces, qenv, qwork)
    except QuintScratchError as ex:
        run.problem(str(ex))
    except Exception as ex:
        run.problem(f"quint gate raised {type(ex).__name__}: {ex}")
        raise


def quint_stages(run: "Run", model: Path, traces: Path, qenv: dict, qwork: dict) -> None:
    run.stage("quint-typecheck", ["quint", "typecheck", str(model)], cwd=qwork["tc"], env=qenv)
    run.stage("quint-directed", ["quint", "test", str(model), "--main", "resident_normal", "--backend", "rust", "--match", ".*Test$",
                                 f"--out-itf={traces}/directed/{{test}}.itf.json"], cwd=qwork["dir"], env=qenv, match=r"[1-9]\d* passing")
    run.stage("quint-directed-near", ["quint", "test", str(model), "--main", "resident_near", "--backend", "rust", "--match", "nearLimitTest",
                                      f"--out-itf={traces}/directed-near/{{test}}.itf.json"], cwd=qwork["dirn"], env=qenv, match=r"[1-9]\d* passing")
    # Random walks use the guided executor-discipline step so lifecycles are exercised:
    # the unguided `step` mostly hits protocol faults and quits within a few steps.
    for seed, sub, w in ((7, "seed7", "r7"), (20261216, "seed20261216", "r2026")):
        run.stage(f"quint-random-{seed}", ["quint", "run", str(model), "--main", "resident_normal", "--backend", "rust", "--invariant", "safe",
                                           "--step", "guidedStep",
                                           "--max-samples", "100", "--max-steps", "60", "--n-traces", "5", "--seed", str(seed),
                                           f"--out-itf={traces}/{sub}/random_{{seq}}.itf.json"], cwd=qwork[w], env=qenv)
    run.stage("quint-random-near", ["quint", "run", str(model), "--main", "resident_near", "--backend", "rust", "--invariant", "safe",
                                    "--init", "nearInit", "--step", "guidedStep", "--max-samples", "100", "--max-steps", "40",
                                    "--n-traces", "5", "--seed", "7",
                                    f"--out-itf={traces}/near/near_{{seq}}.itf.json"], cwd=qwork["near"], env=qenv)
    # Concurrent worktrees must not share Apalache's default port.
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        endpoint = f"127.0.0.1:{probe.getsockname()[1]}"
    run.stage("quint-tlc-near", ["quint", "verify", str(model), "--main", "resident_near", "--backend", "tlc", "--init", "nearInit",
                                 "--server-endpoint", endpoint, "--step", "tlcStep", "--invariant", "safe", "--max-steps", "12"], cwd=qwork["tlc"], env=qenv, timeout=3000,
                                 match=r"(?s)Model checking completed\. No error has been found\..*?\n[1-9][0-9,]* states generated, [1-9][0-9,]* distinct states found, 0 states left on queue\.\s+The depth of the complete state graph search is (?:1[2-9]|[2-9][0-9]|[1-9][0-9]{2,})\..*?\[ok\] No violation found")


# ---- Settings resize publication ---------------------------------------------------------

def geometry_lean(run: "Run", mir: Path, lean: Path, lenv: dict) -> Path:
    """Prove, audit and emit the decision vectors. Returns the vector file path."""
    raven = mir / ".raven" / "raven"
    proofs = mir / PKG / "proofs"
    env = dict(lenv)
    env.update({"RAVEN_LEAN_SRC": str(proofs), "RAVEN_LEAN_OLEAN": str(run.R / "geometry-olean"),
                "RAVEN_LEAN_OUT": str(run.R / "geometry-lean-out")})
    run.stage("geometry-lean-prove", [str(raven), "lean", "prove", str(mir / GEOMETRY_PROOF)], cwd=mir, env=env)
    run.stage("geometry-lean-audit", [sys.executable, "-B", "lean-odin/audit_axioms.py", "axioms", str(GEOMETRY_PROOF)],
              cwd=mir, env=lenv, match=r"^axiom audit ok: .* [1-9]\d* theorems")
    vectors = run.R / "geometry-vectors.txt"
    ok, out = run.stage("geometry-lean-vectors", [str(lean), "-DwarningAsError=true", "--run", str(GEOMETRY_PROOF)],
                        cwd=mir, env=lenv, match=r"^end [1-9]\d*$")
    if ok:
        vectors.write_text("\n".join(l for l in out.splitlines() if l.startswith(("V ", "end "))) + "\n",
                           encoding="utf-8")
    return vectors


def geometry_steps(paths: list[Path]) -> list[str]:
    """Decode witness traces into `op usage_page live_w live_h visible delivered` lines."""
    def field(state: dict, name: str):
        return next(v for k, v in state.items() if k == name or k.endswith("::" + name))

    def number(value) -> int:
        return int(value["#bigint"]) if isinstance(value, dict) else int(value)

    lines: list[str] = []
    for path in paths:
        lines.append(f"trace {path.name.split('::')[-1].split('.')[0]}")
        for state in json.loads(path.read_text(encoding="utf-8"))["states"]:
            live = field(state, "live")
            lines.append(f"{field(state, 'op')} {int(field(state, 'usagePage'))} {number(live['w'])} "
                         f"{number(live['h'])} {int(field(state, 'visible'))} {number(field(state, 'delivered'))}")
    return lines


def geometry_quint(run: "Run") -> Path:
    """Typecheck, directed witnesses, random walks and TLC. Returns the decoded step file."""
    model = str(ROOT / GEOMETRY_MODEL)
    traces = run.R / "geometry-traces"
    traces.mkdir()
    main_module = ["--main", "settings_geometry"]
    try:
        with quint_scratch(run) as (qenv, work):
            dirs = {s: work / s for s in ("tc", "dir", "rnd", "tlc")}
            for d in dirs.values():
                d.mkdir(parents=True)
            run.stage("geometry-quint-typecheck", ["quint", "typecheck", model], cwd=dirs["tc"], env=qenv)
            run.stage("geometry-quint-directed", ["quint", "test", model, *main_module, "--backend", "rust",
                                                  "--match", ".*Test$", f"--out-itf={traces}/{{test}}.itf.json"],
                      cwd=dirs["dir"], env=qenv, match=r"[1-9]\d* passing")
            run.stage("geometry-quint-random", ["quint", "run", model, *main_module, "--backend", "rust",
                                                "--invariant", "safe", "--max-samples", "200", "--max-steps", "30",
                                                "--seed", "20261223"], cwd=dirs["rnd"], env=qenv)
            with socket.socket() as probe:
                probe.bind(("127.0.0.1", 0))
                endpoint = f"127.0.0.1:{probe.getsockname()[1]}"
            run.stage("geometry-quint-tlc", ["quint", "verify", model, *main_module, "--backend", "tlc",
                                             "--server-endpoint", endpoint, "--invariant", "safe", "--max-steps", "20"],
                      cwd=dirs["tlc"], env=qenv, timeout=3000, match=r"\[ok\] No violation found")
    except QuintScratchError as ex:
        run.problem(str(ex))
    paths = sorted(traces.glob("*.itf.json"))
    have = {p.name.split("::")[-1].split(".")[0] for p in paths}
    if have != set(GEOMETRY_WITNESSES):
        run.problem(f"geometry witnesses {sorted(have)}, want {sorted(GEOMETRY_WITNESSES)}")
    steps = run.R / "geometry-steps.txt"
    steps.write_text("\n".join(geometry_steps(paths)) + "\n", encoding="utf-8")
    return steps


def geometry_replay(run: "Run", env: dict) -> None:
    match = rf"settings-geometry replay ok traces={len(GEOMETRY_WITNESSES)} steps=[1-9]\d* vectors=[1-9]\d*"
    for mode, opt in MODES:
        run.odin_test(f"geometry-replay-{mode}", PKG, opt, GEOMETRY_REPLAY, define=[GEOMETRY_DEFINE], env=env,
                      match=match)


def geometry_control(run: "Run", env: dict) -> None:
    """Without the mismatch revocation the regression and the replay must both fail."""
    names = f"{GEOMETRY_REPLAY},{GEOMETRY_REGRESSION}"
    pristine = make_ctl_tree(run, "geometry-pristine")
    ok, _, _ = run.odin_test("ctl-geometry-pristine", pristine / PKG, "-debug", names, define=[GEOMETRY_DEFINE],
                             env=env, match=r"settings-geometry replay ok")
    if not ok:
        run.problem("control tree does not reproduce the passing geometry baseline")
        return
    tree = make_ctl_tree(run, "geometry-revocation")
    if mutate(run, tree / PKG / "dashboard.odin", GEOMETRY_REVOCATION, "", "geometry-revocation"):
        ok, _, _ = run.odin_test("ctl-geometry-revocation", tree / PKG, "-debug", names, define=[GEOMETRY_DEFINE],
                                 env=env, expect=1,
                                 match=r"^(?=[\s\S]*stale input reached the host)(?=[\s\S]*settings-geometry divergence)")
        if not ok:
            run.problem("control geometry-revocation: not detected by BOTH the regression and the replay")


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
        if tool == "quint":
            try:
                with quint_scratch(run, runtimes=False) as (qo, _work):
                    r = subprocess.run(argv, capture_output=True, text=True, timeout=60, env={**os.environ, **qo})
            except QuintScratchError as ex:
                run.problem(str(ex))
                return finish(run, before)
        else:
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
        "design-review.md", "implementation.md", "ownership.md", "settings_geometry.odin",
        "proofs/SettingsGeometry.lean", "model/settings_geometry.qnt", GEOMETRY_REPLAY_FILE,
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

    # 2a. Policy tests (independent of tray_host). Exact count from the discovered sources.
    suites = {
        "policy": discover_tests(ROOT / PKG / "policy", "policy"),
        "app": discover_tests(ROOT / PKG, "resident_app", SMOKE_FILES | {GEOMETRY_REPLAY_FILE}),
        "api": discover_tests(ROOT / PKG / "api_test", "api_test"),
    }
    for key, names in suites.items():
        if len(names) < MIN_TESTS[key] or len(set(names)) != len(names):
            run.problem(f"{key} tests: found {len(names)} ({len(set(names))} distinct), need at least {MIN_TESTS[key]} unique")

    def finished(key: str) -> str:
        return rf"Finished {len(suites[key])} tests?\b"

    for mode, opt in MODES:
        run.odin_test(f"test-policy-{mode}", PKG / "policy", opt, ",".join(suites["policy"]), extra=[],
                      match=finished("policy"))

    # 2b. Lean: prove, olean, audit, vectors.
    mir = mirror(run, "mirror")
    lenv["RAVEN_BUILD_ROOT"] = str(run.R / "mirror" / "raven-build")
    mise_env = run.env_for("mirror")
    mise_env.update(lenv)
    # The mirror already holds Raven's sources and is no Git checkout: skip the submodule setup.
    ok_raven, _ = run.stage("raven-storage", [sys.executable, "-IB", "vendor/raven/cli/build_paths.py", "--project", str(mir)],
                            cwd=mir, env=mise_env)
    if ok_raven:
        ok_raven, _ = run.stage("raven-build", ["mise", "run", "--skip-deps", "build:port-raven"], cwd=mir, env=mise_env)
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
    geometry_vectors = geometry_lean(run, mir, lean, lenv) if ok_raven else run.R / "geometry-vectors.txt"
    geometry_trace_steps = geometry_quint(run)
    geometry_env = {"SETTINGS_GEOMETRY_STEPS": str(geometry_trace_steps),
                    "SETTINGS_GEOMETRY_VECTORS": str(geometry_vectors)}
    ui_ok, _ = ui_boundary(run, mir, lenv["RAVEN_BUILD_ROOT"])

    # 2c. Quint: typecheck, directed, random, near, TLC. Scratch HOME with copied runtimes.
    model = ROOT / PKG / "model" / "resident.qnt"
    traces = run.R / "traces"
    quint_gate(run, model)
    directed = sorted((traces / "directed").glob("*.itf.json"))
    needed = {"lifecycleTest", "staleRejectTest", "coalesceTest", "delayedDrainTest", "failedPreparationTest",
              "rejectedInitRecoveryTest", "committedBehindResyncTest", "quitDuringDrainTest", "detachFailureTest", "hookFailureClosesTest",
              "queuedReopenKeepsToggleFalseTest", "staleEndedIsProtocolFaultTest", "prematureReleasedIgnoredTest",
              "failedAppliedClosesTest", "quitSuppressesApplyTest", "nearLimitTest"}
    have = {p.name.split("::")[-1].split(".")[0] for p in directed}
    if needed - have:
        run.problem(f"missing directed traces: {sorted(needed - have)}")
    near_directed = {p.name.split("::")[-1].split(".")[0] for p in (traces / "directed-near").glob("*.itf.json")}
    if "nearLimitTest" not in near_directed:
        run.problem("missing near-limit directed trace (final serial increment and exhaustion witness)")
    # Random walks must not be vacuous: lifecycle effects must occur in the random traces alone.
    rnd = itf_effect_counts(sorted((traces / "seed7").glob("*.itf.json")) + sorted((traces / "seed20261216").glob("*.itf.json")))
    for label in ("open", "retire", "release"):
        if rnd.get(label, 0) < 1:
            run.problem(f"random Quint traces never exercised {label} (counts {rnd})")
    rnd_near = itf_effect_counts(sorted((traces / "near").glob("*.itf.json")))
    if rnd_near.get("open", 0) < 1:
        run.problem(f"near random Quint traces never opened an attempt (counts {rnd_near})")
    run.record_note("random-itf-effect-counts", {"normal": rnd, "near": rnd_near})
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
            run.odin_test(f"test-app-{mode}", PKG, opt, ",".join(suites["app"]), match=finished("app"))
            api_deps = run.R / f"deps-api-{mode}.json"
            run.odin_test(f"test-api-{mode}", PKG / "api_test", opt, ",".join(suites["api"]), match=finished("api"),
                          extra=["-export-dependencies:json", f"-export-dependencies-file:{api_deps}"])
            if api_deps.is_file():
                got = deps_set(api_deps)
                check_closure(run, f"api_test-{mode}", got, APP_DIRS | TRANSITIVE_DIRS | {"odin/resident_app/api_test"},
                              exact=False, extra_ok=DEP_TEST_ONLY_DIRS)
                for bad in ("odin/resident_app/consumer", "odin/resident_app/replay"):
                    if any(d == bad or d.startswith(bad + "/") for d in got):
                        run.problem(f"api_test-{mode}: closure includes {bad}")
            else:
                run.problem(f"test-api-{mode}: no dependency export")
        geometry_replay(run, geometry_env)
        consumers = {}
        for mode, opt in MODES:
            ok, exe = run.odin_build(f"consumer-{mode}", PKG / "consumer", opt)
            consumers[mode] = exe if ok else None
        # Closure checks: deps.py in the mirror, then compiler JSON.
        for label, entry, forbid in (("policy", "policy", NEG_FORBID["policy"]), ("resident_app", "", NEG_FORBID["resident_app"]),
                                     ("consumer", "consumer", NEG_FORBID["consumer"])):
            pkg = (PKG / entry) if entry else PKG
            dependency_stage(run, label, pkg, forbid, mir, lenv["RAVEN_BUILD_ROOT"])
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
                    need = set(APP_DIRS) | TRANSITIVE_DIRS | ({"odin/resident_app/consumer"} if label == "consumer" else set())
                    check_closure(run, label, got, need, exact=False, extra_ok=set())
        # External consumer: finite public-API invocation.
        for mode, _ in MODES:
            exe = consumers.get(mode)
            if not exe:
                run.problem(f"consumer-{mode}: no binary to run")
            else:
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
        # A valid importing probe over the public vocabulary only; the privacy and
        # production-absence probes (negative controls) run after every baseline passed.
        write_probe(run, "valid", PUBLIC_PROBE)
        run.stage("probe-public-api", probe_argv(run, "valid"))

    # 4. Negative controls only from a clean baseline.
    if any(not s["ok"] for s in run.stages if s["expected_exit"] == 0) or run.problems:
        run.problem("negative controls skipped: baseline not clean")
    else:
        controls(run, mir, vec_manifest, itf_manifest, vectors_path, lenv, renv)
        geometry_control(run, geometry_env)
    return finish(run, before)


def make_ctl_tree(run: Run, name: str) -> Path:
    """Copy of resident_app at the same relative depth with links to the siblings it imports."""
    base = run.R / "ctl" / name
    (base / "odin").mkdir(parents=True)
    shutil.copytree(ROOT / PKG, base / "odin" / "resident_app", ignore=shutil.ignore_patterns("__pycache__"))
    for sib in ("tray_host", "tray_model", "dashboard_scene", "dashboard_paint", "dashboard_surface", "usage_windows"):
        (base / "odin" / sib).symlink_to(ROOT / "odin" / sib)
    for top in ("vendor", "scripts"):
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
    # Exercise the production prohibition independently of the exact closure comparison.
    class ClosureProbe:
        def __init__(self) -> None:
            self.problems: list[str] = []

        def problem(self, message: str) -> None:
            self.problems.append(message)

    for label in ("policy", "resident_app", "consumer"):
        for directory in sorted(DEP_TEST_ONLY_DIRS):
            probe = ClosureProbe()
            check_closure(probe, label, {directory}, set(), exact=False, extra_ok={directory})
            detected = any("production closure includes" in p for p in probe.problems)
            if not run.synthetic(f"ctl-closure-{label}-{directory.replace('/', '-')}", detected, str(probe.problems)):
                run.problem(f"production closure control failed: {label} accepts {directory}")
    # Equivalent pristine copy first: must build and pass.
    pristine = make_ctl_tree(run, "pristine")
    ok, _, _ = run.odin_test("ctl-pristine", pristine / PKG / "replay", "-debug", names, env=renv, match=r"replay-itf ok")
    if not ok:
        run.problem("control tree does not reproduce the passing baseline")
        return
    # Policy mutations: each must produce the predicted first replay mismatch.
    # The Lean-vector replay and the Quint ITF replay must BOTH detect each mutation: the ITF
    # replay through a dedicated directed witness, the vectors through the enumerated cases.
    muts = [
        ("stale-routing", "policy/transition.odin",
         "\tcase .Ended:\n\t\tif i.attempt != s.serial || s.outstanding != s.serial {",
         "\tcase .Ended:\n\t\tif s.outstanding != s.serial {",
         "Ended"),
        ("release-before-ended", "policy/transition.odin",
         "\t\tif s.phase != .Retired || !s.release_claimed || i.attempt != s.serial {",
         "\t\tif i.attempt != s.serial {",
         "Released"),
        ("quit-dominance", "policy/transition.odin",
         "\tif n.quitting {\n\t\treturn\n\t}\n\tswitch n.phase {\n\tcase .Idle:",
         "\tswitch n.phase {\n\tcase .Idle:",
         "Decide"),
    ]
    for name, rel, old, new, op in muts:
        tree = make_ctl_tree(run, name)
        if mutate(run, tree / PKG / rel, old, new, name):
            itf_pat = rf"first divergence: trace [^\n]+? step \d+ op {op}"
            vec_pat = rf"vector \S+ \([^\n]+?\) op {op}"
            # Both tests run in one process; both patterns must appear in the same log.
            # proofs/Eval.lean carries Decide-after-Quit vectors (quitdecide, quitpending), so all
            # three mutations require detection by BOTH replays.
            both = rf"^(?=[\s\S]*{itf_pat})(?=[\s\S]*{vec_pat})"
            ok, _, _ = run.odin_test(f"ctl-{name}", tree / PKG / "replay", "-debug", names, env=renv, expect=1, match=both)
            if not ok:
                run.problem(f"control {name}: mutated policy was not detected by BOTH the ITF and the vector replay")
    privacy_controls(run)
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
        trailer = "\nEND-OF-LOG"
        variants = {
            "baseline": [
                ("revision-lost", lambda t: re.sub(r"installed_revision=\d+", "installed_revision=0", t), "advance the installed revision"),
                ("item-changed", lambda t: t.replace("phase=Idle lifetime=", "phase=Idle lifetime=0 old="), "same status item"),
                ("old-dashboard", lambda t: t.replace("applied=2 ", "applied=1 "), "render the accepted replacement"),
                ("second-completion-removed", lambda t: "\n".join(l for l in t.splitlines() if " live2 " not in l), "attempt 2"),
                ("serial-reused", lambda t: t.replace("ended attempt=2", "ended attempt=1"), "Ended attempts"),
                ("truncated", lambda t: t.split("SMOKE_END")[0], "truncated"),
                ("leak-injected", lambda t: t + "\nleak of 32 bytes\n", "memory or panic"),
                ("completion-mismatch", lambda t: re.sub(r"(source=driver ended attempt=2 .*?completed=)(\d+)",
                                                         lambda m: m.group(1) + str(int(m.group(2)) + 1), t), "completed != submitted"),
                ("scene-query-lost", lambda t: "\n".join(l for l in t.splitlines() if "scene-query" not in l), "scene-query"),
                ("scene-query-stale", _same_query, "aggregate equals"),
                ("live-pump-lost", lambda t: "\n".join(l for l in t.splitlines() if not re.search(r"\bpump\b.*(live=|phase=Live)", l)),
                 "while Live"),
                ("idle-draws-nonzero", lambda t: re.sub(r"idle_draws=0", "idle_draws=3", t), "idle draw counts"),
            ],
            "recovery": [
                ("recovery-failure-lost", lambda t: t.replace("failure=Init_Rejected", "failure=None"), "Init_Rejected"),
            ],
        }[case]
        for vname, fn, expect in variants:
            mutated = fn(good)
            if mutated == good:
                run.synthetic(f"ctl-evidence-{case}-{vname}", False, "mutation did not change the passing log")
                continue
            # A truncated log has, by definition, lost its trailer too; every other variant keeps it.
            probs = verify_native(case, mutated if vname == "truncated" else mutated + trailer)
            hit = any(expect in x for x in probs)
            run.synthetic(f"ctl-evidence-{case}-{vname}", hit,
                          f"expected rejection /{expect}/; checker reported {probs}")
            if not hit:
                run.problem(f"control {case}/{vname}: checker did not reject with /{expect}/ (got {probs})")


def _same_query(text: str) -> str:
    """Give attempt 2 the same scene aggregate as attempt 1 (replacement not rendered)."""
    m = re.search(r"scene-query attempt=1 .*?total=(\S+)", text)
    if not m:
        return text
    return re.sub(r"(scene-query attempt=2 .*?total=)\S+", lambda x: x.group(1) + m.group(1), text)


def privacy_controls(run: Run) -> None:
    """Negative visibility probes. The valid importing probe already passed as a baseline."""
    for sym, kind in PRIVATE_SYMBOLS:
        stage = f"probe-private-{sym}"
        write_probe(run, stage, private_probe(sym, kind))
        ok, _ = run.stage(stage, probe_argv(run, stage), expect=1,
                          match=rf"'?{re.escape(sym)}'? is not exported by '?(?:ra|resident_app)'?")
        if not ok:
            run.problem(f"privacy probe: {sym} is reachable or failed with an unrelated error")
    # Production absence of the ODIN_TEST-only refusal seam: pristine check first, then the probe.
    tree = make_ctl_tree(run, "absence")
    gk = f"-collection:gekko={tree / 'vendor' / 'gekko'}"
    pkg = tree / PKG
    ok, _ = run.stage("probe-absence-pristine", ["odin", "check", str(pkg), "-no-entry-point", gk, ATTRS])
    if not ok:
        run.problem("absence probe: pristine production copy does not compile")
        return
    (pkg / "zz_absence_probe.odin").write_text(
        "#+build darwin\npackage resident_app\n\nabsence_probe :: proc() -> u64 {\n"
        "\t_ = test_scope\n\t_, _, _ = test_scene_total()\n\treturn test_refuse_init_serial\n}\n",
        encoding="utf-8")
    ok, _ = run.stage("probe-absence", ["odin", "check", str(pkg), "-no-entry-point", gk, ATTRS], expect=1,
                      match=r"^(?=[\s\S]*Undeclared name: test_refuse_init_serial)"
                            r"(?=[\s\S]*Undeclared name: test_scope)"
                            r"(?=[\s\S]*Undeclared name: test_scene_total)")
    if not ok:
        run.problem("absence probe: a test-only seam is visible to production builds")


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
