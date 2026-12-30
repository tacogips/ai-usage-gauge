#!/usr/bin/env python3
"""Regression probes for the oracle-control detectors of check.py.

    python3 -B odin/tray_model/check_test.py -v

check.py runs this file as the mandatory `detector-tests` stage and requires
every name in check.DETECTOR_PROBES to be reported passing. No Odin, Lean or
Quint is run here: transcripts are synthesized in the shape the pinned runner
parser accepts, from the verified corpus rows (tools/lean_oracle.py) and the
independent mutation models in check.py. The probes show that the verdict
logic accepts exactly the seven valid mutant transcripts and clean runs and
rejects every degraded evidence form. Comments, not docstrings, describe the
probes so that `-v` prints one `... ok` line per test name.
"""

import contextlib
import hashlib
import io
import json
import os
import sys
import tempfile
import unittest
from functools import lru_cache
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE / "tools"))
import check  # noqa: E402
import lean_oracle as lo  # noqa: E402

FILE = check.ORACLE_TEST_FILE


@lru_cache(maxsize=1)
def corpus() -> str:
    lean = [f"{line} => {res}" for line, res in lo.cases()]
    return check.merge_frac_bits(lean, dict(lo.frac_bits()))


@lru_cache(maxsize=1)
def test_src() -> str:
    return (HERE / FILE).read_text(encoding="utf-8")


@lru_cache(maxsize=None)
def expected_for(name: str) -> tuple:
    return tuple(check.oracle_expected(entry(name).family, corpus(), test_src()))


def entry(name: str) -> check.OracleMutation:
    return next(e for e in check.ORACLE_MUTATIONS if e.name == name)


def transcript(suffix: str, expected, success: bool = False, proc: str = "", summary: bool = True) -> str:
    proc = proc or f"lean_oracle_{suffix}"
    lines = ["[INFO ] --- [2026-01-01 00:00:00] Starting test runner with 1 thread.",
             "[INFO ] --- [2026-01-01 00:00:00] Selected 1 test in 1 package."]
    for line, msg in expected:
        lines.append(f"[ERROR] --- [2026-01-01 00:00:00] [{FILE}:{line}:{proc}()] {msg}")
    if summary:
        lines.append("Finished 1 test in 1.5ms. The test was successful." if success
                     else "Finished 1 test in 1.5ms. The test failed.")
    return "\n".join(lines) + "\n"


def mutant_ok(name: str, text: str, rc: int = 1, kind: str = "exit", expected=None) -> bool:
    e = entry(name)
    exp = list(expected_for(name)) if expected is None else expected
    return check.oracle_verdict("mutant", e.suffix, exp, rc, text, kind)[0]


def good(name: str) -> str:
    return transcript(entry(name).suffix, expected_for(name))


# (checkout, raven directory, raven symlink target), relative to a synthetic root
# whose home directory is "home".
LAYOUTS = {
    "checkout-relative": ("work/checkout", "work/checkout/raven-output", None),
    "home-nested": ("home/src/checkout", "home/src/checkout/raven-output", None),
    "redirected-to-home": ("work/checkout", "work/checkout/raven-output", "home/Library/Caches/raven/key"),
    "external-with-spaces": ("home/src/checkout", "external disk/raven build root", None),
}


@contextlib.contextmanager
def relocated(layout: str):
    """Point check.py at synthetic roots; yields (home, checkout, console)."""
    checkout_name, raven_name, target_name = LAYOUTS[layout]
    with tempfile.TemporaryDirectory() as td:
        root = Path(td).resolve()
        home, checkout, raven = root / "home", root / checkout_name, root / raven_name
        home.mkdir()
        checkout.mkdir(parents=True, exist_ok=True)
        raven.parent.mkdir(parents=True, exist_ok=True)
        if target_name:
            (root / target_name).mkdir(parents=True)
            raven.symlink_to(root / target_name)
        raven.mkdir(exist_ok=True)
        console = io.StringIO()
        with mock.patch.dict(os.environ, {"HOME": str(home)}), mock.patch.object(check, "CHECKOUT", checkout), \
                mock.patch.object(check.raven_paths, "run_dir", side_effect=lambda prefix: Path(
                    tempfile.mkdtemp(prefix=prefix + ".", dir=raven))), contextlib.redirect_stdout(console):
            yield home, checkout, console


def recorded_run() -> check.Run:
    """A real run with one in-process stage and one command stage, both passing
    and both mentioning the private roots."""
    run = check.Run()
    private = f"{check.CHECKOUT}/a {Path.home()}/b"
    run.record("in-process", True, private)
    run.stage("command", [sys.executable, "-I", "-c", "import sys; print(sys.argv[1])", private])
    return run


class OracleVerdictProbes(unittest.TestCase):
    # Every probe in check.DETECTOR_PROBES is a method below, and no other test exists.
    def test_probe_inventory_is_complete(self):
        names = set()
        for cls in (OracleVerdictProbes, HarnessProbes):
            names |= {n for n in dir(cls) if n.startswith("test_")}
        self.assertEqual(names, set(check.DETECTOR_PROBES))
        self.assertEqual(len(check.DETECTOR_PROBES), len(set(check.DETECTOR_PROBES)))
        self.assertEqual(len(check.ORACLE_MUTATIONS), 7)
        for e in check.ORACLE_MUTATIONS:
            self.assertIn(f"lean_oracle_{e.suffix} :: proc", test_src())

    # All seven valid transcripts, derived from the corpus, are accepted.
    def test_seven_valid_transcripts_accepted(self):
        for e in check.ORACLE_MUTATIONS:
            self.assertTrue(expected_for(e.name), e.name)
            ok, detail = check.oracle_verdict("mutant", e.suffix, list(expected_for(e.name)), 1, good(e.name))
            self.assertTrue(ok, f"{e.name}: {detail}")

    # Each family has a real corpus witness, including the binary tie.
    def test_every_family_has_a_real_witness(self):
        for e in check.ORACLE_MUTATIONS:
            self.assertGreater(len(expected_for(e.name)), 0, e.name)
        tie = [m for _, m in expected_for("oracle-binary-tie") if m.startswith("frac 0 9007199254740993 0 18014398509481984 0")]
        self.assertEqual(len(tie), 1)
        self.assertTrue(tie[0].endswith("bits 3fe0000000000001 want 3fe0000000000000"), tie[0])
        # The sole-checked pie witness reports two paired diagnostics per row.
        pie = expected_for("oracle-last-pie")
        self.assertEqual(len(pie) % 2, 0)
        self.assertNotEqual(pie[0][0], pie[1][0])
        # Sites are distinct per assertion kind and come from the source, not constants.
        self.assertEqual(len({check.oracle_site(test_src(), k) for k in check.ORACLE_SITES}), len(check.ORACLE_SITES))
        src = test_src()
        marker = next(line for line in src.splitlines() if "bits == want_bits" in line)
        with self.assertRaises(ValueError):
            check.oracle_site(src.replace(marker, marker + "\n" + marker), "frac")

    # Pristine and restored phases need exit 0, one success and no assertions.
    def test_clean_phases_accepted(self):
        for e in check.ORACLE_MUTATIONS:
            text = transcript(e.suffix, [], success=True)
            for phase in ("pristine", "restored"):
                self.assertTrue(check.oracle_verdict(phase, e.suffix, [], 0, text)[0], e.name)

    def test_clean_phase_rejections(self):
        e = entry("oracle-cents")
        ok = transcript(e.suffix, [], success=True)
        failing = good(e.name)
        self.assertFalse(check.oracle_verdict("pristine", e.suffix, [], 1, ok)[0])
        self.assertFalse(check.oracle_verdict("restored", e.suffix, [], 1, failing)[0])
        self.assertFalse(check.oracle_verdict("pristine", e.suffix, [], 0, failing)[0])
        # a success that still logged an assertion, two summaries, or none
        extra = transcript(e.suffix, list(expected_for(e.name))[:1], success=True)
        self.assertFalse(check.oracle_verdict("restored", e.suffix, [], 0, extra)[0])
        self.assertFalse(check.oracle_verdict("pristine", e.suffix, [], 0, ok + ok)[0])
        self.assertFalse(check.oracle_verdict("pristine", e.suffix, [], 0, "")[0])
        self.assertFalse(check.oracle_verdict("pristine", e.suffix, [], 0, transcript(e.suffix, [], True, summary=False))[0])

    # A bare failure, with or without unrelated diagnostics, is not evidence.
    def test_generic_failure_rejected(self):
        e = entry("oracle-title-tie")
        self.assertFalse(mutant_ok(e.name, "Finished 1 test in 1ms. The test failed.\n"))
        self.assertFalse(mutant_ok(e.name, "[ERROR] --- failed\nFinished 1 test in 1ms. The test failed.\n"))
        self.assertFalse(mutant_ok(e.name, transcript(e.suffix, [(1, "failed")])))
        self.assertFalse(mutant_ok(e.name, transcript(e.suffix, [])))

    # Same public test, other family or another mutant's assertions.
    def test_wrong_family_in_same_test_rejected(self):
        pairs = (("oracle-title-tie", "oracle-cents"), ("oracle-cents", "oracle-title-tie"),
                 ("oracle-reduce-round", "oracle-bar-class"), ("oracle-bar-class", "oracle-reduce-round"))
        for want, other in pairs:
            self.assertEqual(entry(want).suffix, entry(other).suffix)
            self.assertFalse(mutant_ok(want, good(other)), f"{want} accepted {other}")
        # a different public test entirely
        self.assertFalse(mutant_ok("oracle-binary-tie", good("oracle-until-borrow")))

    def test_wrong_site_test_row_value_rejected(self):
        for e in check.ORACLE_MUTATIONS:
            exp = list(expected_for(e.name))
            line, msg = exp[0]
            for label, bad in (("site", [(line + 1, msg)] + exp[1:]),
                               ("row", [(line, msg.replace(" ", "  ", 1))] + exp[1:]),
                               ("value", [(line, msg[:-1] + ("0" if msg[-1] != "0" else "1"))] + exp[1:])):
                self.assertFalse(mutant_ok(e.name, transcript(e.suffix, bad)), f"{e.name} accepted a wrong {label}")
            self.assertFalse(mutant_ok(e.name, transcript(e.suffix, exp, proc="lean_oracle_normalization")), e.name)
            wrong_file = good(e.name).replace(FILE, "model_test.odin")
            self.assertFalse(mutant_ok(e.name, wrong_file), e.name)

    def test_modified_and_extra_output_rejected(self):
        for e in check.ORACLE_MUTATIONS:
            text = good(e.name)
            for tail in ("\nextra line\n", "\n[ERROR] --- [other.odin:1:x()] boom\n",
                         f"\n[ERROR] --- [{FILE}:1:lean_oracle_{e.suffix}()] extra\n"):
                self.assertFalse(mutant_ok(e.name, text + tail), e.name)
            self.assertFalse(mutant_ok(e.name, text.replace("\nFinished", "x\nFinished", 1)), e.name)
            self.assertFalse(mutant_ok(e.name, "Warning: odd\n" + text), e.name)

    def test_dropped_and_duplicated_assertions_rejected(self):
        for e in check.ORACLE_MUTATIONS:
            exp = list(expected_for(e.name))
            if len(exp) > 1:
                self.assertFalse(mutant_ok(e.name, transcript(e.suffix, exp[:-1])), f"{e.name} dropped")
                self.assertFalse(mutant_ok(e.name, transcript(e.suffix, exp[::-1] if exp[::-1] != exp else exp[1:])), e.name)
            self.assertFalse(mutant_ok(e.name, transcript(e.suffix, exp + exp[:1])), f"{e.name} duplicated")
            self.assertFalse(mutant_ok(e.name, transcript(e.suffix, exp[1:])), f"{e.name} first dropped")
        # one valid witness left of a multi-witness family is still rejected
        self.assertGreater(len(expected_for("oracle-title-tie")), 1)
        self.assertFalse(mutant_ok("oracle-title-tie", transcript("title_and_cents", expected_for("oracle-title-tie")[:1])))

    def test_partial_summary_and_compiler_exit_rejected(self):
        e = entry("oracle-until-borrow")
        text = good(e.name)
        self.assertFalse(mutant_ok(e.name, transcript(e.suffix, expected_for(e.name), summary=False)))
        self.assertFalse(mutant_ok(e.name, text.replace(" The test failed.", "")))
        self.assertFalse(mutant_ok(e.name, text.replace("Finished 1 test in 1.5ms. The test failed.", "Finished 1 test in")))
        compiler = "odin/tray_model/numeric.odin(12:3) Error: Undeclared name: x\n"
        self.assertFalse(mutant_ok(e.name, compiler))
        self.assertFalse(mutant_ok(e.name, compiler + text))
        self.assertFalse(mutant_ok(e.name, text.replace("Finished 1 test", "Finished 2 tests")))

    def test_other_exits_crash_timeout_rejected(self):
        e = entry("oracle-bar-class")
        text = good(e.name)
        for rc in (2, 3, 134, 139, -6, -11, -9, 255):
            self.assertFalse(mutant_ok(e.name, text, rc=rc), rc)
        self.assertFalse(mutant_ok(e.name, "TIMEOUT", rc=-1, kind="timeout"))
        self.assertFalse(mutant_ok(e.name, text, rc=1, kind="timeout"))
        self.assertFalse(mutant_ok(e.name, "cannot execute", rc=-2, kind="exec"))
        self.assertFalse(check.oracle_verdict("pristine", e.suffix, [], 0, "TIMEOUT", "timeout")[0])
        self.assertFalse(check.oracle_verdict("restored", e.suffix, [], -11, transcript(e.suffix, [], True))[0])

    def test_memory_errors_and_panics_rejected(self):
        for e in check.ORACLE_MUTATIONS:
            text = good(e.name)
            for bad in ("\nleaks: 2\n", "\n3 bad frees\n", "\nmemory leak at 0x1\n", "\npanic: oops\n",
                        "\nSegmentation fault\n", "\nIllegal instruction\n"):
                self.assertFalse(mutant_ok(e.name, text + bad), f"{e.name} accepted {bad!r}")
        clean = transcript("pie_clicks", [], True)
        self.assertFalse(check.oracle_verdict("pristine", "pie_clicks", [], 0, clean + "leaks: 1\n")[0])

    def test_mutant_success_rejected(self):
        for e in check.ORACLE_MUTATIONS:
            clean = transcript(e.suffix, [], success=True)
            self.assertFalse(mutant_ok(e.name, clean, rc=0), e.name)
            self.assertFalse(mutant_ok(e.name, clean, rc=1), e.name)
            self.assertFalse(mutant_ok(e.name, good(e.name), rc=0), e.name)
        self.assertFalse(mutant_ok("oracle-title-tie", good("oracle-title-tie"), expected=[]))

    # Each anchor must match its real source exactly the planned number of times.
    def test_missing_anchor_detected(self):
        self.assertIsNone(check.anchor_problem("x", "a b a", "b", 1))
        self.assertIn("ineffective", check.anchor_problem("x", "a b a", "c", 1))
        self.assertIn("ineffective", check.anchor_problem("x", "a b a", "a", 1))
        for m in check.ORACLE_MUTATIONS:
            text = (HERE / m.file).read_text(encoding="utf-8")
            self.assertIsNone(check.anchor_problem(m.name, text, m.old, m.count), m.name)
        with self.assertRaises(ValueError):
            check.oracle_site("no tests here", "title")


class HarnessProbes(unittest.TestCase):
    # A missing or duplicated baseline stage is reported, including ratio-check.
    def test_baseline_failure_and_inventory_detected(self):
        stages = [{"stage": "masks-check"}, {"stage": "masks-check"}]
        problems = check.inventory_problems(stages, ["masks-check", "ratio-check"])
        self.assertTrue(any("ratio-check" in p for p in problems))
        self.assertTrue(any("more than once" in p for p in problems))
        self.assertEqual(check.inventory_problems([{"stage": "a"}], ["a"]), [])
        plain = check.baseline_stages(("debug",))
        both = check.baseline_stages(("debug", "speed"))
        for must in ("ratio-check", "detector-tests", "test-debug", "lean-oracle-test-debug",
                     "replay-clean", "lean-oracle-merged-shape"):
            self.assertIn(must, plain)
        self.assertFalse([name for name in plain if name.endswith("-speed")])
        self.assertEqual(sorted(set(both) - set(plain)), sorted(
            ["test-speed", "lean-oracle-test-speed", "consumer-build-speed",
             "consumer-run-speed", "consumer-otool-speed"]))
        self.assertEqual(len(both) - len(plain), 5)
        with self.assertRaises(ValueError):
            check.baseline_stages(())
        src = Path(check.__file__).read_text(encoding="utf-8")
        # a failed baseline records no controls: the skip message is part of main()
        self.assertIn("negative controls skipped", src)

    def test_missing_detector_evidence_detected(self):
        names = check.DETECTOR_PROBES
        full = "\n".join(f"{n} (check_test.X.{n}) ... ok" for n in names) + f"\n\nRan {len(names)} tests in 0.1s\n\nOK\n"
        self.assertEqual(check.detector_problems(0, full), [])
        self.assertTrue(check.detector_problems(0, full.replace(f"{names[3]} (check_test.X.{names[3]}) ... ok\n", "")))
        self.assertTrue(check.detector_problems(1, full))
        self.assertTrue(check.detector_problems(0, full.replace("OK\n", "FAILED (failures=1)\n")))
        self.assertTrue(check.detector_problems(0, full.replace(" ... ok", " ... skipped 'x'", 1)))
        self.assertTrue(check.detector_problems(0, "Ran 0 tests in 0.0s\n\nOK\n"))
        self.assertTrue(check.detector_problems(0, full + "Traceback (most recent call last):\n"))
        self.assertFalse(check.detector_verdict(0, "", "exit")[0])
        self.assertFalse(check.detector_verdict(0, full, "timeout")[0])
        self.assertTrue(check.detector_verdict(0, full, "exit")[0])

    def test_bad_restoration_detected(self):
        self.assertIsNone(check.restoration_problem("x", b"abc", b"abc"))
        self.assertIsNotNone(check.restoration_problem("x", b"abc", b"abd"))
        self.assertIsNotNone(check.restoration_problem("x", b"abc", b""))

    def test_final_recheck_failure_detected(self):
        ok = f"Finished {check.MIN_TESTS} tests in 1s. All tests were successful.\n"
        self.assertEqual(check.recheck_problems("r", ok, check.MIN_TESTS), [])
        self.assertTrue(check.recheck_problems("r", "", check.MIN_TESTS))
        self.assertTrue(check.recheck_problems("r", "Finished 3 tests in 1s.", None))
        self.assertTrue(check.recheck_problems("r", ok, check.MIN_TESTS + 1))
        # the final stages and their inventory are part of the planned stage list
        src = Path(check.__file__).read_text(encoding="utf-8")
        for stage in ("recheck-clean-tests", "recheck-merged-tests", "-restore-check", "-restored"):
            self.assertIn(stage, src)

    def test_evidence_tampering_detected(self):
        with tempfile.TemporaryDirectory() as td:
            path = Path(td) / "s.log"
            text = "$ cmd\nout\nexit 0\n[ok]\n"
            path.write_text(text, encoding="utf-8")
            stage = {"stage": "s", "ok": True, "exit": 0, "log": "s.log", "sha256": hashlib.sha256(text.encode()).hexdigest()}

            def problems(record):
                return check.evidence_problems([record], Path(td))

            self.assertEqual(problems(stage), [])
            path.write_text(text.replace("out", "OUT"), encoding="utf-8")
            self.assertTrue(problems(stage))
            path.write_text("$ cmd\npartial", encoding="utf-8")
            self.assertTrue(problems(stage))
            path.write_text(text, encoding="utf-8")
            self.assertTrue(problems(dict(stage, exit=1)))
            self.assertTrue(problems(dict(stage, ok=False)))
            self.assertTrue(problems(dict(stage, sha256="0")))
            self.assertTrue(problems(dict(stage, log="gone.log")))

    # Only the three scoped phases select a test; the corpus and floor are never reduced.
    def test_scoped_commands_only_select_tests(self):
        for e in check.ORACLE_MUTATIONS:
            cmd = check.odin_test_cmd("pkg", "out", "/m/oracle.txt", 7, e.suffix)
            names = [c for c in cmd if c.startswith("-define:ODIN_TEST_NAMES=")]
            self.assertEqual(names, [f"-define:ODIN_TEST_NAMES=tray_model.lean_oracle_{e.suffix}"])
            self.assertIn("-define:LEAN_ORACLE=/m/oracle.txt", cmd)
            self.assertIn("-define:LEAN_ORACLE_MIN=7", cmd)
            for flag in ("-vet", "-debug", check.BAD_MEM, check.ATTRS, "-out:out"):
                self.assertIn(flag, cmd)
        unscoped = check.odin_test_cmd("pkg", "out", "/m/o.txt", 7)
        self.assertFalse([c for c in unscoped if "ODIN_TEST_NAMES" in c])
        # The speed-build and mutation-control callers share this builder.
        fast = check.odin_test_cmd("pkg", "out", opt="-o:speed")
        self.assertEqual(fast[:5], ["odin", "test", "pkg", "-vet", "-o:speed"])
        self.assertNotIn("-debug", fast)
        plain = check.odin_test_cmd("pkg", "out", vet=False)
        self.assertNotIn("-vet", plain)
        self.assertEqual(plain[-1], "-out:out")
        # Records keep their positional layout for unpacking.
        for m in check.ORACLE_MUTATIONS:
            self.assertIsInstance(m, check.OracleMutation)
            name, fname, old, new, count, suffix, family = m
            self.assertEqual((name, suffix, family), (m.name, m.suffix, m.family))
            self.assertEqual((fname, old, new, count), (m.file, m.old, m.new, m.count))
        src = Path(check.__file__).read_text(encoding="utf-8")
        self.assertEqual(sum(1 for ln in src.splitlines() if "-define:ODIN_TEST_NAMES" in ln), 1)

    def test_paths_are_redacted(self):
        raw = f"{check.CHECKOUT}/raven-output/x/logs/a.log"
        self.assertNotIn(str(check.CHECKOUT), check.redact(raw))
        self.assertEqual(check.rel(raw), "raven-output/x/logs/a.log")
        self.assertNotIn(str(Path.home()), check.redact(f"{Path.home()}/z"))
        _ok, detail = check.oracle_verdict("mutant", "title_and_cents", [(1, "m")], 1,
                                           f"{check.CHECKOUT}/odin/x.odin(1:1) Error: bad\n")
        self.assertNotIn(str(check.CHECKOUT), detail)

    # A passing run verifies wherever it lives, and its manifest names logs identically.
    def test_relocated_roots_resolve_logs_from_the_run(self):
        for layout in LAYOUTS:
            with self.subTest(layout), relocated(layout) as (home, checkout, console):
                run = recorded_run()
                self.assertEqual(check.completion_problems(run.stages, run.dir), [])
                self.assertEqual(run.finish([]), 0, console.getvalue())
                manifest_text = (run.dir / "manifest.json").read_text(encoding="utf-8")
                manifest = json.loads(manifest_text)
                self.assertEqual((manifest["verdict"], manifest["problems"]), ("PASS", []))
                self.assertEqual([s["log"] for s in manifest["stages"]], ["logs/in-process.log", "logs/command.log"])
                texts = [console.getvalue(), manifest_text, (run.dir / "check.log").read_text(encoding="utf-8")]
                texts += [(run.dir / s["log"]).read_text(encoding="utf-8") for s in run.stages]
                for text in texts:
                    self.assertNotIn(str(home), text)
                    self.assertNotIn(str(checkout), text)

    # Missing, truncated and altered logs still fail in every location.
    def test_relocated_evidence_damage_detected(self):
        damage = {
            "missing": (lambda path: path.unlink(), "missing log"),
            "truncated": (lambda path: path.write_text("$ cmd\npartial", encoding="utf-8"), "log does not match"),
            "tampered": (lambda path: path.write_text("$ x\n" + path.read_text(encoding="utf-8"), encoding="utf-8"),
                         "log does not match"),
        }
        for layout in LAYOUTS:
            for label, (apply, diagnostic) in damage.items():
                with self.subTest(layout=layout, damage=label), relocated(layout) as (home, checkout, console):
                    run = recorded_run()
                    apply(run.dir / "logs" / "command.log")
                    # A digest mismatch with an intact ending is caught by the evidence check alone.
                    incomplete = [] if label == "tampered" else ["incomplete log: logs/command.log"]
                    self.assertEqual(check.completion_problems(run.stages, run.dir), incomplete)
                    self.assertEqual(run.finish([]), 1)
                    manifest_text = (run.dir / "manifest.json").read_text(encoding="utf-8")
                    manifest = json.loads(manifest_text)
                    self.assertEqual(manifest["verdict"], "FAIL")
                    self.assertEqual(len(manifest["problems"]), 1, manifest["problems"])
                    self.assertTrue(manifest["problems"][0].startswith(diagnostic), manifest["problems"])
                    for text in (console.getvalue(), manifest_text):
                        self.assertNotIn(str(home), text)
                        self.assertNotIn(str(checkout), text)

    # Tags apply to nested and symlinked roots; external paths stay readable.
    def test_private_roots_are_redacted_for_display_only(self):
        with relocated("home-nested") as (home, checkout, _console):
            self.assertEqual(check.redact(f"{checkout}/x {home}/y"), "<checkout>/x <home>/y")
            self.assertEqual(check.rel(checkout / "logs" / "a.log"), "logs/a.log")
            self.assertEqual(check.rel(home / "cache" / "a.log"), "<home>/cache/a.log")
            external = home.parent / "external disk" / "a.log"
            self.assertEqual(check.rel(external), str(external))
            link = home.parent / "home-link"
            link.symlink_to(home)
            with mock.patch.dict(os.environ, {"HOME": str(link)}):
                self.assertEqual(check.redact(f"{link}/y {home}/z"), "<home>/y <home>/z")
            run = check.Run()
            run.versions = {"tool": f"unavailable: {home}/bin/tool"}
            self.assertEqual(run.finish([f"cannot read {checkout}/x"]), 1)
            manifest_text = (run.dir / "manifest.json").read_text(encoding="utf-8")
            self.assertNotIn(str(home), manifest_text)
            self.assertNotIn(str(checkout), manifest_text)

    # Aborts and tracebacks reach the console without the private roots.
    def test_uncaught_errors_are_redacted(self):
        with relocated("home-nested") as (home, checkout, _console):
            for error in (OSError(f"{home}/a {checkout}/b"), SystemExit(f"{home}/a {checkout}/b")):
                def fail():
                    raise error

                stderr = io.StringIO()
                with contextlib.redirect_stderr(stderr):
                    self.assertEqual(check.guarded(fail), 1)
                self.assertIn("<home>/a <checkout>/b", stderr.getvalue())
                self.assertNotIn(str(home), stderr.getvalue())
                self.assertNotIn(str(checkout), stderr.getvalue())
            self.assertEqual(check.guarded(lambda: 2), 2)


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0], *sys.argv[1:]])
