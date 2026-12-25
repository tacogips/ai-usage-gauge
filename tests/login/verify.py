"""Launch-at-login verification. Fake-only: no OS login item is ever touched.

Usage: verify.py RUN_DIR   (RUN_DIR is the private scratch from `raven builds run`)
Logs go to .raven/login/*.log; every step must exit zero.
"""
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
LOGS = ROOT / ".raven/login"
RAVEN = ".raven/raven"
ODIN = ["-vet", "-collection:gekko=vendor/gekko", "-custom-attribute:raven_checked,raven_wrap"]
TESTS = ",".join(f"main.{n}" for n in (
    "login_status_mapping_matches_header",
    "login_ineligible_never_reads_status_or_writes",
    "login_native_write_only_for_valid_transitions",
    "login_mutation_false_is_failure_even_with_matching_readback",
    "login_status_changed_before_mutation_stops_write",
    "login_readback_changes_and_opposite_results",
    "login_request_all_transitions_and_guards",
    "login_observation_never_writes",
    "login_production_read_is_unavailable_in_test_executable",
    "login_open_settings_seeds_from_adapter_without_writes",
    "login_intent_stale_display_resolves_to_fresh_status",
    "login_intent_approval_is_pending_and_blocks_writes",
    "login_intent_failure_keeps_prior_setting_and_reports",
    "login_decision_trace_for_model",
    # Existing typed Launch_Adapter fixtures must keep passing.
    "intent_fake_launch_adapter_reversible_and_mismatch",
    "intent_launch_unavailable_keeps_checkbox_with_visible_feedback",
    "intent_ready_and_loading_keep_feedback_with_spend",
    "intent_launch_feedback_never_masks_real_error_and_clears",
))
NAMES = {"Off": 0, "On": 1, "Requires_Approval": 2, "Unavailable": 3}
KINDS = {"Unavailable": 0, "Unconfirmed": 1, "Confirmed": 2, "Pending": 3}


def step(name, cmd, timeout=None, env=None, cwd=None):
    LOGS.mkdir(parents=True, exist_ok=True)
    log = LOGS / f"{name}.log"
    with log.open("w") as out:
        out.write("$ " + " ".join(map(str, cmd)) + "\n")
        out.flush()
        try:
            # subprocess.run kills the child when the timeout expires.
            status = subprocess.run(cmd, cwd=cwd or ROOT, stdout=out, stderr=subprocess.STDOUT,
                                    timeout=timeout, env=env).returncode
        except subprocess.TimeoutExpired:
            status = 124
            out.write(f"\n[timeout after {timeout}s: counted as failure]")
        out.write(f"\n[exit {status}]\n")
    print(f"{name}: exit {status} ({log.relative_to(ROOT)})", flush=True)
    if status:
        sys.exit(f"verify:login failed in {name}; see {log.relative_to(ROOT)}")


def check_tlc_exhaustive(log):
    """TLC must have explored the whole finite graph: no error, empty queue, explicit stats."""
    text = log.read_text()
    stats = re.search(r"([\d,]+) states generated, ([\d,]+) distinct states found, (\d+) states left on queue", text)
    if not stats or "No error has been found" not in text:
        sys.exit("verify:login failed in quint-tlc: no completion statistics; see " + str(log.relative_to(ROOT)))
    generated, distinct, left = (int(g.replace(",", "")) for g in stats.groups())
    print(f"quint-tlc: {generated} generated, {distinct} distinct, {left} left on queue", flush=True)
    if left != 0 or distinct == 0:
        sys.exit("verify:login failed in quint-tlc: reachable graph not exhausted")


def trace_model(run, trace):
    """Replay every Odin fake decision against the Quint model's request()."""
    rows = [line.split() for line in trace.read_text().splitlines() if line.strip()]
    if len(rows) != 4 * 2 * 4 * 4:
        sys.exit(f"trace has {len(rows)} rows, expected 128")
    asserts = []
    for pre, on, got, rb, kind, login, writes in rows:
        asserts.append(
            f"    assert(request({NAMES[pre]}, {on}, {NAMES[got]}, {NAMES[rb]}) == "
            f"{{ kind: {KINDS[kind]}, login: {NAMES[login]}, writes: {int(writes)} }}),")
    shutil.copyfile(ROOT / "tests/login/login.qnt", run / "login.qnt")
    (run / "replay.qnt").write_text(
        'module replay {\n  import login.* from "./login"\n  run traceTest = all {\n'
        + "\n".join(asserts) + "\n    init,\n  }\n}\n")


def main():
    run = Path(sys.argv[1]).resolve()
    step("guard", ["python3", "-B", "tests/login/guard.py"])
    step("lean",[RAVEN, "lean", "prove", "tests/login/Login.lean"])
    step("quint-check", [RAVEN, "quint", "check", "tests/login/login.qnt"])
    step("quint-test", ["quint", "test", "tests/login/login.qnt", "--backend", "rust", "--match", "Test$"])
    step("quint-run", ["quint", "run", "tests/login/login.qnt", "--backend", "rust", "--invariant", "safe",
                       "--max-samples", "200", "--max-steps", "30", "--seed", "12345"])
    # TLC runs through this checkout's Raven CLI, which alone picks a free endpoint,
    # so concurrent checkers never collide on a fixed port. Scratch is private to this run.
    tlc = run / "tlc"
    for sub in ("cwd", "build", "tmp"):
        (tlc / sub).mkdir(parents=True, exist_ok=True)
    step("quint-tlc", [str(ROOT / RAVEN), "quint", "verify", str(ROOT / "tests/login/login.qnt"), "--backend", "tlc",
                       "--invariant", "safe", "--max-steps", "20"], timeout=300, cwd=tlc / "cwd",
         env={**os.environ, "RAVEN_BUILD_ROOT": str(tlc / "build"), "TMPDIR": str(tlc / "tmp")})
    check_tlc_exhaustive(LOGS / "quint-tlc.log")
    trace = run / "login-trace.txt"
    for mode in check_modes.modes():
        step(f"odin-test-{mode}", ["odin", "test", "odin/gauge_app/app", f"-o:{mode}", *ODIN,
                                   f"-define:LOGIN_TRACE={trace}", f"-define:ODIN_TEST_NAMES={TESTS}",
                                   "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{run}/login-{mode}"])
    trace_model(run, trace)
    step("quint-replay", ["quint", "test", str(run / "replay.qnt"), "--backend", "rust", "--match", "traceTest"])
    # The app itself builds in every planned mode; nothing is run or installed.
    for mode in check_modes.modes():
        step(f"odin-build-{mode}", ["odin", "build", "odin/gauge_app/app", f"-o:{mode}", *ODIN,
                                    f"-out:{run}/gauge-{mode}"])
    print("verify:login ok")


if __name__ == "__main__":
    main()
