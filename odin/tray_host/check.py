#!/usr/bin/env python3
"""Gate for odin/tray_host. Run: mise exec -- python -B odin/tray_host/check.py

Fail-closed: any missing dependency, tool, stage or evidence is a failure.
Stages not implemented yet are recorded as MISSING and fail the gate. Products
live in a private Raven run directory.
"""
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.append(os.path.join(ROOT, "scripts"))
import raven_paths
import fault_controls
import check_modes  # noqa: E402
HOST = os.path.join(ROOT, "odin", "tray_host")
RUN = str(raven_paths.run_dir("tray-host"))
BUILD_TIMEOUT = 300
NATIVE_TIMEOUT = 30
REPLAY_TIMEOUT = 900  # debug replay of 57 traces measured 173 s idle; 300 s was too tight under load
PORTABLE_TIMEOUT = 900  # debug portable tests took 233 s of the 300 s default (all_actions_route_once)
ATTRS = "-custom-attribute:raven_checked,raven_wrap"
MEM = [
    "-define:ODIN_TEST_TRACK_MEMORY=true",
    "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
    "-define:ODIN_TEST_CLIPBOARD=false",
]
MODES = dict(check_modes.select(("debug", ["-debug", "-o:none"]), ("speed", ["-o:speed"])))
LAST = list(MODES)[-1]
# Shrinker-readable divergence report printed by the replay driver.
MISMATCH_RE = r"\S+ step \d+ action \S+ kind (?:MISMATCH|APPLY)"
GEKKO = ["-collection:gekko=vendor/gekko"]

records = []
failures = []


def log_path(name):
    return os.path.join(RUN, "logs", re.sub(r"[^A-Za-z0-9_.-]", "_", name) + ".log")


CRASH_RE = re.compile(r"Bounds check failed|Segmentation fault|panic|Illegal instruction|"
                      r"Assertion failed|Memory leak|bad free|Out of memory", re.I)


def run(name, argv, timeout=BUILD_TIMEOUT, env_extra=None, expect_rc=0, cwd=None):
    """Run a foreground child to exit; drain both streams to a log file.

    Exactly `expect_rc` is accepted. A signal, timeout, exec failure or any
    other exit is a failure, including for negative controls: a control passes
    only when the child fails cleanly in the intended way (the caller checks the
    diagnostic). Crash text in a log of an expected failure is also rejected."""
    env = dict(os.environ)
    env["TMPDIR"] = os.path.join(RUN, "tmp")
    env["ODIN_BUILD_ROOT"] = os.path.join(RUN, "odin-build")
    env.update(env_extra or {})
    path = log_path(name)
    start = time.time()
    status = "ok"
    rc = None
    timed_out = False
    with open(path, "wb") as fh:
        try:
            proc = subprocess.Popen(argv, cwd=cwd or ROOT, env=env, stdout=fh, stderr=subprocess.STDOUT,
                                    start_new_session=True)
            try:
                rc = proc.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                timed_out = True
                try:
                    os.killpg(proc.pid, 9)  # children must not orphan
                except OSError:
                    proc.kill()
                proc.wait()
                rc = proc.returncode
        except OSError as exc:
            fh.write(("exec failed: %s\n" % exc).encode())
            rc = 127
    with open(path, "rb") as rf:
        text = rf.read().decode("utf-8", "replace")
    if timed_out:
        status = "timeout"
    elif rc is not None and rc < 0:
        status = "signal"
    elif rc != expect_rc:
        status = "bad-exit"
    elif expect_rc != 0 and CRASH_RE.search(text):
        status = "crash-text"  # a control that panics or leaks did not fail for the intended reason
    rec = {"name": name, "argv": argv, "rc": rc, "expect_rc": expect_rc, "status": status,
           "seconds": round(time.time() - start, 2), "log": path}
    records.append(rec)
    if status != "ok":
        failures.append("%s: %s (rc=%s, log %s)" % (name, status, rc, path))
    return rec, text


def missing(name, why):
    records.append({"name": name, "status": "MISSING", "why": why})
    failures.append("%s: MISSING evidence: %s" % (name, why))


def expect_tests(name, text, minimum, exact=False):
    m = re.search(r"Finished (\d+) tests?", text)
    ok = bool(m) and (int(m.group(1)) == minimum if exact else int(m.group(1)) >= minimum) and "successful" in text
    if ok and (re.search(r"\bfailed\b|\bFAIL\b", text) or CRASH_RE.search(text)):
        ok = False
    if not ok:
        failures.append("%s: test summary missing or short (want >= %d)" % (name, minimum))
    return ok


def preflight():
    for rel in ["vendor/gekko/status_item/status_item.odin", "odin/tray_model/model.odin",
                raven_paths.RAVEN, "tests/ui_boundary.py"]:
        if not os.path.exists(os.path.join(ROOT, rel)):
            failures.append("preflight: missing %s" % rel)
    for tool in ["odin", "python3"]:
        if shutil.which(tool) is None:
            failures.append("preflight: tool %s not found" % tool)
    quint_home = os.environ.get("QUINT_HOME") or os.path.expanduser("~/.quint")
    for rel in ["rust-evaluator-v0.8.0"]:
        if not os.path.isdir(os.path.join(quint_home, rel)):
            failures.append("preflight: %s missing" % os.path.join(quint_home, rel))
    if shutil.which("quint") is None:
        failures.append("preflight: standalone quint not found")
    # The pending Gekko media contract must be real, never faked locally.
    src = ""
    for rel in ["state/state.odin", "status_item.odin"]:
        p = os.path.join(ROOT, "vendor/gekko/status_item", rel)
        if os.path.exists(p):
            with open(p, encoding="utf-8") as stream:
                src += stream.read()
    decls = [r"^Image_Pair\s*::\s*struct\s*\{[^}]*\bone\b[^}]*\btwo\b", r"^\s+images\s*:\s*Image_Pair",
             r"^MAX_TOOLTIP\s*::"]
    for token, pat in zip(["Image_Pair{one,two}", "Spec/Row.images", "MAX_TOOLTIP"], decls):
        if not re.search(pat, src, re.M | re.S):
            failures.append("preflight: Gekko media contract missing %r (status_item/media/design.md)" % token)
    if len(re.findall(r"^\s+images\s*:\s*Image_Pair", src, re.M)) < 2:
        failures.append("preflight: both Spec.images and Row.images must be declared")


def portable_tests():
    for mode, flags in MODES.items():
        out = os.path.join(RUN, "bin", "portable-" + mode)
        rec, text = run("portable-test-" + mode,
                        ["odin", "test", "odin/tray_host/portable", "-vet", ATTRS, "-out:" + out]
                        + flags + MEM, timeout=PORTABLE_TIMEOUT)
        if rec["status"] == "ok":
            # Exact: every @(test) in the package must have run.
            src = open(os.path.join(HOST, "portable", "portable_test.odin"), encoding="utf-8").read()
            expect_tests("portable-test-" + mode, text, len(re.findall(r"^@\(test\)", src, re.M)), exact=True)


NATIVE = ["worker_rejection", "guards_on_main", "set_defer_display_guards", "dirty_storage", "detached_update_stores_desired_only",
          "attach_without_application_fails", "forced_attach_refusal_and_recovery", "commit_attach_failure_detaches_handle",
          "fixture_perform_id_initial_revision", "reentry_is_busy",
          "valid_host_refusals_snapshot", "mapping_spec_fields", "mapping_maximal_fixture", "mapping_popover_contract"]


def native_tests():
    for mode, flags in MODES.items():
        out = os.path.join(RUN, "bin", "host-" + mode)
        rec, text = run("host-test-worker-" + mode,
                        ["odin", "test", "odin/tray_host", "-vet", ATTRS, "-out:" + out]
                        + GEKKO + flags + MEM
                        + ["-define:ODIN_TEST_INLINE=false", "-define:ODIN_TEST_NAMES=tray_host.worker_rejection"],
                        timeout=BUILD_TIMEOUT)
        if rec["status"] == "ok":
            expect_tests("host-test-worker-" + mode, text, 1)
        inline = out + "-inline"
        for index, scen in enumerate(NATIVE[1:]):
            selected = "-tests:tray_host." + scen
            argv = [inline, selected]
            if index == 0:
                argv = (["odin", "test", "odin/tray_host", "-vet", ATTRS, "-out:" + inline, "-keep-executable"]
                        + GEKKO + flags + MEM + ["-define:ODIN_TEST_INLINE=true", "--", selected])
            rec, text = run("host-test-%s-%s" % (scen, mode), argv)
            if rec["status"] == "ok":
                expect_tests("host-test-%s-%s" % (scen, mode), text, 1, exact=True)
            elif index == 0:
                break


def consumer():
    for mode, flags in MODES.items():
        out = os.path.join(RUN, "bin", "consumer-" + mode)
        rec, _ = run("consumer-build-" + mode,
                     ["odin", "build", "odin/tray_host/consumer", "-vet", ATTRS, "-out:" + out] + GEKKO + flags + MEM)
        if rec["status"] != "ok":
            continue
        rec, text = run("consumer-run-" + mode, [out], timeout=NATIVE_TIMEOUT)
        want = ["begin_accessory", "init", "update_a", "attach", "pump_after_attach", "poll_empty",
                "update_same", "update_b", "pump_after_update", "detach", "reattach",
                "pump_after_reattach", "detach_again", "complete"]
        seen = re.findall(r"^MILESTONE (\S+)", text, re.M)
        if seen != want:
            rec["status"] = "BAD_MILESTONES"
            failures.append("consumer-run-%s: milestones %r, want exactly %r in order" % (mode, seen, want))


def boundary():
    run("ui-boundary", [sys.executable, "-B", "tests/ui_boundary.py"])
    # Source closure: portable code, the replay driver and the oracle must not
    # reach Gekko; the host reaches it only through the status_item facade.
    deps = ".agents/skills/odin-package-design/scripts/deps.py"
    for pkg in ("portable", "replay", "oracle"):
        run("deps-" + pkg, [sys.executable, "-B", deps, "odin/tray_host/" + pkg, "--attribute", "raven_checked",
                            "--attribute", "raven_wrap", "--require", "odin/tray_model",
                            "--forbid", "vendor/gekko"])
    run("deps-tray_host", [sys.executable, "-B", deps, "odin/tray_host", "--collection", "gekko=vendor/gekko",
                           "--attribute", "raven_checked", "--attribute", "raven_wrap",
                           "--require", "odin/tray_host/portable", "--require", "odin/tray_model",
                           "--require", "vendor/gekko/status_item"])


def proofs():
    raven = str(raven_paths.RAVEN)
    olean = os.path.join(RUN, "olean")
    os.makedirs(olean, exist_ok=True)
    env = {"RAVEN_LEAN_SRC": ".", "RAVEN_LEAN_OLEAN": olean, "LEAN_PATH": olean}
    run("lean-prove", [raven, "lean", "prove", "odin/tray_host/proofs/TrayHost.lean"], env_extra=env)
    run("lean-olean", [raven, "lean", "olean", "odin/tray_host/proofs/TrayHost.lean"], env_extra=env)


WITNESSES = ["noGranted", "noMutGrant", "noStaleEvent", "noStaleGenEvent", "noResync",
             "noPublishFail", "noReattach", "noBehind"]
# (name, file under odin/tray_host, old, new, count, also caught by replay)
MUTATIONS = [
    ("stale-revision-accepted", "portable/host.odin", "if ev.revision == 0 || ev.revision != b.revision {", "if false {", 1, True),
    ("stale-handle-accepted", "portable/host.odin", "ev.lifetime == 0 || ev.lifetime != b.lifetime", "false", 1, False),
    ("stale-generation-accepted", "portable/host.odin", "if v.generation != b.generation {", "if false {", 1, True),
    ("foreign-instance-accepted", "portable/host.odin", "if v.instance != b.instance {", "if false {", 1, False),
    ("replace-skips-revision", "portable/host.odin", "c.installed.revision += 1", "c.installed.revision += 2", 1, True),
    ("commit-accepts-foreign-view", "portable/host.odin", "|| !prepared_matches(c, v) {", "{", 2, False),
    ("revision-wraps", "portable/host.odin", "replacing && c.installed.revision == max(u64)", "false", 1, False),
]


def read_json(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def quint():
    model = "odin/tray_host/model/host.qnt"
    traces = os.path.join(RUN, "traces")
    os.makedirs(traces, exist_ok=True)
    run("quint-typecheck", ["quint", "typecheck", model])
    rec, text = run("quint-directed", ["quint", "test", model, "--main", "host", "--backend", "rust",
                                       "--match", ".*Run", "--seed", "20261215",
                                       "--out-itf", traces + "/directed_{test}.itf.json"])
    m = re.search(r"(\d+) passing", text)
    if rec["status"] == "ok" and (not m or int(m.group(1)) < 9 or "failing" in text):
        failures.append("quint-directed: fewer than 9 passing or failures present")
    for seed in ("20261215", "20261216"):
        rec, text = run("quint-run-rust-" + seed,
                        ["quint", "run", "--backend", "rust", "--main", "host", "--init", "init", "--step", "step",
                         "--invariant", "safe", "--max-samples", "50", "--max-steps", "60", "--n-traces", "50",
                         "--seed", seed, "--out-itf", traces + "/random_" + seed + "_{seq}.itf.json", model])
    for w in WITNESSES:
        # Each witness is violated by a reachable state: the run must exit 1.
        rec, text = run("quint-witness-" + w,
                        ["quint", "run", "--backend", "rust", "--main", "host", "--init", "init", "--step", "step",
                         "--invariant", w, "--max-steps", "14", "--max-samples", "3000", "--seed", "20261215",
                         "--out-itf", traces + "/w_" + w + "_{seq}.itf.json", model], expect_rc=1)
        # rc 1 is also what a typecheck or parse error returns. Demand a real
        # violation report and no Quint error code, or the witness is vacuous.
        if rec["status"] == "ok" and (re.search(r"Error \[QNT\d+\]", text, re.I)
                                      or "[violation]" not in text
                                      or ("❌ " + w) not in text):
            failures.append("quint-witness-%s: exit 1 without an invariant violation report (log %s)"
                            % (w, rec["log"]))
    return sorted(glob.glob(traces + "/*.itf.json"))


def replay(files):
    if not files:
        failures.append("replay: no ITF traces were produced")
        return None
    exe = os.path.join(RUN, "bin", "replay")
    rec, _ = run("replay-build", ["odin", "build", "odin/tray_host/replay", "-vet", "-debug", ATTRS, "-out:" + exe])
    if rec["status"] != "ok":
        return None
    # The last planned build replays every directed, random and witness trace.
    # In the release check that is the optimized build, and the debug build
    # replays the directed traces first.
    sexe = exe
    for mode in list(MODES)[1:]:
        sexe = os.path.join(RUN, "bin", "replay-" + mode)
        rec, _ = run("replay-build-" + mode, ["odin", "build", "odin/tray_host/replay", "-vet", *MODES[mode], ATTRS,
                                              "-out:" + sexe])
        if rec["status"] != "ok":
            return None
    directed = [f for f in files if os.path.basename(f).startswith("directed_")]
    if not directed:
        failures.append("replay: no directed traces")
        return None
    if sexe != exe:
        rec, _ = run("replay-clean-debug-directed", [exe] + directed, timeout=REPLAY_TIMEOUT)
        if rec["status"] != "ok":
            return None
    rec, text = run("replay-clean", [sexe] + files, timeout=REPLAY_TIMEOUT)
    if rec["status"] != "ok":
        return None
    nrandom = {s: len([f for f in files if "random_" + s in os.path.basename(f)]) for s in ("20261215", "20261216")}
    for s, n in nrandom.items():
        if n < 1:
            failures.append("replay: no random traces for seed %s" % s)
    m = re.search(r"replay ok: (\d+) traces (\d+) states (\d+) ops (\d+) events-granted (\d+) events-rejected", text)
    if not m or int(m.group(1)) != len(files) or int(m.group(4)) < 20 or int(m.group(5)) < 20:
        failures.append("replay-clean: coverage summary missing or too small: %s" % (m and m.group(0)))
    ops = set()
    for f in files:
        for st in read_json(f)["states"]:
            ops.add(st["op"])
    for need in ["update", "attach", "publish_fail", "resync", "detach", "event"]:
        if need not in ops:
            failures.append("replay: traces never exercised %s" % need)
    return sexe


CASE_RE = re.compile(r"^CASE (\d+) (\S+) ([0-9 ]*) = (\S+)$", re.M)
ORACLE_RE = re.compile(r"ORACLE (\d+) (\S+)")
ORACLE_MIN = {"lookup": 40, "strip": 200, "gauge": 200, "replace": 6, "route": 1000}
ORACLE_ENV = {}


def parse_cases(text):
    return [(int(m.group(1)), m.group(2), m.group(3), m.group(4)) for m in CASE_RE.finditer(text)]


def oracle_coverage(cases):
    """The corpus must exercise accepting and rejecting branches of each decision."""
    by_tag = {}
    for _, tag, _, res in cases:
        by_tag.setdefault(tag, []).append(res)
    for tag, minimum in ORACLE_MIN.items():
        if len(by_tag.get(tag, [])) < minimum:
            failures.append("oracle: only %d %s cases (want >= %d)" % (len(by_tag.get(tag, [])), tag, minimum))
    for tag in ("lookup", "replace"):
        res = set(by_tag.get(tag, []))
        if "n" not in res or len(res) < 2:
            failures.append("oracle: %s cases lack both accepted and rejected results" % tag)
    for tag in ("strip", "gauge"):
        if set(by_tag.get(tag, [])) != {"0", "1"}:
            failures.append("oracle: %s cases lack both accepted and rejected results" % tag)
    verdicts = set(by_tag.get("route", []))
    for need in ["0", "1", "2", "3", "4", "6", "7"]:
        if need not in verdicts:
            failures.append("oracle: route corpus never produced verdict %s" % need)


def lean_eval(name, cases):
    """Feed the case inputs (never the results) to Lean; return {index: result}."""
    corpus = os.path.join(RUN, name + ".corpus")
    with open(corpus, "w", encoding="utf-8") as fh:
        for idx, tag, inputs, _ in cases:
            fh.write("%d %s %s\n" % (idx, tag, inputs.strip()))
    olean = os.path.join(RUN, "olean-eval")
    os.makedirs(olean, exist_ok=True)
    env = {"RAVEN_LEAN_SRC": ".", "RAVEN_LEAN_OLEAN": olean, "LEAN_PATH": olean,
           "TRAY_HOST_ORACLE_IN": corpus}
    rec, text = run(name, [str(raven_paths.RAVEN), "lean", "olean",
                           "odin/tray_host/proofs/Eval.lean"], env_extra=env)
    if rec["status"] != "ok":
        return None
    return {int(m.group(1)): m.group(2) for m in ORACLE_RE.finditer(text)}


def oracle_diff(cases, lean):
    bad = []
    if len(lean) != len(cases):
        bad.append("Lean produced %d results for %d cases" % (len(lean), len(cases)))
    for idx, tag, inputs, res in cases:
        if lean.get(idx) != res:
            bad.append("case %d %s %s: odin=%s lean=%s" % (idx, tag, inputs.strip(), res, lean.get(idx)))
    return bad


def oracle():
    exe = os.path.join(RUN, "bin", "oracle")
    rec, _ = run("oracle-build", ["odin", "build", "odin/tray_host/oracle", "-vet", "-debug", ATTRS,
                                  "-out:" + exe])
    if rec["status"] != "ok":
        return None
    rec, text = run("oracle-odin", [exe])
    if rec["status"] != "ok":
        return None
    cases = parse_cases(text)
    m = re.search(r"oracle ok: (\d+) cases", text)
    if not m or int(m.group(1)) != len(cases) or [c[0] for c in cases] != list(range(len(cases))):
        failures.append("oracle: case numbering or summary inconsistent")
        return None
    oracle_coverage(cases)
    lean = lean_eval("oracle-lean", cases)
    if lean is None:
        return None
    bad = oracle_diff(cases, lean)
    for b in bad[:20]:
        failures.append("oracle: mismatch: " + b)
    if bad:
        return None
    records.append({"name": "oracle-compare", "status": "ok", "cases": len(cases)})
    return cases, lean


# The numbering mutant rejects the last row. Accepting one past it would crash
# before the oracle comparison.
ORACLE_MUTATIONS = [
    ("oracle-geometry-doubling-skipped", "portable/map.odin",
     "if u64(im.w2) != 2 * u64(im.w1) || u64(im.h2) != 2 * u64(im.h1) {", "if false {", "strip"),
    ("oracle-numbering-last-row-rejected", "portable/map.odin", "id > u64(count)", "id >= u64(count)", "lookup"),
    ("oracle-stale-revision-accepted", "portable/host.odin",
     "if ev.revision == 0 || ev.revision != b.revision {", "if false {", "route"),
    ("oracle-revision-ceiling-removed", "portable/host.odin",
     "replacing && c.installed.revision == max(u64)", "false", "replace"),
]


def oracle_controls(baseline):
    if baseline is None:
        failures.append("oracle-controls: no clean oracle baseline")
        return
    cases, lean = baseline
    # A flipped result must be reported, in every decision family.
    for tag in ORACLE_MIN:
        flipped = [(i, t, inp, ("x" if res != "x" else "y") if (t == tag and i == next(
            c[0] for c in cases if c[1] == tag)) else res) for i, t, inp, res in cases]
        if not oracle_diff(flipped, lean):
            failures.append("oracle-control-flip-%s: tampered result went undetected" % tag)


def oracle_mutations(baseline):
    cases, lean = baseline
    for name, rel, old, new, family in ORACLE_MUTATIONS:
        root = os.path.join(RUN, "mut", name)
        copy_sources(root, ["tray_host/portable", "tray_host/oracle"])
        target = os.path.join(root, "odin", "tray_host", rel)
        with open(target, encoding="utf-8") as fh:
            text = fh.read()
        if text.count(old) != 1:
            failures.append("control %s ineffective: anchor found %d times" % (name, text.count(old)))
            continue
        with open(target, "w", encoding="utf-8") as fh:
            fh.write(text.replace(old, new))
        bexe = os.path.join(root, "oracle")
        rec, _ = run(name + "-build", ["odin", "build", os.path.join(root, "odin/tray_host/oracle"), "-debug",
                                       ATTRS, "-out:" + bexe])
        if rec["status"] != "ok":
            continue
        # The mutant must run to a clean exit 0 with the complete corpus and
        # then diverge from Lean. A crash, signal or leak is not a detection:
        # `run` fails the control for any non-zero exit.
        rec, out = run(name + "-run", [bexe], expect_rc=0)
        if rec["status"] != "ok":
            continue
        mutated = parse_cases(out)
        if len(mutated) != len(cases):
            failures.append("%s: mutant emitted %d cases, baseline %d" % (name, len(mutated), len(cases)))
        elif not oracle_diff(mutated, lean):
            failures.append("%s: mutated production code still agrees with Lean" % name)
        else:
            diverged = {m[1] for m, c in zip(mutated, cases) if m[3] != c[3]}
            if family not in diverged:
                failures.append("%s: diverged in %s, not the intended %s family" % (name, sorted(diverged), family))


def copy_sources(root, pkgs):
    for pkg in pkgs + ["tray_model", "usage_windows"]:
        dst = os.path.join(root, "odin", pkg)
        os.makedirs(dst, exist_ok=True)
        srcdir = os.path.join(ROOT, "odin", pkg)
        for fn in os.listdir(srcdir):
            if fn.endswith((".odin", "_seed.txt")):  # tray_model #loads its oracle seed
                shutil.copy(os.path.join(srcdir, fn), os.path.join(dst, fn))


def tamper(src, dst, how):
    doc = read_json(src)

    def val(v):
        return int(v["#bigint"]) if isinstance(v, dict) else v

    def bump(v):
        return {"#bigint": str(int(v["#bigint"]) + 1)} if isinstance(v, dict) else v + 1

    for st in doc["states"][1:]:
        if how == "granted" and st["op"] == "event" and st["granted"] is True:
            st["granted"] = False
        elif how == "brev" and st["op"] in ("attach", "resync"):
            st["brev"] = bump(st["brev"])
        elif how == "delivered" and st["op"] == "event" and st["granted"] is True:
            st["delivered"] = bump(st["delivered"])
        elif how == "stale-ok" and st["op"] == "event" and st["granted"] is False and st["attached"] is True \
                and val(st["evRev"]) != 0:
            st["granted"] = True
        else:
            continue
        with open(dst, "w", encoding="utf-8") as fh:
            json.dump(doc, fh)
        return True
    return False


def tamper_controls(exe, files):
    for how in ["granted", "brev", "delivered", "stale-ok"]:
        dst = os.path.join(RUN, "tamper-" + how + ".itf.json")
        if not any(tamper(f, dst, how) for f in files):
            failures.append("replay-tamper-%s: no trace had a site" % how)
            continue
        rec, text = run("replay-tamper-" + how, [exe, dst], expect_rc=1)
        if rec["status"] == "ok" and not re.search(MISMATCH_RE, text):
            failures.append("replay-tamper-%s: failed without a state mismatch report" % how)


def mutation_controls(files):
    for name, rel, old, new, count, replayed in MUTATIONS:
        root = os.path.join(RUN, "mut", name)
        for pkg in ["tray_host/portable", "tray_host/replay", "tray_model", "usage_windows"]:
            dst = os.path.join(root, "odin", pkg)
            os.makedirs(dst, exist_ok=True)
            srcdir = os.path.join(ROOT, "odin", pkg)
            for fn in os.listdir(srcdir):
                if fn.endswith((".odin", "_seed.txt")):  # tray_model #loads its oracle seed
                    shutil.copy(os.path.join(srcdir, fn), os.path.join(dst, fn))
        target = os.path.join(root, "odin", "tray_host", rel)
        with open(target, encoding="utf-8") as fh:
            text = fh.read()
        if text.count(old) != count:
            failures.append("control %s ineffective: anchor found %d times, need %d" % (name, text.count(old), count))
            continue
        with open(target, "w", encoding="utf-8") as fh:
            fh.write(text.replace(old, new))
        rec, out = run("control-%s-test" % name,
                       ["odin", "test", os.path.join(root, "odin/tray_host/portable"), "-debug", ATTRS,
                        "-out:" + os.path.join(root, "t")] + MEM, expect_rc=1, timeout=PORTABLE_TIMEOUT)
        if rec["status"] == "ok" and (re.search(r"Error:|Syntax Error", out) or "failed" not in out):
            failures.append("control-%s-test: failed for a reason other than a failing test" % name)
        if replayed:
            bexe = os.path.join(root, "replay")
            rec, _ = run("control-%s-build" % name,
                         ["odin", "build", os.path.join(root, "odin/tray_host/replay"), *MODES[LAST], ATTRS,
                          "-out:" + bexe])
            if rec["status"] == "ok":
                rec, out = run("control-%s-replay" % name, [bexe] + files, expect_rc=1, timeout=REPLAY_TIMEOUT)
                if rec["status"] == "ok" and not re.search(MISMATCH_RE, out):
                    failures.append("control-%s-replay: no state mismatch report" % name)


MAPPING_MUTATIONS = [
    ("mapping-no-popover", "mapping.odin", "popover           = true,", "popover           = false,",
     "the menu stays open only as a popover"),
    ("mapping-no-primary", "mapping.odin", "primary_action_id = primary_id,", "primary_action_id = 0,",
     "expected primary to be 1, got 0"),
    ("mapping-no-keep-open", "mapping.odin", 'keep_open = (e.id == "refresh")', "keep_open = false",
     "expected kept to be 1, got 0"),
]


def mapping_controls():
    for name, rel, old, new, message in MAPPING_MUTATIONS:
        root = os.path.join(RUN, "mut", name)
        copy_sources(root, ["tray_host", "tray_host/portable"])
        vendor = os.path.join(root, "vendor")
        os.makedirs(vendor)
        for dep in ("gekko", "raven"):
            os.symlink(os.path.join(ROOT, "vendor", dep), os.path.join(vendor, dep))
        target = os.path.join(root, "odin", "tray_host", rel)
        with open(target, encoding="utf-8") as fh:
            source = fh.read()
        if source.count(old) != 1:
            failures.append(f"{name}: expected exactly one mutation anchor")
            continue
        with open(target, "w", encoding="utf-8") as fh:
            fh.write(source.replace(old, new))
        rec, output = run(name,
                          ["odin", "test", "odin/tray_host", "-vet", ATTRS, "-out:" + os.path.join(root, "test")]
                          + GEKKO + MODES["debug"] + MEM
                          + ["-define:ODIN_TEST_INLINE=true", "--", "-tests:tray_host.mapping_popover_contract"],
                          cwd=root, expect_rc=1, timeout=1800)
        if rec["status"] == "ok" and (not re.search(r"Finished 1 test\b", output) or message not in output):
            failures.append(f"{name}: expected failing popover assertion {message!r} (log {rec['log']})")


def negative_controls(files, exe, baseline):
    if failures or exe is None:
        records.append({"name": "negative-controls", "status": "SKIPPED",
                        "why": "baseline gate did not pass; controls run only after clean baselines"})
        if not failures:
            failures.append("negative-controls: skipped without a replay runner")
        return
    tamper_controls(exe, files)
    oracle_controls(baseline)
    if not failures:
        anchors = [fault_controls.Anchor(name, f"odin/tray_host/{rel}", old, count)
                   for name, rel, old, _, count, _ in MUTATIONS]
        anchors += [fault_controls.Anchor(name, f"odin/tray_host/{rel}", old)
                    for name, rel, old, _, _ in ORACLE_MUTATIONS + MAPPING_MUTATIONS]

        def source_controls():
            mutation_controls(files)
            oracle_mutations(baseline)
            mapping_controls()

        fault_controls.gate("verify:tray-host", len(records), anchors, source_controls)


def tool_versions():
    out = {}
    for name, argv in [("odin", ["odin", "version"]), ("quint", ["quint", "--version"]),
                       ("raven", [str(raven_paths.RAVEN), "--version"]),
                       ("gekko-rev", ["git", "-C", os.path.join(ROOT, "vendor", "gekko"), "rev-parse", "HEAD"]),
                       ("raven-vendor-rev", ["git", "-C", os.path.join(ROOT, "vendor", "raven"), "rev-parse", "HEAD"])]:
        try:
            r = subprocess.run(argv, capture_output=True, text=True, timeout=30, cwd=ROOT)
            out[name] = (r.stdout + r.stderr).strip().splitlines()[:1]
        except (OSError, subprocess.SubprocessError) as exc:
            out[name] = ["unavailable: %r" % (exc,)]
    return out


def source_hashes():
    import hashlib
    out = {}
    for path in sorted(glob.glob(os.path.join(HOST, "**", "*"), recursive=True)):
        if os.path.isfile(path) and path.endswith((".odin", ".py", ".lean", ".qnt")):
            out[os.path.relpath(path, ROOT)] = hashlib.sha256(open(path, "rb").read()).hexdigest()
    return out


def main():
    for d in ["logs", "tmp", "bin", "odin-build", "raven-build"]:
        os.makedirs(os.path.join(RUN, d), exist_ok=True)
    print("run directory:", RUN)
    stray_before = set(os.listdir(ROOT))
    # Detect a leftover directory created by a legacy checker.
    legacy_output = os.path.join(ROOT, "_apalache-out")
    if os.path.isdir(legacy_output) and not os.path.islink(legacy_output):
        failures.append("workspace pollution: stale _apalache-out in repository root; remove it")
    try:
        preflight()
        portable_tests()
        if not any(f.startswith("preflight: Gekko") for f in failures):
            native_tests()
            consumer()
        else:
            missing("native-tests", "Gekko media contract absent; native host and consumer cannot compile")
        boundary()
        proofs()
        files = quint()
        exe = replay(files)
        baseline = oracle()
        negative_controls(files, exe, baseline)
    except Exception as exc:  # the manifest must record an aborted gate too
        failures.append("gate aborted: %r" % (exc,))
    finally:
        # Tools must keep scratch under the run directory.
        for extra in sorted(set(os.listdir(ROOT)) - stray_before):
            failures.append("workspace pollution: new top-level entry %s" % extra)
        summary = {"run": RUN, "records": records, "failures": failures, "passed": not failures,
                   "tools": tool_versions(), "source_sha256": source_hashes()}
        with open(os.path.join(RUN, "manifest.json"), "w") as fh:
            json.dump(summary, fh, indent=2)
    for rec in records:
        print("%-45s %s" % (rec["name"], rec["status"]))
    if failures:
        print("\nFAILED:")
        for f in failures:
            print(" -", f)
        print("manifest:", os.path.join(RUN, "manifest.json"))
        return 1
    print("PASS (manifest %s)" % os.path.join(RUN, "manifest.json"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
