#!/usr/bin/env python3
"""Verification driver for odin/dashboard_paint.

    mise exec -- python -B odin/dashboard_paint/check.py

Run from the repository root. Every stage is one foreground command with its
complete output in a private Raven run directory. The shared index
`dashboard-paint-check.log` is published atomically: `running`
first, then the terminal verdict. An older run never overwrites a newer run's
index. Missing tools, missing hardware, incomplete logs, skipped evidence, an
unchanged mutant or a surviving negative control are failures, never skips.

It never invokes `mise run test` recursively; that integration gate is a
separate command the coordinator runs.

STATUS: UNVERIFIED. This driver was written in a session where no build tool
could be executed (every odin/quint/lean/mise invocation was refused). Its
first real run may expose mistakes in commands, regexes and quint/odin flags
as well as in the code under test. The sections reporting proof scope, model
coverage, native pixels, resource accounting and smoke are kept separate in the
manifest so none can silently stand in for another.
"""

from concurrent.futures import ThreadPoolExecutor
import hashlib
from threading import Lock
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
import raven_paths
import fault_controls
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
PKG = Path("odin/dashboard_paint")
SCENE = Path("odin/dashboard_scene")
EXAMPLE = SCENE / "example"
INDEX_NAME = "dashboard-paint-check.log"
MODEL = PKG / "model" / "dashboard_paint.qnt"
MAIN = "dashboard_paint"
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"

VET = ["-vet", "-vet-packages:dashboard_paint,dashboard_scene,dashboard_state,decode,main"]
ATTRS = "-custom-attribute:raven_checked,raven_wrap"
MODES = dict(check_modes.select(("debug", ["-debug", "-o:none"]), ("speed", ["-o:speed"])))
LAST = list(MODES)[-1]
TEST_DEFS = [
    "-define:ODIN_TEST_TRACK_MEMORY=true",
    "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
    "-define:ODIN_TEST_THREADS=1",
]
HOOKS = ["-define:DASHBOARD_PAINT_TEST_HOOKS=true", "-define:SCENE_PAINT_TEST_HOOKS=true"]
LEAK_RE = re.compile(r"leak|bad free|double free|use after free|out of bounds|bad memory|validation (error|failure)", re.I)
CRASH_RE = re.compile(r"\[FATAL\]|Bounds check failed|SIGSEGV|SIGABRT|SIGILL|SIGBUS|Segmentation fault|Illegal instruction|Trace/BPT trap|panic:")
# The replay executables run under a tracking allocator and must report aggregate coverage:
# captured and released pixels and at least one injected Completion failure.
REPLAY_OK = r"(?s)replay-paint coverage captured=[1-9]\d* released=[1-9]\d* gpu_faults=[1-9]\d*\nreplay-paint ok"
HOOKS_MARKER =r"dashboard_paint hooks sites=9 cold=9 warm=7 consumed=16"
COMPILE_ERR_RE =re.compile(r"\.odin\(\d+:\d+\)\s+(Syntax )?Error:")
SMOKE_TIMEOUT = 90
STAGE_TIMEOUT = 3000

REQUIRED_FILES = [
    "decide.odin", "paint.odin", "hooks.odin", "paint_test.odin", "oracle_test.odin", "recovery_test.odin", "hooks_test.odin",
    "proofs/Verified.lean", "proofs/Main.lean.in", "model/dashboard_paint.qnt",
    "replay/main.odin", "consumer/main.odin", "check.py",
    "design.md", "design-review.md", "implementation.md",
]


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


GUARDED = [PKG, SCENE, Path("odin/usage_windows"), Path("vendor/gekko/scene_paint"), Path("vendor/gekko/window"),
           Path("vendor/gekko/text"), Path("vendor/gekko/ui"), Path("vendor/gekko/bridge"), Path("vendor/raven/quint-odin"),
           Path("mise.toml")]


def snapshot() -> dict[str, str]:
    out: dict[str, str] = {}
    for g in GUARDED:
        files = [g] if g.is_file() else sorted(p for p in g.rglob("*") if p.is_file() and "__pycache__" not in p.parts)
        for p in files:
            out[str(p)] = sha(p)
    return out


def lean_failure_matches(source: Path, output: str, expected: dict[str, str]) -> bool:
    """Require proof failures in the mutated file at the specified declarations."""
    lines = source.read_text(encoding="utf-8").splitlines()
    locations = {}
    current = None
    for n, line in enumerate(lines, 1):
        decl = re.match(r"^theorem (\w+)\b", line)
        if decl:
            current = decl[1]
        elif line and not line[0].isspace():
            current = None
        locations[n] = current
    seen = set()
    for line in output.splitlines():
        if "error:" not in line:
            continue
        m = re.fullmatch(r"(.+):(\d+):\d+: error: (.+)", line)
        if not m or Path(m[1]).resolve() != source.resolve():
            return False
        name = locations.get(int(m[2]))
        if expected.get(name) != m[3]:
            return False
        seen.add(name)
    return seen == set(expected) and bool(seen)


class Run:
    def __init__(self) -> None:
        self.stage_lock = Lock()
        self.started = time.time()
        self.id = f"{int(self.started * 1000)}-{secrets.token_hex(4)}"
        self.dir = raven_paths.run_dir("dashboard-paint")
        self.index = self.dir.parent / INDEX_NAME
        (self.dir / "logs").mkdir()
        (self.dir / "traces").mkdir()
        (self.dir / "images").mkdir()
        self.stages: list[dict] = []
        self.sections: dict[str, list[str]] = {"proof": [], "model": [], "pixels": [], "resources": [], "smoke": []}
        self.log = open(self.dir / "check.log", "w", encoding="utf-8")
        self.previous = self.read_index()
        self.publish("running", [])

    # -- shared index -----------------------------------------------------
    def read_index(self) -> dict | None:
        try:
            return json.loads(self.index.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return None

    def publish(self, verdict: str, problems: list[str], final: bool = False) -> None:
        cur = self.read_index()
        if cur and cur.get("run_id") != self.id and cur.get("started", 0) > self.started:
            return  # a newer run owns the index
        body = {
            "verdict": verdict, "run_id": self.id, "started": self.started, "run_dir": str(self.dir),
            "manifest": str(self.dir / "manifest.json"), "problems": problems,
            "complete": final, "completion_marker": "DASHBOARD_PAINT_CHECK_COMPLETE" if final else "",
            "stages": [{k: s[k] for k in ("stage", "exit", "expected", "ok", "log")} for s in self.stages],
        }
        tmp = self.dir / "index.tmp"
        tmp.write_text(json.dumps(body, indent=2) + "\n", encoding="utf-8")
        os.replace(tmp, self.index)

    def say(self, msg: str) -> None:
        print(msg, flush=True)
        self.log.write(msg + "\n")
        self.log.flush()

    # -- one foreground command ---------------------------------------------
    def stage(self, name: str, cmd: list, expect: int | None = 0, must_match: str | None = None,
              must_not_match: str | None = None, leak_scan: bool = False, env: dict | None = None,
              timeout: int = STAGE_TIMEOUT, section: str | None = None,
              lean_errors: dict[str, str] | None = None, cwd: Path | None = None) -> tuple[bool, str]:
        """expect=None means 'any nonzero exit' (negative controls)."""
        path = self.dir / "logs" / f"{name}.log"
        # Index the log path before the command starts.
        with self.stage_lock:
            self.stages.append({"stage": name, "exit": None, "expected": "nonzero" if expect is None else expect,
                                "ok": False, "log": str(path), "secs": 0})
            rec = self.stages[-1]
            path.write_text(f"$ {' '.join(map(str, cmd))}\n[running]\n", encoding="utf-8")
            self.publish("running", [])
        t0 = time.time()
        e = dict(os.environ)
        e.update(env or {})
        try:
            proc = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, errors="replace",
                                  timeout=timeout, env=e, cwd=cwd or ROOT)  # run() terminates and reaps on timeout
            rc, out = proc.returncode, proc.stdout + proc.stderr
        except subprocess.TimeoutExpired as ex:
            rc, out = -9999, f"TIMEOUT after {timeout}s (terminated and reaped)\n{ex.stdout or ''}{ex.stderr or ''}"
        except FileNotFoundError as ex:
            rc, out = -9998, f"cannot execute: {ex}"
        ok = (rc != 0 and rc > -9000) if expect is None else rc == expect
        # A negative control must fail its named assertion, never crash: a runtime crash or
        # bounds failure also exits nonzero and its leak dump can match loose patterns.
        if ok and expect is None and CRASH_RE.search(out):
            ok, out = False, out + "\n[crash instead of an assertion failure]"
        if ok and lean_errors is not None and (rc != 1 or not lean_failure_matches(Path(cmd[-1]), out, lean_errors)):
            ok, out = False, out + "\n[expected Lean proof failures: " + str(lean_errors) + "]"
        if ok and must_match and not re.search(must_match, out):
            ok, out = False, out + f"\n[missing expected output /{must_match}/]"
        if ok and must_not_match and re.search(must_not_match, out):
            ok, out = False, out + f"\n[forbidden output /{must_not_match}/]"
        if ok and leak_scan and LEAK_RE.search(out):
            ok, out = False, out + "\n[memory or validation problem reported]"
        path.write_text(f"$ {' '.join(map(str, cmd))}\n{out}\nexit {rc}\n[{'ok' if ok else 'FAIL'}]\n", encoding="utf-8")
        with self.stage_lock:
            rec.update(exit=rc, ok=ok, secs=round(time.time() - t0, 1))
            if section:
                self.sections[section].append(f"{'ok' if ok else 'FAIL'} {name}")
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
        code = 0 if verdict == "PASS" else 1
        (self.dir / "manifest.json").write_text(json.dumps({
            "verdict": verdict, "exit_code": code, "problems": problems, "stages": self.stages,
            "sections": self.sections, "previous_index": self.previous,
            "versions": self.versions if hasattr(self, "versions") else {},
            "seeds": {"quint_random": [7, 20261215]},
            "completion_marker": "DASHBOARD_PAINT_CHECK_COMPLETE",
        }, indent=2), encoding="utf-8")
        for p in problems:
            self.say(f"  - {p}")
        for k, v in self.sections.items():
            self.say(f"  section {k}: {len([x for x in v if x.startswith('ok')])}/{len(v)} ok")
        self.say(f"VERDICT {verdict}; run dir {self.dir}; aggregate log {self.dir / 'check.log'}; index {self.index}")
        self.say("DASHBOARD_PAINT_CHECK_COMPLETE")
        self.log.close()
        self.publish(verdict, problems, final=True)
        return code


# ---------------------------------------------------------------- tools


def lean_env() -> tuple[dict, str | None]:
    """Resolve the pinned Lean 4.36.0 through mise; refuse substitutes."""
    try:
        r = subprocess.run(["mise", "where", "github:leanprover/lean4"], capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return {}, None
    if r.returncode != 0 or not r.stdout.strip():
        return {}, None
    binp = Path(r.stdout.strip()) / "bin"
    env = {"RAVEN_TOOL_LEAN": str(binp / "lean")}
    lean = binp / "lean"
    return env, str(lean) if lean.exists() else None


def lean_dirs(run: Run, tag: str) -> dict:
    """Fresh absolute olean/out directories per proof or mutant."""
    base = run.dir / "lean" / tag
    (base / "olean").mkdir(parents=True)
    (base / "out").mkdir()
    return {"RAVEN_LEAN_OLEAN": str(base / "olean"), "LEAN_PATH": str(base / "olean"), "RAVEN_LEAN_OUT": str(base / "out")}


def count_tests(*files: Path) -> int:
    return sum(len(re.findall(r"^\s*@\(test\)", f.read_text(encoding="utf-8"), re.M)) for f in files)


def finished_count(out: str) -> int | None:
    m = re.search(r"Finished (\d+) tests?", out)
    return int(m.group(1)) if m else None


def odin_test(run: Run, name: str, pkg: Path, mode: str, extra: list | None = None, expect: int | None = 0,
              must_match: str | None = None, names: str | None = None, section: str | None = None,
              must_not_match: str | None = None) -> tuple[bool, str]:
    cmd = ["odin", "test", pkg, *VET, *MODES[mode], ATTRS, *TEST_DEFS, f"-out:{run.dir / name}"] + (extra or [])
    if names:
        cmd.append(f"-define:ODIN_TEST_NAMES={names}")
    return run.stage(name, cmd, expect=expect, must_match=must_match, must_not_match=must_not_match,
                     leak_scan=expect == 0, section=section)


def odin_build(run: Run, name: str, pkg: Path, mode: str, extra: list | None = None) -> tuple[bool, Path]:
    exe = run.dir / name
    ok, _ = run.stage(name + "-build", ["odin", "build", pkg, *VET, *MODES[mode], ATTRS, f"-out:{exe}"] + (extra or []))
    return ok and exe.exists(), exe


def make_tree(run: Run, name: str) -> Path:
    """A copy of dashboard_paint and dashboard_scene at the same relative depth with symlinks to read-only siblings."""
    base = run.dir / "ctl" / name
    (base / "odin").mkdir(parents=True)
    ign = shutil.ignore_patterns("__pycache__")
    shutil.copytree(PKG, base / "odin" / "dashboard_paint", ignore=ign)
    shutil.copytree(SCENE, base / "odin" / "dashboard_scene", ignore=ign)
    (base / "odin" / "usage_windows").symlink_to(ROOT / "odin" / "usage_windows")
    (base / "odin" / "sys_metrics").symlink_to(ROOT / "odin" / "sys_metrics")
    (base / "odin" / "dashboard_surface").symlink_to(ROOT / "odin" / "dashboard_surface")
    (base / "vendor").symlink_to(ROOT / "vendor")
    (base / "bin").symlink_to(ROOT / "bin")  # deps.py runs the checkout Raven CLI
    return base


IMPORT_RE = re.compile(r'^\s*import\s+(?:\w+\s+)?"([^"]+)"', re.M)
PARSE_ONLY = ("replay/decode", "quint-odin")


def parse_only_importers(run: Run, problems: list[str]) -> None:
    """File-level evidence that the verification-only packages (replay/decode, quint-odin) are
    imported solely by test files and replay executables, never by a production file of the
    painter, the scene, its state package, the consumer or the example. deps.py reports the
    package closure of the test build, which includes dashboard_scene/replay_test.odin."""
    production = [p for d in (PKG, PKG / "consumer", SCENE, SCENE / "state", EXAMPLE) for p in sorted(d.glob("*.odin"))
                  if not p.name.endswith("_test.odin")]
    importers: dict[str, list[str]] = {}
    for p in sorted(Path("odin").rglob("*.odin")):
        for imp in IMPORT_RE.findall(p.read_text(encoding="utf-8")):
            if any(imp.endswith(x) or x in imp for x in PARSE_ONLY):
                importers.setdefault(str(p), []).append(imp)
    offenders = [str(p) for p in production if str(p) in importers]
    evidence = {"parse_only": PARSE_ONLY, "importers": importers, "production_files_checked": [str(p) for p in production],
                "production_importers": offenders}
    path = run.dir / "logs" / "parse-only-importers.log"
    ok = not offenders and str(SCENE / "replay_test.odin") in importers
    path.write_text(f"{json.dumps(evidence, indent=2)}\n[{'ok' if ok else 'FAIL'}]\n", encoding="utf-8")
    run.stages.append({"stage": "parse-only-importers", "exit": 0 if ok else 1, "expected": 0, "ok": ok, "log": str(path), "secs": 0})
    run.say(f"[{'ok' if ok else 'FAIL'}] parse-only-importers {path}")
    if offenders:
        problems.append(f"production files import verification-only packages: {offenders}")
    if str(SCENE / "replay_test.odin") not in importers:
        problems.append("expected odin/dashboard_scene/replay_test.odin to be the only test importer of replay/decode")


def mutate(path: Path, old: str, new: str, problems: list[str], what: str) -> bool:
    text = path.read_text(encoding="utf-8")
    if text.count(old) != 1:
        problems.append(f"negative control {what}: pattern found {text.count(old)} times in {path.name}, want exactly 1")
        return False
    path.write_text(text.replace(old, new), encoding="utf-8")
    return True


# ---------------------------------------------------------------- mutants

# (name, file relative to the copied package, old, new, test name, failure regex)
RUNTIME_MUTANTS = [
    ("omit-all-labels", "paint.odin", "labels     = used,", "labels     = nil,",
     "test_states_1x_and_2x", r"(?i)label ink mismatch|fills-only control passed|ink"),
    ("shift-pen", "paint.odin", "baseline = l.pen,", "baseline = [2]f64{l.pen[0] + 3, l.pen[1]},",
     "test_states_1x_and_2x", r"(?i)label ink mismatch|outside label coverage"),
    ("change-tint", "paint.odin", "tint     = l.color,", "tint     = [4]f32{1, 0, 0, 1},",
     "test_states_1x_and_2x", r"(?i)label ink mismatch|outside label coverage"),
    ("change-family", "paint.odin", "family   = scene.FONT_FAMILY,", 'family   = "Menlo",',
     "test_states_1x_and_2x", r"(?i)label ink mismatch|outside label coverage"),
    ("change-size", "paint.odin", "size_pt  = l.size,", "size_pt  = l.size + 2,",
     "test_states_1x_and_2x", r"(?i)label ink mismatch|outside label coverage"),
    ("change-scale", "paint.odin", "scale      = f64(vp.scale),", "scale      = f64(vp.scale) + 1,",
     "test_states_1x_and_2x", r"expected a\.width to be \d+, got \d+|expected err to be None, got (Bad_Input|Metal|Capacity)"),
    ("widen-clip", "paint.odin", "f32(l.clip.w), f32(l.clip.h)}", "f32(l.clip.w) + 400, f32(l.clip.h) + 400}",
     "test_clip_cuts_ink",
     # One outside-coverage report per scale; the second lies beyond the 320 px wide 1x image.
     r"(?s)outside label coverage: [1-9]\d* first \(\d{1,3},\d+\).*outside label coverage: [1-9]\d* first \((?:3[2-9]\d|[4-9]\d\d),"),
    ("one-short-storage", "decide.odin", "return n >= 0 && n <= capacity", "return n >= 0 && n < capacity",
     "test_label_budget_boundaries", r"(?i)Capacity|expected"),
    ("suppress-scratch-clear", "paint.odin", "\t\tused[i] = {}\n\t}\n\tfor i in 0 ..< n {", "\t\t_ = i\n\t}\n\tfor i in 0 ..< n {",
     "test_label_budget_boundaries", r"(?i)scratch must be zero"),
    ("accept-foreign-identity", "decide.odin", "return !has_bound || bound == candidate", "return true",
     "test_foreign_scene_and_failed_paint_do_not_advance", r"(?i)Not_Ready|expected"),
    ("advance-on-failed-paint", "paint.odin", "\tif e != .None {\n\t\treturn {}, e\n\t}\n\t// Infallible",
     "\tif e != .None {\n\t\tst.sequence = req.generation\n\t\treturn {}, e\n\t}\n\t// Infallible",
     "test_allocation_sweep_with_recovery", r"(?i)expected|sequence"),
    ("leak-an-owner", "paint.odin", "\t\tdelete(st.scratch, allocator)\n", "\t\t_ = allocator\n",
     "test_label_budget_boundaries", r"(?i)leak|memory"),
    # Breaks the independent oracle's source-over blend (translucent fills lose the destination),
    # keeping the real fills-only capture intact: the comparison must disagree. (A different clear
    # color on the capture is NOT observable: opaque full-viewport fills cover it, which the
    # previous version of this control demonstrated by passing.)
    ("independent-fill-oracle", "paint_test.odin", "round_byte(src[ch] + d * (1 - a))",
     "round_byte(src[ch] + d)",
     "test_states_1x_and_2x", r"fills differ from independent raster"),
    # A failed growth capture must not publish the new extent.
    ("publish-extent-before-paint", "paint.odin", "\te: gp.Error\n\tif has_frame {",
     "\tst.w, st.h, st.scale = vp.w, vp.h, vp.scale\n\te: gp.Error\n\tif has_frame {",
     "test_failed_capture_after_resize_and_growth_sweep", r"expected observe_vp\(&p\) to be"),
    # A warm repeat must not allocate more than its one owned output.
    ("alloc-per-warm-capture", "paint.odin", "\tused := st.scratch[:n]",
     "\t_ = make([]byte, 8, st.allocator)\n\tused := st.scratch[:n]",
     "test_warm_repeat_is_byte_identical", r"expected pc\.count - painter_allocs_before to be 100"),
]


# (name, file, old, new): each must make test_lean_oracle_rows report a mismatch.
ORACLE_MUTANTS = [
    ("seq-off-by-one", "decide.odin", "return seq == max(u64)", "return seq == max(u64) - 1"),
    ("count-fits-strict", "decide.odin", "count <= max(int) / stride", "count < max(int) / stride"),
    ("viewport-skips-product", "decide.odin", "return w * scale <= MAX_AXIS && h * scale <= MAX_AXIS", "return true"),
    ("submit-capacity-code", "decide.odin", "return 5, .Capacity", "return 5, .Bad_Input"),
    ("init-live-code", "decide.odin", "return 2, .Already_Initialized", "return 2, .Bad_Input"),
    ("list-fits-short", "decide.odin", "return n >= 0 && n <= capacity", "return n >= 0 && n < capacity"),
]


# ---------------------------------------------------------------- main


def main() -> int:
    if not Path("mise.toml").exists() or not PKG.is_dir():
        print("CHECK FAILED: run from the repository root", file=sys.stderr)
        return 2
    run = Run()
    if run.previous:
        run.say(f"previous index: verdict={run.previous.get('verdict')} run_dir={run.previous.get('run_dir')} "
                f"problems={len(run.previous.get('problems', []))}")
        for p in run.previous.get("problems", [])[:20]:
            run.say(f"  previous problem: {p}")
    problems: list[str] = []
    before = snapshot()
    for tool in ("odin", "python3", "quint", "mise"):
        if shutil.which(tool) is None:
            problems.append(f"missing tool on PATH: {tool} (run via mise exec --)")
    if not (raven_paths.RAVEN).exists():
        problems.append("missing bin/raven; run mise run build:cli")
    for rel in REQUIRED_FILES:
        if not (PKG / rel).is_file():
            problems.append(f"required file missing: {PKG / rel}")
    if not (Path("vendor/gekko/scene_paint/paint.odin")).is_file():
        problems.append("the real Gekko development checkout is missing (vendor/gekko/scene_paint)")
    if problems:
        return run.finish(problems)
    lenv, lean = lean_env()
    if lean is None:
        problems.append("lean not found (mise where github:leanprover/lean4)")
        return run.finish(problems)
    versions = {}
    for name, cmd in (("odin", ["odin", "version"]), ("quint", ["quint", "--version"]), ("lean", [lean, "--version"])):
        r = subprocess.run(cmd, capture_output=True, text=True, env={**os.environ, **lenv})
        versions[name] = (r.stdout + r.stderr).strip()
    run.versions = versions
    if "4.36.0" not in versions["lean"]:
        problems.append(f"lean must report 4.36.0, got {versions['lean']!r}")

    # 1. boundaries -------------------------------------------------------------
    run.stage("ui-boundary", [sys.executable, "-B", "tests/ui_boundary.py"])
    runtime_src = [PKG / n for n in ("decide.odin", "paint.odin", "hooks.odin")] + [EXAMPLE / "main.odin"]
    for f in runtime_src:
        text = f.read_text(encoding="utf-8")
        for bad in ("vendor/gekko/gpu", "vendor/gekko/bridge", "vendor/gekko/metal", "vendor/gekko/text", "vendor/gekko/ui\"",
                    "darwin/Metal", "core:sys/darwin"):
            if bad in text:
                problems.append(f"{f}: forbidden import/token {bad!r}")
        for field in ("renderer", "command_buffer", "encoder", "pass"):
            if re.search(rf"\bf\.{field}\b|\bframe\.{field}\b", text):
                problems.append(f"{f}: app-side access to frame.{field}")

    # 2. dependency closures (baseline of the ORIGINAL example first) -----------------
    orig = run.dir / "orig-example"
    tree = make_tree(run, "orig")
    git_orig = subprocess.run(["git", "show", f"HEAD:{EXAMPLE / 'main.odin'}"], capture_output=True, text=True)
    if git_orig.returncode == 0:
        (tree / "odin" / "dashboard_scene" / "example" / "main.odin").write_text(git_orig.stdout, encoding="utf-8")
        ok, out = run.stage("deps-original-example", [sys.executable, "-B", ROOT / DEPS, Path("odin") / "dashboard_scene" / "example",
                                                       "--attribute", "raven_checked", "--attribute", "raven_wrap"], cwd=tree)
    else:
        problems.append("cannot read the original example from git HEAD for the pre-migration deps baseline")
    ok, out = run.stage("deps-migrated-example", [sys.executable, "-B", DEPS, EXAMPLE, "--attribute", "raven_checked", "--attribute", "raven_wrap",
                                                    "--require", "vendor/gekko/scene_paint", "--require", str(PKG),
                                                    "--forbid", str(PKG / "replay"), "--forbid", str(PKG / "proofs"),
                                                    "--forbid", str(PKG / "model"), "--forbid", str(PKG / "consumer")])
    run.stage("deps-package", [sys.executable, "-B", DEPS, PKG, "--attribute", "raven_checked", "--attribute", "raven_wrap",
                               "--require", "vendor/gekko/scene_paint", "--forbid", str(PKG / "replay"),
                               "--forbid", str(PKG / "proofs"), "--forbid", str(PKG / "model")])
    run.stage("deps-consumer", [sys.executable, "-B", DEPS, PKG / "consumer", "--attribute", "raven_checked", "--attribute", "raven_wrap",
                                "--require", "vendor/gekko/scene_paint", "--forbid", str(PKG / "replay"),
                                "--forbid", str(PKG / "proofs"), "--forbid", str(PKG / "model")])
    parse_only_importers(run, problems)
    for f in sorted(PKG.glob("*_test.odin")) + sorted(PKG.rglob("*_test.odin")):
        if "#+test" not in f.read_text(encoding="utf-8").split("package", 1)[0]:
            problems.append(f"{f}: missing #+test file tag")

    # Build each suite once, then run the two test programs with one thread each.
    expected_tests = count_tests(*sorted(PKG.glob("*_test.odin")))

    def run_suite(name, directory, hooks):
        marker = r"dashboard_paint hooks sites="
        ok, output = run.stage(name, [directory / "tests"], cwd=directory,
                               env={"TMPDIR": str(directory)}, leak_scan=True,
                               must_match=HOOKS_MARKER if hooks else r"Finished \d+ tests?",
                               must_not_match=None if hooks else marker,
                               section="resources" if hooks else "pixels")
        if not ok:
            return None
        count = finished_count(output)
        if count != expected_tests:
            return f"{name}: reported {count} tests, inventory has {expected_tests}"
        if re.search(r"(?i)\bskipp", output):
            return f"{name}: skipped tests reported"
        return None

    for mode in MODES:
        suites = []
        for hooks, name in ((False, f"test-{mode}"), (True, f"test-hooks-{mode}")):
            directory = run.dir / name
            directory.mkdir()
            compiled, _ = run.stage(name + "-build",
                                    ["odin", "build", PKG, "-build-mode:test", *VET, *MODES[mode],
                                     ATTRS, *TEST_DEFS, f"-out:{directory / 'tests'}",
                                     *(HOOKS if hooks else [])])
            if compiled:
                suites.append((name, directory, hooks))
        with ThreadPoolExecutor(max_workers=2) as workers:
            for problem in workers.map(lambda suite: run_suite(*suite), suites):
                if problem:
                    problems.append(problem)

    # 4. consumer, example, probes -------------------------------------------------------------
    for mode in MODES:
        ok, exe = odin_build(run, f"consumer-{mode}", PKG / "consumer", mode)
        if ok:
            run.stage(f"consumer-run-{mode}", [exe], must_match=r"consumer ok", leak_scan=True)
        odin_build(run, f"example-{mode}", EXAMPLE, mode)
    consumer_src = (PKG / "consumer" / "main.odin").read_text(encoding="utf-8")
    # The anchor sits inside run(), where the scene `s` and painter `p` are in scope.
    anchor = '\t// Host wiring through the typed Gekko Host, without running a window.'
    probes = [
        ("state", "_ = dp.State{}", r"State"),
        ("submit", "_, _ = dp.submit(&p, &s, {}, false, .Capture)", r"submit"),
        ("switch", "_ = dp.DASHBOARD_PAINT_TEST_HOOKS", r"DASHBOARD_PAINT_TEST_HOOKS"),
        ("observation", "_ = dp.Observation{}", r"Observation"),
        ("observe", "_ = dp.observe(&p, &s)", r"observe"),
        ("observe_gp", "_ = dp.observe_gp(&p)", r"observe_gp"),
    ]
    if anchor not in consumer_src:
        problems.append("consumer anchor line missing; probes cannot be generated")
    else:
        ptree = make_tree(run, "probes")
        ok_ref, _ = run.stage("probe-reference", ["odin", "check", ptree / "odin" / "dashboard_paint" / "consumer", *VET, ATTRS])
        for name, stmt, rx in probes:
            d = ptree / "odin" / "dashboard_paint" / f"probe_{name}"
            d.mkdir()
            (d / "main.odin").write_text(consumer_src.replace(anchor, f"\t{stmt}\n{anchor}").replace('"../../dashboard_scene"', '"../../dashboard_scene"'), encoding="utf-8")
            if ok_ref:
                run.stage(f"probe-{name}-hidden", ["odin", "check", d, *VET, ATTRS], expect=None,
                          must_match=rf"(?i)Error:.*{rx}|{rx}.*(not exported|undeclared|not declared|private)")
        # with both switches on the three observation declarations compile
        d = ptree / "odin" / "dashboard_paint" / "probe_enabled"
        d.mkdir()
        stmts = "\t_ = dp.Observation{}\n\t_ = dp.observe(&p, &s)\n\t_ = dp.observe_gp(&p)\n"
        (d / "main.odin").write_text(consumer_src.replace(anchor, stmts + anchor), encoding="utf-8")
        run.stage("probe-observation-enabled", ["odin", "check", d, *VET, ATTRS, *HOOKS])

    # 5. real smoke processes (bounded, automatic exit) ----------------------------------------
    ok, exe = odin_build(run, "example-smoke", EXAMPLE, LAST, extra=["-define:DASHBOARD_PAINT_SMOKE=true"])
    if ok:
        run.stage("smoke-run", [exe], timeout=SMOKE_TIMEOUT, section="smoke",
                  must_match=r"DASHBOARD_PAINT_SMOKE ok reason=Requested submitted=([3-9]|\d\d+) finished=\1 completed=\1 failed=0",
                  leak_scan=True)
    ok, exe = odin_build(run, "example-smoke-reject", EXAMPLE, LAST,
                         extra=["-define:DASHBOARD_PAINT_SMOKE=true", "-define:DASHBOARD_PAINT_REJECT_INIT=true"])
    if ok:
        run.stage("smoke-reject-init", [exe], timeout=SMOKE_TIMEOUT, section="smoke",
                  must_match=r"DASHBOARD_PAINT_SMOKE expected-rejection ok consumed=1", leak_scan=True)

    # 6. Lean proofs and executable oracle ------------------------------------------------------
    proof = PKG / "proofs" / "Verified.lean"
    ptext = proof.read_text(encoding="utf-8")
    stripped = re.sub(r"--[^\n]*", "", re.sub(r"/-.*?-/", "", ptext, flags=re.S))
    for banned in ("sorry", "admit", "axiom"):
        if re.search(rf"\b{banned}\b", stripped):
            problems.append(f"{proof}: contains {banned!r}")
    lenv_run = {**lenv, **lean_dirs(run, "baseline")}
    run.stage("lean-prove", [raven_paths.RAVEN, "lean", "prove", proof], env=lenv_run, section="proof")
    oracle_src = run.dir / "Oracle.lean"
    oracle_src.write_text(ptext + "\n" + (PKG / "proofs" / "Main.lean.in").read_text(encoding="utf-8"), encoding="utf-8")
    ok_v, vectors = run.stage("lean-oracle-vectors", [lean, "--run", oracle_src], env={**lenv, **lean_dirs(run, "oracle")},
                              must_match=r"count\|", section="proof")
    vec = run.dir / "vectors.txt"
    vec.write_text(vectors, encoding="utf-8")
    if ok_v:
        for mode in MODES:
            ok, out = odin_test(run, f"oracle-{mode}", PKG, mode, extra=[f"-define:DASHBOARD_PAINT_VECTORS={vec}"],
                                names="dashboard_paint.test_lean_oracle_rows", must_match=r"dashboard_paint oracle rows=[1-9]\d* mismatches=0",
                                section="proof")

    # 7. Quint: typecheck, directed tests, seeded random runs, witnesses -----------------
    q = str(MODEL)
    tdir = run.dir / "traces"
    (tdir / "directed").mkdir()
    run.stage("quint-typecheck", ["quint", "typecheck", q], section="model")
    run.stage("quint-directed", ["quint", "test", q, "--main", MAIN, "--backend", "rust", "--match", ".*Test",
                                 f"--out-itf={tdir}/directed/{{test}}.itf.json"], must_match=r"[1-9]\d* passing", section="model")
    for seed in (7, 20261215):
        run.stage(f"quint-random-{seed}", ["quint", "run", q, "--main", MAIN, "--backend", "rust", "--invariant", "safe",
                                           "--max-samples", "100", "--max-steps", "40", "--n-traces", "5", "--seed", str(seed),
                                           f"--out-itf={tdir / f'random{seed}_{{seq}}.itf.json'}"], section="model")
    witnesses = re.findall(r"^\s*val (w_\w+)\b", MODEL.read_text(encoding="utf-8"), re.M)
    if len(witnesses) < 20:
        problems.append(f"model declares only {len(witnesses)} witnesses")
    for w in witnesses:
        # quint does not always echo the invariant name; accept its violation banner and
        # additionally require the counterexample trace file to exist and be non-empty.
        wit = tdir / f"witness_{w}.itf.json"
        ok_w, _ = run.stage(f"witness-{w}", ["quint", "run", q, "--main", MAIN, "--backend", "rust", "--invariant", w, "--max-samples", "2000",
                                             "--max-steps", "40", "--seed", "20261215", f"--out-itf={wit}"],
                            expect=1, must_match=rf"{w}\b|(?i:violat|found an issue)", section="model")
        if ok_w and (not wit.is_file() or wit.stat().st_size == 0):
            problems.append(f"witness {w}: violated but no counterexample trace was written to {wit}")
    traces = sorted(tdir.rglob("*.itf.json"))
    if len([t for t in traces if "directed" in t.parts]) < 5:
        problems.append("fewer than 5 directed ITF traces")
    if len([t for t in traces if t.name.startswith("random")]) < 10:
        problems.append("fewer than 10 random ITF traces (2 seeds x 5)")
    if len([t for t in traces if t.name.startswith("witness_")]) < len(witnesses):
        problems.append("fewer witness traces than witnesses")

    # 8. ITF replay against the real production stack ------------------------------------------------
    replay_ok = {}
    for mode in MODES:
        ok, exe = odin_build(run, f"replay-{mode}", PKG / "replay", mode, extra=HOOKS)
        replay_ok[mode] = (ok, exe)
    for mode, (built, exe) in replay_ok.items():
        if built and traces:
            run.stage(f"replay-{mode}", [exe, *traces], leak_scan=True, section="model",
                      must_match=REPLAY_OK)
    # injected gp.hooks_arm failure recovery is exercised by the capture-fault witnesses (Completion) in the replay,
    # and by the instrumented test runs above.

    # 9. baseline-first negative controls (only if every baseline above passed) ----------------------------
    baseline_ok = all(s["ok"] for s in run.stages) and not problems
    if not baseline_ok:
        problems.append("negative controls not run: a baseline stage failed (controls are baseline-first)")
    else:
        proof_bound = fault_controls.Anchor("lean-bound", "odin/dashboard_paint/proofs/Verified.lean",
                                            "(s = 1 ∨ s = 2) ∧ 1 ≤ w ∧ 1 ≤ h ∧")
        ff_index = fault_controls.Anchor("lean-ff-index", "odin/dashboard_paint/proofs/Verified.lean",
                                         "| (b, e) :: rest, i => if b then (i, e) else ff rest (i + 1)")
        vectors_init = fault_controls.Anchor("vectors-init-code", "odin/dashboard_paint/proofs/Main.lean.in",
                                             "[(m.testBit 0, 1), (m.testBit 1, 3), (m.testBit 2, 1), (m.testBit 3, 5)]")
        anchors = [fault_controls.Anchor(name, f"odin/dashboard_paint/{rel}", old)
                   for name, rel, old, *_ in (*RUNTIME_MUTANTS, *ORACLE_MUTANTS)]
        anchors.extend((proof_bound, ff_index, vectors_init))

        def source_controls():
            for name, rel, old, new, test, rx in RUNTIME_MUTANTS:
                base = make_tree(run, f"mut-{name}")
                pkg = base / "odin" / "dashboard_paint"
                if not mutate(pkg / rel, old, new, problems, name):
                    continue
                ok, out = run.stage(f"control-{name}", ["odin", "test", pkg, *VET, *MODES["debug"], ATTRS, *TEST_DEFS,
                                                        f"-define:ODIN_TEST_NAMES=dashboard_paint.{test}", f"-out:{run.dir / ('mut-' + name)}"],
                                    expect=None, must_match=rx, must_not_match=None)
                if ok and COMPILE_ERR_RE.search(out):
                    problems.append(f"control {name}: failed to COMPILE instead of failing the named check")
                if ok and not re.search(r"Finished \d+ tests?|failed|FAIL", out):
                    problems.append(f"control {name}: no evidence the mutant built and ran")
            # Lean: break a proved bound.
            base = make_tree(run, "mut-lean")
            lf = base / "odin" / "dashboard_paint" / "proofs" / "Verified.lean"
            if mutate(lf, proof_bound.text, "(s = 1 ∨ s = 2) ∧ 1 ≤ h ∧ 1 ≤ h ∧", problems, "lean-bound"):
                run.stage("control-lean-bound", [raven_paths.RAVEN, "lean", "prove", lf], expect=None,
                          lean_errors={"view_products": "omega could not prove the goal:"},
                          env={**lenv, **lean_dirs(run, "mutant")})
            # Lean: break the ordered-admission semantics every list theorem is about.
            base = make_tree(run, "mut-lean-ff")
            lf2 = base / "odin" / "dashboard_paint" / "proofs" / "Verified.lean"
            if mutate(lf2, ff_index.text,
                      "| (b, e) :: rest, i => if b then (i + 1, e) else ff rest (i + 1)", problems, "lean-ff-index"):
                run.stage("control-lean-ff-index", [raven_paths.RAVEN, "lean", "prove", lf2], expect=None,
                          lean_errors={"ff_fail": "unsolved goals", "ff_bounds": "omega could not prove the goal:"},
                          must_match=r"(?m)^⊢ False$", env={**lenv, **lean_dirs(run, "mutant-ff")})
            # Oracle kills: production decision mutants that only the Lean-printed rows can see.
            # They need the vector define, which the runtime controls above do not pass.
            for name, rel, old, new in ORACLE_MUTANTS:
                base = make_tree(run, f"omut-{name}")
                pkg = base / "odin" / "dashboard_paint"
                if not mutate(pkg / rel, old, new, problems, name):
                    continue
                ok, out = run.stage(f"control-oracle-{name}", ["odin", "test", pkg, *VET, *MODES["debug"], ATTRS, *TEST_DEFS,
                                                               f"-define:DASHBOARD_PAINT_VECTORS={vec}",
                                                               "-define:ODIN_TEST_NAMES=dashboard_paint.test_lean_oracle_rows",
                                                               f"-out:{run.dir / ('omut-' + name)}"],
                                    expect=None, must_match=r"oracle mismatch|mismatches=[1-9]|family \w+: compared")
                if ok and COMPILE_ERR_RE.search(out):
                    problems.append(f"oracle control {name}: failed to COMPILE instead of failing the oracle")
            # Lean vector corruption: a wrong error code in the generator must be caught by the real decisions.
            base = make_tree(run, "mut-vectors")
            mf = base / "odin" / "dashboard_paint" / "proofs" / "Main.lean.in"
            if mutate(mf, vectors_init.text,
                      "[(m.testBit 0, 1), (m.testBit 1, 1), (m.testBit 2, 1), (m.testBit 3, 5)]", problems, "vectors-init-code"):
                bad_src = run.dir / "OracleBad.lean"
                bad_src.write_text(ptext + "\n" + mf.read_text(encoding="utf-8"), encoding="utf-8")
                ok_b, bad_vec_out = run.stage("control-vectors-generate", [lean, "--run", bad_src],
                                              env={**lenv, **lean_dirs(run, "oracle-bad")}, must_match=r"count\|")
                if ok_b:
                    bad_vec = run.dir / "vectors-bad.txt"
                    bad_vec.write_text(bad_vec_out, encoding="utf-8")
                    run.stage("control-vectors-detected", ["odin", "test", PKG, *VET, *MODES["debug"], ATTRS, *TEST_DEFS,
                                                           f"-define:DASHBOARD_PAINT_VECTORS={bad_vec}",
                                                           "-define:ODIN_TEST_NAMES=dashboard_paint.test_lean_oracle_rows",
                                                           f"-out:{run.dir / 'vectors-bad-test'}"],
                              expect=None, must_match=r"oracle mismatch|mismatches=[1-9]")
        fault_controls.gate("verify:dashboard-paint", len(run.stages), anchors, source_controls)
        # Replay: corrupt one expected ITF field.
        src = next((t for t in traces if "directed" in t.parts and "captureRetry" in t.name), None)
        if src and replay_ok["debug"][0]:
            data = json.loads(src.read_text(encoding="utf-8"))
            hit = False
            for st in data.get("states", []):
                p = st.get("P", {})
                s = p.get("seq")
                if p.get("live") and s not in (None, 0):
                    p["seq"] = (s["#bigint"] if isinstance(s, dict) else str(s))
                    p["seq"] = {"#bigint": str(int(p["seq"]) + 5)}
                    hit = True
                    break
            bad = run.dir / "traces" / "corrupt.itf.json"
            if hit:
                bad.write_text(json.dumps(data), encoding="utf-8")
                run.stage("control-itf-corrupt", [replay_ok["debug"][1], bad], expect=None, must_match=r"(?i)replay-paint FAIL.*sequence")
            else:
                problems.append("control itf-corrupt: no state with a nonzero live sequence in the source trace")
            # Replay: corrupt the expected scene mode of one later state (the mode comparison is real).
            data = json.loads(src.read_text(encoding="utf-8"))
            hit = False
            for st in data.get("states", [])[1:]:
                a = st.get("A", {})
                if a.get("st") == "Normal":
                    a["st"] = "Loading"
                    hit = True
                    break
            if hit:
                bad = run.dir / "traces" / "corrupt-mode.itf.json"
                bad.write_text(json.dumps(data), encoding="utf-8")
                run.stage("control-itf-corrupt-mode", [replay_ok["debug"][1], bad], expect=None, must_match=r"replay-paint FAIL.*scene A mode: got Normal want Loading")
            else:
                problems.append("control itf-corrupt-mode: no Normal scene state in the source trace")
        elif replay_ok["debug"][0]:
            problems.append("control itf-corrupt: no captureRetry directed trace found")

    # 10. originals unchanged -------------------------------------------------------------------------
    after = snapshot()
    changed = sorted(k for k in set(before) | set(after) if before.get(k) != after.get(k))
    for k in changed:
        problems.append(f"source changed during the run: {k}")
    run.say("NOTE: `mise run test` is a separate integration gate and was not run by this driver.")
    return run.finish(problems)


if __name__ == "__main__":
    sys.exit(main())
