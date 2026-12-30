"""Process oracles for the offline gauge queries (config-check,
usage-snapshot, rate-limits). Imported by check.py; foreground only.

Expectations are literal bytes written here, independent of the Odin
encoders. Every case gets a fresh empty private HOME and private state and
fixture directories under the run directory. Synthetic data only.
"""

from __future__ import annotations

import fcntl
import hashlib
import os
import shutil
import signal
import subprocess
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402
import fault_controls

MARKER = "SECRET-MARKER-7f3a"
C = '{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"fiveHour","usedPercent":27.5}]}}'

# Independent expected records (docs/migration/gauge-headless-usage.md).
CONFIG_OK = "config ok\n"
USAGE_TEXT = "ok days=30 tokens=80000 usd=0.1\n"
USAGE_JSON = '{"status":"ok","days":30,"tokens":80000,"usd":"0.1"}\n'
LIMITS_TEXT = "ok codex.fiveHour=72.5% stale\n"
LIMITS_JSON = '{"status":"ok","windows":[{"provider":"codex","kind":"fiveHour","remaining":72.5,"stale":true}]}\n'
PARTIAL_BC_TEXT = "partial malformed=0 unpriced=1 codex.fiveHour=72.5% stale\n"
PARTIAL_BC_JSON = '{"status":"partial","malformed":0,"unpriced":1,"windows":[{"provider":"codex","kind":"fiveHour","remaining":72.5,"stale":true}]}\n'
PARTIAL_A_TEXT = "partial malformed=0 unpriced=0\n"
PARTIAL_A_JSON = '{"status":"partial","malformed":0,"unpriced":0}\n'


def codex_lines(day: str, model: str) -> str:
    n = 80000
    return (
        f'{{"timestamp":"{day}T11:00:00Z","type":"session_meta","payload":{{"id":"cs1"}}}}\n'
        f'{{"timestamp":"{day}T11:01:00Z","type":"turn_context","payload":{{"model":"{model}"}}}}\n'
        f'{{"timestamp":"{day}T12:00:00Z","type":"event_msg","payload":{{"type":"token_count","info":'
        f'{{"last_token_usage":{{"input_tokens":{n},"output_tokens":0}},'
        f'"total_token_usage":{{"input_tokens":{n},"total_tokens":{n}}}}}}}}}\n'
    )


def utc_day() -> str:
    return (datetime.now(timezone.utc) - timedelta(days=1)).strftime("%Y-%m-%d")


class Case:
    """One isolated invocation environment."""

    def __init__(self, root: Path, name: str):
        self.root = root / name
        shutil.rmtree(self.root, ignore_errors=True)
        self.home = self.root / "home"
        self.state = self.root / "state"
        self.fx = self.root / "fx"
        self.root.mkdir(parents=True)
        for d in (self.root, self.home, self.state, self.fx):
            if not d.exists():
                d.mkdir()
            os.chmod(d, 0o700)
        self.day = utc_day()
        self.a = self.fx / "a.jsonl"
        self.b = self.fx / "b.jsonl"
        self.c = self.fx / "c.json"
        self.a.write_text(codex_lines(self.day, "gpt-5"))
        self.b.write_text(codex_lines(self.day, "unknown-model-x"))
        self.c.write_text(C)

    def env(self) -> dict:
        return {"HOME": str(self.home), "PATH": "/usr/bin:/bin", "TMPDIR": str(self.root)}

    def snapshot(self) -> dict:
        out = {}
        for base in (self.home, self.state, self.fx):
            for p in sorted(base.rglob("*")):
                rel = str(p.relative_to(self.root))
                out[rel] = hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else "dir"
        return out


def run(bin_path: Path, case: Case, args: list[str], timeout: int = 60):
    return subprocess.run([str(bin_path), *args], env=case.env(), stdin=subprocess.DEVNULL,
                          capture_output=True, timeout=timeout)


def check_no_private(case: Case, out: bytes, err: bytes) -> str | None:
    text = (out + err).decode("utf-8", errors="replace")
    for needle in (MARKER, str(case.root), "cs1", "/"):
        if needle in text:
            return f"private marker {needle!r} in output"
    return None


def run_cases(logs: Path, mode: str, bin_path: Path, root: Path) -> list[str]:
    failures: list[str] = []

    def expect(name, args_fn, code, out, err="", setup=None, hold=False):
        for attempt in range(3):
            case = Case(root, f"{mode}-{name}")
            if setup:
                setup(case)
            before_day = utc_day()
            before = case.snapshot()
            held = None
            if hold:
                lock = case.state / "gauge.lock"
                lock.touch()
                os.chmod(lock, 0o600)
                held = os.open(lock, os.O_RDWR)
                fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
                before = case.snapshot()
            try:
                r = run(bin_path, case, args_fn(case))
            finally:
                if held is not None:
                    os.close(held)
            if utc_day() != before_day:
                continue  # midnight rollover: regenerate with the new day
            after = case.snapshot()
            problems = []
            if r.returncode != code:
                problems.append(f"exit {r.returncode} != {code}")
            if r.stdout != out.encode():
                problems.append(f"stdout {r.stdout!r} != {out!r}")
            if r.stderr != err.encode():
                problems.append(f"stderr {r.stderr!r} != {err!r}")
            leak = check_no_private(case, r.stdout, r.stderr)
            if leak:
                problems.append(leak)
            # Only the retained lease inode may appear in the state directory.
            changed = {k for k in set(before) | set(after) if before.get(k) != after.get(k)}
            allowed = {str(Path("state") / "gauge.lock")}
            if changed - allowed:
                problems.append(f"unexpected state or fixture change {sorted(changed - allowed)}")
            if any(k.startswith("home") for k in after):
                problems.append("HOME was written")
            (logs / f"query-{mode}-{name}.log").write_bytes(
                b"args=" + repr(args_fn(case)).encode() + b"\n--- stdout\n" + r.stdout + b"--- stderr\n" + r.stderr)
            status = "FAIL" if problems else "PASS"
            print(f"{status} query-{mode}-{name} exit={r.returncode} {'; '.join(problems)}", flush=True)
            if problems:
                failures.append(f"query-{mode}-{name}")
            return
        failures.append(f"query-{mode}-{name}-rollover")
        print(f"FAIL query-{mode}-{name}: midnight rollover persisted", flush=True)

    st = lambda c: ["--state-dir", str(c.state)]
    A = lambda c: ["--codex", str(c.a)]
    B = lambda c: ["--codex", str(c.b)]
    CL = lambda c: ["--rate-limits", str(c.c)]

    expect("config", lambda c: ["config-check", *st(c), *A(c)], 0, CONFIG_OK)
    expect("usage-text", lambda c: ["usage-snapshot", *st(c), *A(c)], 0, USAGE_TEXT)
    expect("usage-json", lambda c: ["usage-snapshot", "--json", *st(c), *A(c)], 0, USAGE_JSON)
    expect("limits-text", lambda c: ["rate-limits", *st(c), *A(c), *CL(c)], 0, LIMITS_TEXT)
    expect("limits-json", lambda c: ["rate-limits", "--json", *st(c), *A(c), *CL(c)], 0, LIMITS_JSON)
    expect("interleaved", lambda c: ["rate-limits", *A(c), *CL(c), *st(c)], 0, LIMITS_TEXT)
    expect("usage-unpriced-text", lambda c: ["usage-snapshot", *st(c), *B(c), *CL(c)], 1, PARTIAL_BC_TEXT)
    expect("usage-unpriced-json", lambda c: ["usage-snapshot", "--json", *st(c), *B(c), *CL(c)], 1, PARTIAL_BC_JSON)
    expect("limits-unpriced-text", lambda c: ["rate-limits", *st(c), *B(c), *CL(c)], 1, PARTIAL_BC_TEXT)
    expect("limits-unpriced-json", lambda c: ["rate-limits", "--json", *st(c), *B(c), *CL(c)], 1, PARTIAL_BC_JSON)

    def bad_c(c: Case):
        c.c.write_text("[")

    expect("usage-bad-limits-text", lambda c: ["usage-snapshot", *st(c), *A(c), *CL(c)], 1, PARTIAL_A_TEXT, setup=bad_c)
    expect("limits-bad-limits-json", lambda c: ["rate-limits", "--json", *st(c), *A(c), *CL(c)], 1, PARTIAL_A_JSON, setup=bad_c)

    def d_limits(c: Case):
        (c.state / "rate-limits.json").write_text(C)

    # Unreferenced state-directory limits are never discovered.
    expect("limits-unreferenced-text", lambda c: ["rate-limits", *st(c), *A(c)], 1, PARTIAL_A_TEXT, setup=d_limits)
    expect("limits-unreferenced-json", lambda c: ["rate-limits", "--json", *st(c), *A(c)], 1, PARTIAL_A_JSON, setup=d_limits)

    def marked(c: Case):
        c.a.write_text(codex_lines(c.day, "gpt-5") + f"not json {MARKER}\n")

    # Malformed rows never yield totals; the exact count is the scanner's,
    # so only the shape is fixed here and the marker may not appear.
    for name, extra in (("malformed", marked),):
        case = Case(root, f"{mode}-{name}")
        extra(case)
        r = run(bin_path, case, ["usage-snapshot", *st(case), *A(case)])
        ok = r.returncode == 1 and r.stdout.startswith(b"partial malformed=") and b"tokens=" not in r.stdout \
            and r.stderr == b"" and not check_no_private(case, r.stdout, r.stderr)
        print(f"{'PASS' if ok else 'FAIL'} query-{mode}-{name} exit={r.returncode} {r.stdout!r}", flush=True)
        if not ok:
            failures.append(f"query-{mode}-{name}")

    # Argument and runtime failures: fixed diagnostics, empty stdout.
    expect("no-state", lambda c: ["usage-snapshot", *A(c)], 2, "", "invalid arguments\n")
    expect("no-input", lambda c: ["usage-snapshot", *st(c)], 2, "", "invalid arguments\n")
    expect("json-config", lambda c: ["config-check", "--json", *st(c), *A(c)], 2, "", "invalid arguments\n")
    expect("json-late", lambda c: ["usage-snapshot", *st(c), "--json", *A(c)], 2, "", "invalid arguments\n")
    expect("ui-flag", lambda c: ["usage-snapshot", *st(c), *A(c), "--ui", "dashboard"], 2, "", "invalid arguments\n")
    expect("budget-flag", lambda c: ["usage-snapshot", *st(c), *A(c), "--budget", "10"], 2, "", "invalid arguments\n")
    expect("repeat-state", lambda c: ["usage-snapshot", *st(c), *st(c), *A(c)], 2, "", "invalid arguments\n")
    expect("repeat-source", lambda c: ["usage-snapshot", *st(c), *A(c), *A(c)], 2, "", "invalid arguments\n")
    expect("relative-source", lambda c: ["usage-snapshot", *st(c), "--codex", "a.jsonl"], 2, "", "invalid arguments\n")
    expect("limits-is-source", lambda c: ["rate-limits", *st(c), *A(c), "--rate-limits", str(c.a)], 2, "", "invalid arguments\n")

    def symlink(c: Case):
        (c.fx / "link.jsonl").symlink_to(c.a)

    expect("symlink-source", lambda c: ["usage-snapshot", *st(c), "--codex", str(c.fx / "link.jsonl")], 2, "", "invalid arguments\n", setup=symlink)

    def alias(c: Case):
        os.link(c.a, c.fx / "alias.jsonl")

    expect("alias-source", lambda c: ["usage-snapshot", *st(c), *A(c), "--codex", str(c.fx / "alias.jsonl")], 2, "", "invalid arguments\n", setup=alias)
    for verb in ("config-check", "usage-snapshot", "rate-limits"):
        expect(f"missing-source-{verb}", lambda c, v=verb: [v, *st(c), "--codex", str(c.fx / "missing.jsonl")], 1, "", "unavailable\n")
        expect(f"missing-state-{verb}", lambda c, v=verb: [v, "--state-dir", str(c.root / "absent"), *A(c)], 1, "", "unavailable\n")
        expect(f"held-lease-{verb}", lambda c, v=verb: [v, *st(c), *A(c)], 3, "", "busy\n", hold=True)
    return failures


def interruption(logs: Path, barrier_bin: Path, plain_bin: Path, root: Path) -> list[str]:
    """Interrupt a real process at the prepublication barrier."""
    case = Case(root, "interrupt")
    marker = case.root / "barrier"
    env = case.env()
    env["GAUGE_QUERY_BARRIER_FILE"] = str(marker)
    proc = subprocess.Popen([str(barrier_bin), "usage-snapshot", "--state-dir", str(case.state), "--codex", str(case.a)],
                            env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    problems = []
    try:
        deadline = time.time() + 60
        while not marker.exists() and proc.poll() is None and time.time() < deadline:
            time.sleep(0.05)
        if not marker.exists():
            problems.append("barrier never reached")
        else:
            proc.send_signal(signal.SIGTERM)
        out, err = proc.communicate(timeout=30)
    except Exception as exc:  # noqa: BLE001 - report and clean up
        proc.kill()
        out, err = proc.communicate()
        problems.append(f"interruption failed: {exc}")
    if proc.returncode == 0:
        problems.append("interrupted process exited zero")
    if out != b"":
        problems.append(f"stdout not empty: {out!r}")
    # The lease is immediately reusable and the record is the same literal.
    case.snapshot()
    r = run(plain_bin, case, ["usage-snapshot", "--state-dir", str(case.state), "--codex", str(case.a)])
    if r.returncode != 0 or r.stdout != USAGE_TEXT.encode() or r.stderr != b"":
        problems.append(f"lease reuse failed: {r.returncode} {r.stdout!r} {r.stderr!r}")
    print(f"{'FAIL' if problems else 'PASS'} query-interruption exit={proc.returncode} {'; '.join(problems)}", flush=True)
    return ["query-interruption"] if problems else []


QUERY_MUTATION = "\ts.status = .Partial\n\ts.has_totals = false\n"


def mutation(logs: Path, run_dir: Path, odin: str, collection: str, attrs: str) -> list[str]:
    """Drop the valid quota from the partial branch in an isolated copy and
    require the B+C literal oracle to detect it. The real tree is not touched."""
    root_src = Path.cwd()
    mut_root = run_dir / "query-mutroot"
    shutil.rmtree(mut_root, ignore_errors=True)
    shutil.copytree(root_src / "odin", mut_root / "odin")
    # Both relative imports and the named collection need vendor/ beside the copied odin/.
    (mut_root / "vendor").symlink_to(root_src / "vendor")
    path = mut_root / "odin/gauge_app/query.odin"
    text = path.read_text(encoding="utf-8")
    anchor = QUERY_MUTATION
    if text.count(anchor) != 1:
        print("FAIL query-mutant: anchor not unique", flush=True)
        return ["query-mutant-anchor"]
    path.write_text(text.replace(anchor, "\ts.status = .Partial\n\ts.windows = {}\n\ts.has_totals = false\n"), encoding="utf-8")
    mut_bin = run_dir / "query-mutant-gauge"
    log = logs / "query-mutant-build.log"
    with open(log, "wb") as fh:
        rc = subprocess.run([odin, "build", "odin/gauge_app/app", collection, attrs, f"-out:{mut_bin}"],
                            cwd=mut_root, stdout=fh, stderr=subprocess.STDOUT).returncode
    if rc != 0:
        print(f"FAIL query-mutant-build exit={rc} log={log}", flush=True)
        return ["query-mutant-build"]
    case = Case(run_dir / "query-mutant-case", "bc")
    r = run(mut_bin, case, ["rate-limits", "--state-dir", str(case.state), "--codex", str(case.b), "--rate-limits", str(case.c)])
    detected = r.returncode == 1 and r.stdout == b"partial malformed=0 unpriced=1\n" and r.stdout != PARTIAL_BC_TEXT.encode()
    print(f"{'PASS' if detected else 'FAIL'} query-mutant-detected by the B+C literal oracle: {r.stdout!r}", flush=True)
    return [] if detected else ["query-mutant-detected"]


def gate(logs: Path, run_dir: Path, odin: str, collection: str, attrs: str, checked_bin: Path) -> list[str]:
    """Build the barrier binary (plus optimized in the release check), run the cases, interruption and
    the mutant. Returns failure names (empty on success)."""
    failures: list[str] = []
    root = run_dir / "query-cases"
    root.mkdir(exist_ok=True)
    fast_bins = [(run_dir / f"gauge-{m}", [f"-o:{m}"]) for m in check_modes.modes()[1:]]
    barrier_bin = run_dir / "gauge-barrier"
    builds = (
        *fast_bins,
        (barrier_bin, ["-define:GAUGE_QUERY_BARRIER=true"]),
    )
    for out_bin, extra in builds:
        log = logs / f"query-build-{out_bin.name}.log"
        with open(log, "wb") as fh:
            rc = subprocess.run([odin, "build", "odin/gauge_app/app", collection, attrs, *extra, f"-out:{out_bin}"],
                                stdout=fh, stderr=subprocess.STDOUT).returncode
        print(f"{'PASS' if rc == 0 else 'FAIL'} query-build-{out_bin.name} exit={rc} log={log}", flush=True)
        if rc != 0:
            failures.append(f"query-build-{out_bin.name}")
    if checked_bin.exists():
        failures += run_cases(logs, "checked", checked_bin, root)
    else:
        failures.append("query-checked-binary-missing")
    for fast_bin, _ in fast_bins:
        if fast_bin.exists():
            failures += run_cases(logs, "optimized", fast_bin, root)
    if barrier_bin.exists() and checked_bin.exists():
        failures += interruption(logs, barrier_bin, checked_bin, root)
    if not failures:
        anchors = [fault_controls.Anchor("query-partial", "odin/gauge_app/query.odin", QUERY_MUTATION)]
        failures += fault_controls.gate(
            "verify:gauge-app", 1, anchors,
            lambda: mutation(logs, run_dir, odin, collection, attrs)) or []
    return failures


if __name__ == "__main__":
    print("imported by check.py", file=sys.stderr)
    sys.exit(2)
