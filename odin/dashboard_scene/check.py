#!/usr/bin/env python3
"""Verification driver for odin/dashboard_scene.

    mise exec -- python -B odin/dashboard_scene/check.py

Run from the repository root. It never invokes `mise run test`. Every stage is
one foreground command with its complete output kept in a fresh
`.raven/dashboard-scene.<random>/logs/`. `.raven/dashboard-scene-check.log` is
replaced atomically: first with a "running" record, finally with the verdict
and the run directory. A missing required artifact, failed stage, proof
failure, leak, unexpected exit, missing coverage or negative control that did
not fail is a failure; nothing is ever skipped silently.

STATUS: UNVERIFIED. This driver was written in a session where no build tool
could be executed. Its first real run may expose mistakes in the commands
(quint output file naming, odin flags) as well as in the code under test.
"""

import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import time
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
MODES = check_modes.select(("debug", "-debug"), ("speed", "-o:speed"))
PKG = ROOT / "odin" / "dashboard_scene"
RAVEN = ROOT / ".raven"
STATUS = RAVEN / "dashboard-scene-check.log"
ATTRS = "-custom-attribute:raven_checked,raven_wrap"
BAD_MEM = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
LEAK_RE = re.compile(r"leak|bad free|double free|use after free|out of bounds|bad memory", re.I)
TEST_OK_RE = r"(?i)(all .*tests? .*success|(\d+) of \2 tests? .*success|successful)"
MODEL = PKG / "model" / "dashboard_scene.qnt"
MAIN = "dashboard_scene"
# (step, stage name, init). Navigation and scrolling start from admitted Ready
# states; starting them in Loading made every key and wheel event "Disabled".
TLC_FAMILIES = [("t_nav", "tlc-nav", "t_init_ready"), ("t_filter", "tlc-filter", "t_init"), ("t_scroll", "tlc-scroll", "t_init_ready")]
OPS = {"resize", "active", "status", "source", "pointer", "wheel", "key"}
REQUIRED_FILES = [
    "state/geometry.odin", "state/layout.odin", "state/reducer.odin", "state/state_test.odin",
    "source.odin", "build.odin", "charts.odin", "colors.odin", "text_shape.odin", "scene.odin", "scene_test.odin", "replay_test.odin",
    "proofs/Verified.lean", "proofs/Main.lean.in", "oracle/main.odin", "model/dashboard_scene.qnt",
    "replay/decode/decode.odin", "replay/state/main.odin", "example/main.odin",
    "design.md", "implementation.md", "tests.md",
]


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def snapshot() -> dict[str, str]:
    return {str(p): sha(p) for p in sorted(PKG.rglob("*")) if p.is_file() and "__pycache__" not in p.parts}


# A crash or an unrelated compiler error must never satisfy a negative control.
CONTROL_FAILURES = {
    "control-viewport-guard": r"test_wheel_half_open_viewport\(\)\] expected .*\.sy to be 0, got 50",
    "control-cache-read-dropped": r"expected v\.total\.t\.read to be 62, got 0",
    "control-stale-pin": r"test_repeat_day_activation_unpins\(\)\] expected .*\.pin to be -1, got 5",
    "control-label-omitted": r'test_visible_labels_and_ink\(\)\] missing visible label "Daily cost \(USD\)"',
    "control-proof-bound": r"Verified\.lean:\d+:\d+: error: Type mismatch\s+Nat\.zero_le h\s+has type\s+0 ≤ h\s+but is expected to have type\s+0 \+ 1 ≤ h",
    "control-oracle-vector": r"MISMATCH production \d+: bar\|[^\n]*\noracle FAILED: 1 mismatches, 0 malformed, 0 coverage problems",
    "control-itf-state": r"tampered\.itf\.json step \d+: generation got \d+ want \d+",
    "control-itf-scene": r"tampered\.itf\.json step \d+ \([^)]+\): generation got \d+ want \d+",
    "control-itf-empty": r"empty\.itf\.json step -1: empty trace",
}


class Run:
    def __init__(self) -> None:
        RAVEN.mkdir(exist_ok=True)
        self.dir = (RAVEN / f"dashboard-scene.{secrets.token_hex(6)}").resolve()
        self.dir.mkdir(parents=True)
        (self.dir / "logs").mkdir()
        (self.dir / "traces").mkdir()
        self.stages: list[dict] = []
        self.log = open(self.dir / "check.log", "w", encoding="utf-8")
        self.publish("running", [])

    def publish(self, verdict: str, problems: list[str]) -> None:
        body = json.dumps({"verdict": verdict, "run_dir": str(self.dir), "problems": problems,
                           "stages": [{k: s[k] for k in ("stage", "exit", "expected", "ok", "log")} for s in self.stages]}, indent=2)
        tmp = STATUS.with_suffix(".tmp")
        tmp.write_text(body + "\n", encoding="utf-8")
        os.replace(tmp, STATUS)

    def say(self, msg: str) -> None:
        print(msg, flush=True)
        self.log.write(msg + "\n")
        self.log.flush()

    def stage(self, name: str, cmd: list[str], expect: int | None = 0, must_match: str | None = None,
              leak_scan: bool = False, env: dict | None = None, cwd: Path | None = None) -> tuple[bool, str]:
        """Check the process exit and the diagnostic specific to each mutation."""
        if expect is None:
            expect = 1
            must_match = CONTROL_FAILURES[name]
        path = self.dir / "logs" / f"{name}.log"
        t0 = time.time()
        e = dict(os.environ)
        e.update(env or {})
        try:
            proc = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=3000, env=e, cwd=cwd or ROOT)
            rc, out = proc.returncode, proc.stdout + proc.stderr
        except subprocess.TimeoutExpired:
            rc, out = -9999, "TIMEOUT"
        except FileNotFoundError as ex:
            rc, out = -9998, f"cannot execute: {ex}"
        ok = rc == expect
        if ok and must_match and not re.search(must_match, out):
            ok, out = False, out + f"\n[missing expected output /{must_match}/]"
        if ok and leak_scan and LEAK_RE.search(out):
            ok, out = False, out + "\n[memory problem reported]"
        path.write_text(f"$ {' '.join(map(str, cmd))}\n{out}\nexit {rc}\n[{'ok' if ok else 'FAIL'}]\n", encoding="utf-8")
        self.stages.append({"stage": name, "exit": rc, "expected": expect, "ok": ok,
                            "log": str(path), "secs": round(time.time() - t0, 1)})
        self.say(f"[{'ok' if ok else 'FAIL'}] {name} (exit {rc}) {path}")
        self.publish("running", [])
        return ok, out

    def finish(self, problems: list[str]) -> int:
        problems = sorted(set(problems))
        for s in self.stages:
            if not s["ok"]:
                problems.append(f"stage failed: {s['stage']} ({s['log']})")
            elif not Path(s["log"]).read_text(encoding="utf-8", errors="replace").rstrip().endswith("[ok]"):
                problems.append(f"incomplete log: {s['log']}")
        verdict = "PASS" if not problems else "FAIL"
        (self.dir / "manifest.json").write_text(json.dumps({"verdict": verdict, "problems": problems, "stages": self.stages}, indent=2))
        for p in problems:
            self.say(f"  - {p}")
        self.say(f"VERDICT {verdict}; run dir {self.dir}; aggregate log {self.dir / 'check.log'}; status {STATUS}")
        self.publish(verdict, problems)
        self.log.close()
        return 0 if verdict == "PASS" else 1


# ---------------------------------------------------------------- tools

def tlc_stage(run: Run, name: str, step: str, tinit: str) -> tuple[bool, str]:
    """Bounded TLC through the checkout Raven CLI, which alone picks the endpoint.

    Each call owns a private cwd, build root and TMPDIR under the run's managed
    .raven directory; failures are reported as they are, never retried."""
    base = run.dir / "tlc" / name
    for sub in ("cwd", "build", "tmp"):
        (base / sub).mkdir(parents=True, exist_ok=True)
    env = {"RAVEN_BUILD_ROOT": str(base / "build"), "TMPDIR": str(base / "tmp")}
    return run.stage(name, [str(RAVEN / "raven"), "quint", "verify", str(MODEL), "--main", MAIN, "--backend", "tlc",
                            "--init", tinit, "--step", step, "--invariant", "safe", "--max-steps", "6"],
                     env=env, cwd=base / "cwd")


def lean_env() -> dict:
    """Prepend the pinned Lean toolchain to PATH when mise knows it."""
    try:
        r = subprocess.run(["mise", "where", "github:leanprover/lean4"], capture_output=True, text=True, timeout=60)
        if r.returncode == 0 and r.stdout.strip():
            return {"PATH": str(Path(r.stdout.strip()) / "bin") + os.pathsep + os.environ["PATH"]}
    except (OSError, subprocess.TimeoutExpired):
        pass
    return {}


def odin_test(run: Run, name: str, pkg: Path, opt: str, extra: list[str] | None = None, expect: int | None = 0,
              must_match: str | None = TEST_OK_RE, env_names: str | None = None) -> tuple[bool, str]:
    cmd = ["odin", "test", str(pkg), "-vet", "-vet-packages:dashboard_scene,dashboard_state,decode,main", opt, BAD_MEM, ATTRS, f"-out:{run.dir / name}"] + (extra or [])
    if env_names:
        cmd.append(f"-define:ODIN_TEST_NAMES={env_names}")
    return run.stage(name, cmd, expect=expect, must_match=must_match if expect == 0 else None, leak_scan=expect == 0)


def odin_build(run: Run, name: str, pkg: Path, opt: str) -> tuple[bool, Path]:
    exe = run.dir / name
    ok, _ = run.stage(name + "-build", ["odin", "build", str(pkg), "-vet", "-vet-packages:dashboard_scene,dashboard_state,decode,main", opt, ATTRS, f"-out:{exe}"])
    return ok and exe.exists(), exe


def make_ctl_tree(run: Run, name: str) -> Path:
    """A copy of the package at the same relative depth, with symlinks to the siblings it imports."""
    base = run.dir / "ctl" / name
    (base / "odin").mkdir(parents=True)
    shutil.copytree(PKG, base / "odin" / "dashboard_scene", ignore=shutil.ignore_patterns("__pycache__"))
    (base / "odin" / "usage_windows").symlink_to(ROOT / "odin" / "usage_windows")
    (base / "odin" / "sys_metrics").symlink_to(ROOT / "odin" / "sys_metrics")
    (base / "vendor").symlink_to(ROOT / "vendor")
    return base / "odin" / "dashboard_scene"


def mutate(path: Path, old: str, new: str, problems: list[str], what: str) -> bool:
    text = path.read_text(encoding="utf-8")
    if text.count(old) != 1:
        problems.append(f"negative control {what}: pattern found {text.count(old)} times in {path.name}, want exactly 1")
        return False
    path.write_text(text.replace(old, new), encoding="utf-8")
    return True


# ---------------------------------------------------------------- main

def main() -> int:
    if not (ROOT / "mise.toml").exists() or not PKG.is_dir():
        print("CHECK FAILED: run from the repository root", file=sys.stderr)
        return 2
    run = Run()
    problems: list[str] = []
    before = snapshot()
    for tool in ("odin", "python3", "quint", "mise"):
        if shutil.which(tool) is None:
            problems.append(f"missing tool on PATH: {tool} (run via mise exec --)")
    if not (RAVEN / "raven").exists():
        problems.append("missing .raven/raven (the coordinator builds it with mise run build:port-raven)")
    for rel in REQUIRED_FILES:
        if not (PKG / rel).is_file():
            problems.append(f"required file missing: {PKG / rel}")
    if problems:
        return run.finish(problems)
    lenv = lean_env()
    lean = shutil.which("lean", path=lenv.get("PATH"))
    if lean is None:
        problems.append("lean not found (mise where github:leanprover/lean4)")
        return run.finish(problems)

    # 1. boundaries
    run.stage("ui-boundary", [sys.executable, "-B", "tests/ui_boundary.py"])

    # Vet every dashboard package. Generic imports in the shared Quint driver
    # can appear unused when the consumer instantiates only its ITF reader.
    # 2. Odin tests, each planned mode, -vet, bad memory fatal, no leaks.
    for mode, opt in MODES:
        odin_test(run, f"test-state-{mode}", PKG / "state", opt)
        odin_test(run, f"test-scene-{mode}", PKG, opt)

    # 3. Lean proofs and the executable oracle.
    run.stage("lean-prove", [str(RAVEN / "raven"), "lean", "prove", str(PKG / "proofs" / "Verified.lean")], env=lenv)
    run.stage("lean-compact", [str(RAVEN / "raven"), "lean", "prove", str(PKG / "proofs" / "Compact.lean")], env=lenv)
    oracle_src = run.dir / "Oracle.lean"
    oracle_src.write_text((PKG / "proofs" / "Verified.lean").read_text() + "\n" + (PKG / "proofs" / "Main.lean.in").read_text())
    _, vectors = run.stage("lean-oracle-vectors", [lean, "--run", str(oracle_src)], env=lenv, must_match=r"count\|")
    vec = run.dir / "vectors.txt"
    vec.write_text(vectors)
    ok_o, oracle = odin_build(run, "oracle", PKG / "oracle", "-debug")
    if ok_o:
        run.stage("oracle-compare", [str(oracle), str(vec)], must_match=r"(?i)oracle ok", leak_scan=True)
    for mode, opt in MODES[1:]:
        ok_ob, oracle_opt = odin_build(run, f"oracle-{mode}", PKG / "oracle", opt)
        if ok_ob:
            run.stage(f"oracle-compare-{mode}", [str(oracle_opt), str(vec)], must_match=r"(?i)oracle ok", leak_scan=True)

    # 4. Quint: typecheck, directed runs, seeded random runs, witnesses, bounded TLC.
    q = str(MODEL)
    run.stage("quint-typecheck", ["quint", "typecheck", q])
    tdir = run.dir / "traces"
    (tdir / "directed").mkdir()
    run.stage("quint-directed", ["quint", "test", q, "--main", MAIN, "--backend", "rust", "--match", ".*Run",
                                 f"--out-itf={tdir}/directed/{{test}}.itf.json"], must_match=r"[1-9]\d* passing")
    # Keep the partial-control witness separate from the legacy Run selection.
    run.stage("quint-partial-control", ["quint", "test", q, "--main", MAIN, "--backend", "rust", "--match", "^partialControl$",
                                       f"--out-itf={tdir}/directed/{{test}}.itf.json"], must_match=r"[1-9]\d* passing")
    for seed in (20261215, 7, 424242):
        run.stage(f"quint-random-{seed}", ["quint", "run", q, "--main", MAIN, "--backend", "rust", "--invariant", "safe",
                                           "--max-samples", "100", "--max-steps", "40", "--n-traces", "5", "--seed", str(seed),
                                           f"--out-itf={tdir / f'random{seed}_{{seq}}.itf.json'}"])
    witnesses = re.findall(r"^\s*val (w_\w+)\b", MODEL.read_text(encoding="utf-8"), re.M)
    if len(witnesses) < 20:
        problems.append(f"model declares only {len(witnesses)} witnesses")
    # Random traces rarely contain two matched clicks or a complete scroll
    # into a narrow plot. Exercise these paths with real, guarded inputs.
    guided = {
        "w_empty": ("init_wide", "seek_empty"),
        "w_scrolled_x": ("init_narrow", "seek_horizontal"),
        "w_wheel_x": ("init_narrow", "seek_horizontal"),
    }
    for w in witnesses:
        init, step = guided.get(w, ("init", "step"))
        # A witness invariant must be VIOLATED: its counterexample proves the state is reachable.
        run.stage(f"witness-{w}", ["quint", "run", q, "--main", MAIN, "--backend", "rust", "--invariant", w,
                                   "--init", init, "--step", step, "--max-samples", "1" if w in guided else "2000",
                                   "--max-steps", "40", "--seed", "20261215", f"--out-itf={tdir / f'witness_{w}.itf.json'}"],
                  expect=1, must_match=rf"❌ {w}\b")
    for step, name, tinit in TLC_FAMILIES:
        tlc_stage(run, name, step, tinit)

    # 5. ITF replay against the real production transitions.
    traces = sorted(tdir.rglob("*.itf.json"))
    directed = [t for t in traces if "directed" in t.parts]
    random_ = [t for t in traces if t.name.startswith("random")]
    wit = [t for t in traces if t.name.startswith("witness_")]
    if len(directed) < 12:
        problems.append(f"only {len(directed)} directed ITF traces (want at least 12)")
    if len(random_) != 15:
        problems.append(f"expected 15 random ITF traces, got {len(random_)}")
    if len(wit) < len(witnesses):
        problems.append(f"only {len(wit)} witness traces for {len(witnesses)} witnesses")
    replay_ok, replay_exe = odin_build(run, "replay-state", PKG / "replay" / "state", "-debug")
    stats = {"states": 0, "rejected": 0, "quits": 0, "applied": 0}
    ops_seen: set[str] = set()
    rejects_seen: set[str] = set()
    if replay_ok and traces:
        ok_r, out = run.stage("replay-state", [str(replay_exe)] + [str(t) for t in traces], must_match=r"replay-state ok", leak_scan=True)
        for m in re.finditer(r"states=(\d+) applied=(\d+) rejected=(\d+) quits=(\d+)", out):
            for k, v in zip(("states", "applied", "rejected", "quits"), m.groups()):
                stats[k] += int(v)
        for t in traces:
            try:
                for st in json.loads(t.read_text(encoding="utf-8"))["states"]:
                    ops_seen.add(st["ev"]["op"])
                    if st["ev"].get("reject"):
                        rejects_seen.add(st["ev"]["reject"])
            except (ValueError, KeyError, TypeError) as ex:
                problems.append(f"unreadable trace {t}: {ex}")
        if stats["applied"] < 300:
            problems.append(f"replay applied only {stats['applied']} transitions (want at least 300)")
        if stats["quits"] < 1:
            problems.append("replay never saw a Quit transition")
        for need in ("Invalid", "Disabled", "Ignored"):
            if need not in rejects_seen:
                problems.append(f"replay never saw a {need} rejection")
        if not (OPS - {"init"}) <= ops_seen:
            problems.append(f"replay never saw operations {sorted(OPS - ops_seen)}")
    # Scene replay: a bounded list (argv length) of directed, random and witness traces.
    chosen = directed + random_[:6] + wit
    if chosen:
        define = "-define:DASHBOARD_TRACES=" + ",".join(str(t) for t in chosen)
        for mode, opt in MODES:
            odin_test(run, f"replay-scene-{mode}", PKG, opt, extra=[define], env_names="replay_scene_traces", must_match=r"replay-scene ok")

    # 6. Windowed example: compiled and linked, never started.
    ok_e, example = odin_build(run, "example", PKG / "example", MODES[-1][1])
    if ok_e:
        ok_l, otool = run.stage("example-otool", ["otool", "-L", str(example)])
        if ok_l and "Metal" not in otool:
            problems.append("example does not link the Gekko Metal path (unexpected)")

    # 7. Negative controls on copies. Only meaningful from a clean baseline.
    if any(not s["ok"] for s in run.stages):
        problems.append("negative controls skipped: baseline not clean")
    else:
        # Odin source mutations: each copy's own test suite must fail.
        controls = [
            ("viewport-guard", "scene.odin", "x < f64(s.st.vp.w)", "x <= f64(s.st.vp.w)"),
            ("cache-read-dropped", "source.odin", "p.cache_creation_tokens, p.cache_read_tokens, est", "p.cache_creation_tokens, 0, est"),
            ("stale-pin", "state/reducer.odin", "n.pin = -1 if n.pin == index else index", "n.pin = index"),
            ("label-omitted", "charts.odin", '"Daily cost (USD)" if ci == 0', '"Daily cost" if ci == 0'),
        ]
        control_tests = {
            "viewport-guard": "test_wheel_half_open_viewport",
            "cache-read-dropped": "test_fixture_totals",
            "stale-pin": "test_repeat_day_activation_unpins",
            "label-omitted": "test_visible_labels_and_ink",
        }
        for name, rel, old, new in controls:
            tree = make_ctl_tree(run, name)
            if mutate(tree / rel, old, new, problems, name):
                ok, _ = odin_test(run, f"control-{name}", tree, "-debug", expect=None, env_names="dashboard_scene." + control_tests[name])
                if not ok:
                    problems.append(f"negative control {name}: mutated copy did not fail (ineffective control)")
        # Corrupted proved bound: Lean must reject it.
        tree = make_ctl_tree(run, "proof-bound")
        if mutate(tree / "proofs" / "Verified.lean", "barLen h v p ≤ h := by", "barLen h v p + 1 ≤ h := by", problems, "proof-bound"):
            ok, _ = run.stage("control-proof-bound", [str(RAVEN / "raven"), "lean", "prove", str(tree / "proofs" / "Verified.lean")], expect=None, env=lenv)
            if not ok:
                problems.append("negative control proof-bound: corrupted theorem still proved")
        # Corrupted oracle vector: the Odin oracle must disagree.
        bad = run.dir / "vectors-bad.txt"
        lines = vectors.splitlines()
        for i, ln in enumerate(lines):
            if ln.startswith("bar|"):
                parts = ln.split("|")
                parts[-1] = str(int(parts[-1]) + 1) if parts[-1].lstrip("-").isdigit() else parts[-1] + "0"
                lines[i] = "|".join(parts)
                break
        else:
            problems.append("negative control oracle-vector: no bar| line to corrupt")
        bad.write_text("\n".join(lines) + "\n")
        if ok_o:
            ok, _ = run.stage("control-oracle-vector", [str(oracle), str(bad)], expect=None)
            if not ok:
                problems.append("negative control oracle-vector: corrupted vector still accepted")
        # Corrupted ITF field: both replays must reject.
        victim = next((t for t in directed), None)
        if victim and replay_ok:
            doc = json.loads(victim.read_text(encoding="utf-8"))
            st = doc["states"][-1]["st"]
            st["gen"] = {"#bigint": str(int(st["gen"]["#bigint"]) + 1)}
            tampered = run.dir / "traces" / "tampered.itf.json"
            tampered.write_text(json.dumps(doc), encoding="utf-8")
            ok, _ = run.stage("control-itf-state", [str(replay_exe), str(tampered)], expect=None)
            if not ok:
                problems.append("negative control itf-state: corrupted trace was accepted by the state replay")
            ok, _ = odin_test(run, "control-itf-scene", PKG, "-debug", extra=[f"-define:DASHBOARD_TRACES={tampered}"],
                              expect=None, env_names="replay_scene_traces")
            if not ok:
                problems.append("negative control itf-scene: corrupted trace was accepted by the scene replay")
        # An empty trace must be rejected too.
        empty = run.dir / "traces" / "empty.itf.json"
        empty.write_text('{"vars":["st","prev","ev","obs","lay"],"states":[]}', encoding="utf-8")
        if replay_ok:
            ok, _ = run.stage("control-itf-empty", [str(replay_exe), str(empty)], expect=None)
            if not ok:
                problems.append("negative control itf-empty: empty trace accepted")

    # 8. Originals must be untouched by the controls.
    if snapshot() != before:
        problems.append("package sources changed during the run")
    return run.finish(problems)


if __name__ == "__main__":
    sys.exit(main())
