#!/usr/bin/env python3
"""Verification driver for odin/gauge_app storage (stage 4).

    mise exec -- python -B odin/usage_storage/check.py

Run from the repository root. Foreground only; every child is drained
to completion and logged under an exclusive
.raven/gauge-usage-storage-check*/ directory. Exit 1 unless every
gate passes; the last line is the manifest (run_dir) path.

Gates (design.md S1-S8):
  1. Lean proofs (proofs/Verified.lean via raven-lean).
  2. Odin tests both modes for usage_storage, usage_sources,
     usage_snapshot, gauge_app and gauge_app/app (compiled
     production paths; S1-S4/S6 fixtures live in those suites).
  3. Quint: check, directed *_run witnesses (rust backend, ITF),
     randomized `safe` simulation through the replay runner.
  4. Replay driver (production decide procs) over directed traces,
     a tampered-trace negative control, and the differential table
     vs an independent Python oracle.
  5. Bounded TLC over bounded.qnt (clean baseline + depth-0
     counterexample for the exact safe mutant).
  6. Executable exits: syntax 2, duplicate-lock 3 (0644 lock file,
     N1), standalone --clear-cache preserving preferences.
  7. SIGKILL crash barriers (S5) on real save/install/clear paths.
  8. Fixed-corpus cold/warm benchmarks (S7) in fresh processes.
  9. Six production mutation controls (S8) on an isolated copy:
     pristine pass, uniquely anchored mutant named failure,
     restored pass; the real tree is hash-checked before/after.
 10. Dependency closures (storage has no GUI/app imports; app
     links storage) and the UI-boundary scan.
"""

from __future__ import annotations

import calendar
import hashlib
import json
import os
import random
import re
import resource
import secrets
import shutil
import statistics
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path.cwd().resolve()
PKG = Path("odin/usage_storage")
COLLECTION = "-collection:gekko=vendor/gekko"
ATTRS = "-custom-attribute:raven_checked,raven_wrap"
STRICT = ["-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_THREADS=1"]
FAILURES: list[str] = []


def run_stage(logs: Path, name: str, argv: list[str], cwd: Path | None = None,
              env: dict | None = None, expect_code: int = 0) -> tuple[bool, str]:
    log = logs / f"{name}.log"
    start = time.time()
    e = dict(os.environ)
    e["MISE_JOBS"] = "1"
    if env:
        e.update(env)
    with open(log, "wb") as fh:
        proc = subprocess.Popen(argv, cwd=str(cwd or ROOT), stdout=fh,
                                stderr=subprocess.STDOUT, env=e)
        rc = proc.wait()
    elapsed = round(time.time() - start, 1)
    ok = rc == expect_code
    print(f"{'PASS' if ok else 'FAIL'} {name} exit={rc} ({elapsed}s) log={log}", flush=True)
    text = log.read_text(encoding="utf-8", errors="replace")
    if not ok:
        FAILURES.append(name)
        print(text[-2000:], flush=True)
    return ok, text


def run_capture(name: str, argv: list[str], timeout: int = 120) -> tuple[int, str, float]:
    start = time.perf_counter()
    proc = subprocess.run(argv, cwd=str(ROOT), capture_output=True, text=True, timeout=timeout)
    elapsed = time.perf_counter() - start
    combined = (proc.stdout or "") + (proc.stderr or "")
    return proc.returncode, combined, elapsed


def parse_table(text: str) -> dict[str, str]:
    out = {}
    for line in text.splitlines():
        line = line.strip()
        if "=" in line and not line.startswith(("replay", "==")):
            k, v = line.split("=", 1)
            out[k] = v
    return out


# --- independent Python oracle for the decide table ---------------------------
# A from-the-design port of decide_prefs_save / decide_index_install.

U64MAX = 2**64 - 1


def oracle_save(exp_present, exp_serial, digest_match, cur_present, cur_serial, frozen):
    if frozen:
        return "Frozen", cur_serial
    if exp_present:
        conflict = (not cur_present) or exp_serial != cur_serial or not digest_match
    else:
        conflict = cur_present
    if conflict:
        return "Conflict", cur_serial
    if cur_present and cur_serial >= U64MAX:
        return "Exhausted", cur_serial
    return "Replace", cur_serial + 1


def oracle_install(st_t, st_e, lv_t, lv_e, canceled, stopping, base_present, base_serial, cur_present, cur_serial, frozen):
    if frozen or canceled or stopping:
        return False
    if st_t == 0 or st_t != lv_t:
        return False
    if st_e == 0 or st_e != lv_e:
        return False
    if base_present != cur_present:
        return False
    if base_present and base_serial != cur_serial:
        return False
    return True


def oracle_table() -> dict[str, str]:
    out = {}
    save_cases = {
        "s0": (False, 0, False, False, 0, False),
        "s1": (True, 1, True, True, 1, False),
        "s2": (True, 1, True, True, 2, False),
        "s3": (False, 0, False, True, 0, False),
        "s4": (True, 1, False, True, 1, False),
        "s5": (True, 1, True, True, 1, True),
        "s6": (True, U64MAX, True, True, U64MAX, False),
        "s7": (False, 0, False, False, 0, True),
    }
    for cid, args in save_cases.items():
        name, after = oracle_save(*args)
        out[f"save.{cid}"] = f"{name}/{after}"
    install_cases = {
        "i0": (7, 3, 7, 3, False, False, False, 0, False, 0, False),
        "i1": (7, 3, 7, 4, False, False, False, 0, False, 0, False),
        "i2": (7, 3, 8, 3, False, False, False, 0, False, 0, False),
        "i3": (7, 3, 7, 3, True, False, False, 0, False, 0, False),
        "i4": (7, 3, 7, 3, False, False, True, 1, True, 2, False),
        "i5": (7, 3, 7, 3, False, False, True, 2, True, 2, False),
        "i6": (7, 3, 7, 3, False, False, False, 0, False, 0, True),
    }
    for cid, args in install_cases.items():
        out[f"install.{cid}"] = "true" if oracle_install(*args) else "false"
    return out


def raven_bin() -> str:
    for cand in (ROOT / ".raven" / "raven", ROOT / "bin" / "raven"):
        if cand.exists():
            return str(cand)
    raise SystemExit("raven binary missing: build with `mise run build:port-raven`")


def test_stage(logs: Path, name: str, odin: str, pkg: str, mode: str, floor: int, extra: list[str] | None = None) -> bool:
    argv = [odin, "test", pkg, *STRICT, f"-o:{mode}", *(extra or [])]
    ok, text = run_stage(logs, name, argv)
    m = re.search(r"Finished (\d+) tests", text)
    n = int(m.group(1)) if m else 0
    if ok and n < floor:
        print(f"FAIL {name}: only {n} tests (floor {floor})", flush=True)
        FAILURES.append(f"{name}-floor")
        return False
    print(f"  {name}: {n} tests (floor {floor})", flush=True)
    return ok


def verify_tlc(run_dir: Path, raven: str) -> bool:
    original = (PKG / "model.qnt").read_text(encoding="utf-8")
    wrapper = (PKG / "bounded.qnt").read_bytes()
    bound = "pure val MAXV = 18446744073709551615"
    needle = "st.prefs_serial >= 0"
    recording = "pure val recordTrace = true"
    if any(original.count(site) != 1 for site in (bound, needle, recording)):
        FAILURES.append("quint-tlc-target")
        return False
    source = original.replace(bound, "pure val MAXV = 8", 1)
    source = source.replace(recording, "pure val recordTrace = false", 1)

    def stage(name, text, code):
        work = run_dir / name
        work.mkdir()
        (work / "model.qnt").write_text(text, encoding="utf-8")
        (work / "bounded.qnt").write_bytes(wrapper)
        return run_stage(run_dir / "logs", name,
                         [raven, "quint", "verify", "bounded.qnt", "--backend", "tlc",
                          "--init", "boundedInit", "--step", "boundedStep",
                          "--invariant", "boundedSafe"],
                         cwd=work, env=dict.fromkeys(("TMPDIR", "TMP", "TEMP"), str(work)),
                         expect_code=code)

    clean, baseline = stage("quint-tlc", source, 0)
    if not clean or "[ok] No violation found" not in baseline or "[violation]" in baseline:
        FAILURES.append("quint-tlc-baseline")
        return False
    mutant = source.replace(needle, "st.prefs_serial < 0", 1)
    failed, output = stage("quint-tlc-bad", mutant, 1)
    if not (failed and "[violation]" in output and "error: found a counterexample" in output):
        FAILURES.append("quint-tlc-bad-witness")
        return False
    # A violation introduced after init must survive the observation projection.
    acquire = "else { ...s, locked: true, eff_ok: true }"
    if source.count(acquire) != 1:
        FAILURES.append("quint-tlc-effect-target")
        return False
    broken = source.replace(acquire, 'else { ...s, locked: true, eff_ok: true, eff_error: "InvalidEffect" }')
    failed, output = stage("quint-tlc-effect", broken, 1)
    if not (failed and "[violation]" in output and "error: found a counterexample" in output
            and "InvalidEffect" in output and "Acquire" in output):
        FAILURES.append("quint-tlc-effect-witness")
        return False
    return True


# --- S5 crash barriers ---------------------------------------------------------

def crash_scenarios(run_dir: Path, logs: Path, odin: str) -> bool:
    harness = run_dir / "crash-harness"
    ok, _ = run_stage(logs, "build-crash-harness",
                      [odin, "build", str(PKG / "crash_harness"), f"-out:{harness}"])
    if not ok or not harness.exists():
        return False
    all_ok = True

    def fresh_state(tag: str) -> Path:
        d = run_dir / f"crash-{tag}"
        d.mkdir(parents=True, exist_ok=True)
        os.chmod(d, 0o700)
        rc, out, _ = run_capture(tag, [str(harness), "prepare", str(d)])
        if rc != 0 or "PREPARED" not in out:
            print(f"FAIL crash-prepare {tag}: rc={rc} {out[-500:]}", flush=True)
            FAILURES.append(f"crash-prepare-{tag}")
        return d

    def expect_kill(tag: str, argv: list[str], point: int) -> None:
        nonlocal all_ok
        rc, out, _ = run_capture(tag, argv)
        good = rc == -9 and f"BARRIER point={point}" in out
        (logs / f"{tag}.log").write_text(out)
        print(f"{'PASS' if good else 'FAIL'} {tag} exit={rc} barrier={point}", flush=True)
        if not good:
            all_ok = False
            FAILURES.append(tag)
            print(out[-1000:], flush=True)

    def verify(tag: str, argv: list[str], needle: str) -> None:
        nonlocal all_ok
        rc, out, _ = run_capture(tag, argv)
        good = rc == 0 and needle in out
        (logs / f"{tag}.log").write_text(out)
        print(f"{'PASS' if good else 'FAIL'} {tag} rc={rc} expect={needle!r}", flush=True)
        if not good:
            all_ok = False
            FAILURES.append(tag)
            print(out[-1000:], flush=True)

    for point in (1, 2, 3):
        d = fresh_state(f"save-p{point}")
        expect_kill(f"crash-save-p{point}", [str(harness), "save", str(d), str(point), "200"], point)
        exp = (1, 100) if point == 1 else (2, 200)
        verify(f"crash-save-p{point}-verify",
               [str(harness), "verify_prefs", str(d), str(exp[0]), str(exp[1])],
               f"prefs_serial={exp[0]} budget={exp[1]}")
        staged = [p.name for p in d.iterdir() if p.name.startswith(".gauge-stage-")]
        if staged:
            print(f"FAIL crash-save-p{point}-orphans left={staged}", flush=True)
            FAILURES.append(f"crash-save-p{point}-orphans")
            all_ok = False
    for point in (1, 2, 3):
        d = fresh_state(f"install-p{point}")
        expect_kill(f"crash-install-p{point}", [str(harness), "install", str(d), str(point), "GEN2"], point)
        exp = "GEN1" if point == 1 else "GEN2"
        verify(f"crash-install-p{point}-verify",
               [str(harness), "verify_index", str(d), exp], f"index={exp}")
    for point in (1, 2, 3):
        d = fresh_state(f"clear-p{point}")
        expect_kill(f"crash-clear-p{point}", [str(harness), "clear", str(d), str(point)], point)
        exp = "GEN1" if point == 1 else "ABSENT"
        verify(f"crash-clear-p{point}-verify",
               [str(harness), "verify_index", str(d), exp], f"index={exp}")
        verify(f"crash-clear-p{point}-prefs",
               [str(harness), "verify_prefs", str(d), "1", "100"],
               "prefs_serial=1 budget=100")
    return all_ok


# --- S7 benchmarks --------------------------------------------------------------

BENCH_EPOCH = calendar.timegm((2024, 6, 15, 12, 0, 0, 0, 0, 0))


def bench_ts(secs: int) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(secs))


def gen_corpus(root: Path, n_events: int) -> tuple[Path, list[Path]]:
    rng = random.Random(12345)
    root.mkdir(parents=True, exist_ok=True)
    per_agent = (n_events + 2) // 3
    specs: list[tuple[str, Path, str]] = []
    files: dict[str, list[str]] = {}
    counters = {"claude": 0, "codex": 0, "agy": 0}
    codex_totals: dict[str, tuple[int, int, int, int]] = {}
    for ai, agent in enumerate(("claude", "codex", "agy")):
        for fi in range(4):
            path = root / f"{agent}-{fi}.jsonl"
            conv = f"conv-{ai}-{fi}" if agent == "agy" else ""
            specs.append((agent, path, conv))
            files[str(path)] = []
            if agent == "codex":
                sess = f"sess-{fi}"
                files[str(path)].append(
                    '{"timestamp":"%s","type":"session_meta","payload":{"id":"%s","cwd":"/work/d%d"}}'
                    % (bench_ts(BENCH_EPOCH - 86400), sess, fi % 8))
                files[str(path)].append(
                    '{"timestamp":"%s","type":"turn_context","payload":{"model":"gpt-5","effort":"high"}}'
                    % bench_ts(BENCH_EPOCH - 86400))
                codex_totals[str(path)] = (0, 0, 0, 0)
    for i in range(n_events):
        # round-robin by global index for balance
        agent = ("claude", "codex", "agy")[i % 3]
        fi = (i // 3) % 4
        path = root / f"{agent}-{fi}.jsonl"
        counters[agent] += 1
        ts = BENCH_EPOCH - rng.randrange(0, 29 * 86400) - rng.randrange(0, 3600)
        directory = f"/work/d{(i // 12) % 8}"
        inp = rng.randrange(1, 1000)
        outp = rng.randrange(1, 500)
        if agent == "claude":
            files[str(path)].append(
                '{"type":"assistant","timestamp":"%s","sessionId":"cs%d","requestId":"cr-%d","cwd":"%s",'
                '"message":{"role":"assistant","id":"cm-%d","model":"claude-sonnet-4",'
                '"usage":{"input_tokens":%d,"output_tokens":%d}}}' % (bench_ts(ts), fi, i, directory, i, inp, outp))
        elif agent == "codex":
            pi, po, pr, pt = codex_totals[str(path)]
            ni, no, nr = pi + inp, po + outp, pr + inp // 3
            nt = ni + no
            codex_totals[str(path)] = (ni, no, nr, nt)
            files[str(path)].append(
                '{"timestamp":"%s","type":"event_msg","payload":{"type":"token_count","info":{'
                '"last_token_usage":{"input_tokens":%d,"cached_input_tokens":%d,"output_tokens":%d,"reasoning_output_tokens":1},'
                '"total_token_usage":{"input_tokens":%d,"cached_input_tokens":%d,"output_tokens":%d,"reasoning_output_tokens":1,"total_tokens":%d}}}}'
                % (bench_ts(ts), inp, inp // 3, outp, ni, nr, no, nt))
        else:
            files[str(path)].append(
                '{"step_index":%d,"source":"MODEL","created_at":"%s","model":"gemini-4-neon",'
                '"input_tokens":%d,"output_tokens":%d}' % (i, bench_ts(ts), inp, outp))
    manifest = root / "manifest.tsv"
    lines: list[str] = []
    corpus_files: list[Path] = []
    for agent, path, conv in specs:
        path.write_text("\n".join(files[str(path)]) + "\n", encoding="utf-8")
        corpus_files.append(path)
        lines.append(f"{agent}\t{path}\t{conv}")
    manifest.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return manifest, corpus_files


def bench_one(bench_bin: Path, state: Path, manifest: Path) -> tuple[bool, dict, float]:
    before = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    rc, out, elapsed = run_capture("bench", [str(bench_bin), str(state), str(BENCH_EPOCH), str(manifest)], timeout=300)
    after = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    parsed: dict = {}
    for line in out.splitlines():
        if line.startswith("BENCH "):
            for kv in line[6:].split():
                if "=" in kv:
                    k, v = kv.split("=", 1)
                    parsed[k] = v
    parsed["_rc"] = rc
    parsed["_peak_rss_kb_after"] = after
    parsed["_peak_rss_kb_before"] = before
    return rc == 0 and parsed.get("outcome") == "Ok", parsed, elapsed


def benchmarks(run_dir: Path, logs: Path, odin: str) -> bool:
    bench_bin = run_dir / "bench-harness"
    ok, _ = run_stage(logs, "build-bench-harness",
                      [odin, "build", str(PKG / "bench"), f"-out:{bench_bin}"])
    if not ok or not bench_bin.exists():
        return False
    report: dict = {"seed": 12345, "sizes": {}, "now": BENCH_EPOCH,
                    "rust_note": "ru_maxrss is the peak over children so far (Linux KB / macOS bytes reported raw)"}
    all_ok = True
    for size in (1024, 10240, 50000):
        corpus = run_dir / f"corpus-{size}"
        manifest, corpus_files = gen_corpus(corpus, size)
        hashes = {str(p.relative_to(corpus)): hashlib.sha256(p.read_bytes()).hexdigest() for p in corpus_files}
        total_bytes = sum(p.stat().st_size for p in corpus_files)
        state = run_dir / f"bench-state-{size}"
        state.mkdir(parents=True, exist_ok=True)
        os.chmod(state, 0o700)
        cold_samples: list[float] = []
        warm_samples: list[float] = []
        checksums: list[str] = []
        warm_decoders_ok = True
        for rep in range(7):
            sessions = state / "sessions.bin"
            if sessions.exists():
                sessions.unlink()
            ok_c, pc, tc = bench_one(bench_bin, state, manifest)
            ok_w, pw, tw = bench_one(bench_bin, state, manifest)
            if not (ok_c and ok_w):
                print(f"FAIL bench-{size} rep{rep}: cold={pc} warm={pw}", flush=True)
                all_ok = False
                break
            if pc.get("input") != pw.get("input") or pc.get("tokens") != pw.get("tokens"):
                print(f"FAIL bench-{size} rep{rep}: cold/warm mismatch cold={pc} warm={pw}", flush=True)
                all_ok = False
            if pw.get("decoders") != "0":
                warm_decoders_ok = False
            cold_samples.append(round(tc, 4))
            warm_samples.append(round(tw, 4))
            checksums.append(f"{pc.get('input')}/{pc.get('tokens')}")
        def stats(xs: list[float]) -> dict:
            if not xs:
                return {"median": None, "p95": None, "samples": []}
            ys = sorted(xs)
            p95 = ys[max(0, int(0.95 * len(ys) + 0.999) - 1)] if len(ys) > 1 else ys[0]
            return {"median": statistics.median(xs), "p95": p95, "samples": xs}
        report["sizes"][str(size)] = {
            "corpus_bytes": total_bytes, "file_sha256": hashes,
            "cold": stats(cold_samples), "warm": stats(warm_samples),
            "checksums": checksums, "warm_zero_decoders": warm_decoders_ok,
            "peak_rss_kb_after": resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss,
        }
        print(f"{'PASS' if all_ok and warm_decoders_ok else 'FAIL'} bench-{size} "
              f"cold_med={report['sizes'][str(size)]['cold']['median']} "
              f"warm_med={report['sizes'][str(size)]['warm']['median']} "
              f"warm_zero_decoders={warm_decoders_ok}", flush=True)
        if not warm_decoders_ok:
            all_ok = False
            FAILURES.append(f"bench-{size}-warm-decoders")
    (run_dir / "bench-report.json").write_text(json.dumps(report, indent=1, sort_keys=True), encoding="utf-8")
    return all_ok


# --- S8 mutation controls ---------------------------------------------------------

MUTANTS = [
    # (id, relative file, anchor, replacement, test package, expected failing test)
    ("mut-stale-epoch", "odin/usage_storage/decide.odin",
     "if stage_epoch == 0 || stage_epoch != live_epoch { return false }",
     "if stage_epoch == 0 { return false }",
     "odin/usage_storage", "test_decide_tables"),
    ("mut-newer-overwrite", "odin/usage_storage/decide.odin",
     "if !current.present || current.serial != expected.serial || current.digest != expected.digest {",
     "if false {",
     "odin/usage_storage", "test_decide_tables"),
    ("mut-prefix-bypass", "odin/usage_sources/indexed.odin",
     "prefix_ok = prefix_digest == sec.prefix_sha",
     "prefix_ok = true",
     "odin/usage_sources", "indexed_prefix_tamper_and_since_shift"),
    ("mut-warm-reparse", "odin/usage_sources/indexed.odin",
     "use_index := sec != nil && prefix_ok && section_key_matches(sec, r, key)",
     "use_index := false",
     "odin/usage_sources", "indexed_cold_warm_append_parity"),
    ("mut-pricing-key", "odin/usage_snapshot/fingerprint.odin",
     "fp_u64(&c, book.revision)",
     "",
     "odin/usage_snapshot", "test_rate_book_fingerprint_covers_revision_entries_fallback_agy"),
    ("mut-clear-prefs", "odin/usage_storage/storage.odin",
     "\tclear_guard: bool = true\n\t_ = clear_guard\n\tif e := check_destination(s, INDEX_NAME); e != .None { return .None, e }\n\tprefs_guard_ok := clear_guard\n\t_ = prefs_guard_ok\n",
     "\t{ prefs_now, _ := join_path(s.state_dir, PREFS_NAME, s.allocator); _ = os.remove(prefs_now); delete(prefs_now, s.allocator) }\n\tif e := check_destination(s, INDEX_NAME); e != .None { return .None, e }\n",
     "odin/usage_storage", "test_store_prefs_index_clear_lifecycle"),
]


def mutation_controls(run_dir: Path, logs: Path, odin: str) -> bool:
    watched = [ROOT / rel for _, rel, _, _, _, _ in MUTANTS]
    before = {p: hashlib.sha256(p.read_bytes()).hexdigest() for p in watched}
    mut_root = run_dir / "mutroot"
    shutil.copytree(ROOT / "odin", mut_root / "odin")
    all_ok = True

    def run_pkg_tests(tag: str, pkg: str, expect_code: int) -> tuple[bool, str]:
        return run_stage(logs, tag, [odin, "test", pkg, *STRICT, "-o:none"], cwd=mut_root, expect_code=expect_code)

    for mid, rel, anchor, repl, pkg, expect_test in MUTANTS:
        pristine, plog = run_pkg_tests(f"{mid}-pristine", pkg, 0)
        target = mut_root / rel
        text = target.read_text(encoding="utf-8")
        if not pristine or "All tests were successful." not in plog:
            print(f"FAIL {mid}: pristine witness missing", flush=True)
            FAILURES.append(f"{mid}-pristine")
            all_ok = False
            continue
        if text.count(anchor) != 1:
            print(f"FAIL {mid}: anchor not unique in {rel} (count={text.count(anchor)})", flush=True)
            FAILURES.append(f"{mid}-anchor")
            all_ok = False
            continue
        target.write_text(text.replace(anchor, repl, 1), encoding="utf-8")
        killed, klog = run_pkg_tests(f"{mid}-killed", pkg, 1)
        named = expect_test in klog
        if not killed or not named:
            print(f"FAIL {mid}: mutant survived or unnamed (named={named})", flush=True)
            FAILURES.append(f"{mid}-survived")
            all_ok = False
        else:
            print(f"PASS {mid} mutant killed by {expect_test}", flush=True)
        # restore this file from the real tree for the next control
        target.write_bytes((ROOT / rel).read_bytes())
    # restored pass over all three touched packages
    restored_ok = True
    for pkg, tag in (("odin/usage_storage", "ctl-restored-storage"),
                     ("odin/usage_sources", "ctl-restored-sources"),
                     ("odin/usage_snapshot", "ctl-restored-snapshot")):
        ok_r, rlog = run_pkg_tests(tag, pkg, 0)
        restored_ok = restored_ok and ok_r and "All tests were successful." in rlog
    if not restored_ok:
        FAILURES.append("ctl-restored-pass")
        all_ok = False
    for p, h in before.items():
        if hashlib.sha256(p.read_bytes()).hexdigest() != h:
            print(f"FAIL ctl-restored: real {p.relative_to(ROOT)} changed during controls", flush=True)
            FAILURES.append("ctl-restored")
            all_ok = False
            break
    else:
        print("PASS ctl-restored real tree untouched by controls", flush=True)
    return all_ok


def main() -> int:
    run_dir = ROOT / ".raven" / f"gauge-usage-storage-check.{secrets.token_hex(8)}"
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

    # 1. Lean proofs.
    ok &= run_stage(logs, "lean-prove", [raven, "lean", "prove", str(PKG / "proofs" / "Verified.lean")])[0]

    # 2. Odin tests in both modes (S1-S4/S6 fixtures in-suite).
    for mode_name, mode in (("none", "none"), ("speed", "speed")):
        ok &= test_stage(logs, f"test-storage-{mode_name}", odin, "odin/usage_storage", mode, 8)
        ok &= test_stage(logs, f"test-sources-{mode_name}", odin, "odin/usage_sources", mode, 30)
        ok &= test_stage(logs, f"test-snapshot-{mode_name}", odin, "odin/usage_snapshot", mode, 30)
        ok &= test_stage(logs, f"test-gauge-{mode_name}", odin, "odin/gauge_app", mode, 30)
        ok &= test_stage(logs, f"test-app-{mode_name}", odin, "odin/gauge_app/app", mode, 10,
                         extra=[COLLECTION, ATTRS])

    # 3. Quint check + directed rust runs with ITF traces.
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

    # 3b. Randomized safe simulation replayed through production
    # decisions by the raven runner (1,000 traces, seed 12345).
    ok &= run_stage(logs, "quint-safe-1000",
                    [raven, "quint", "test", model, "safe", "1000", "60", "12345"],
                    env={"RAVEN_RUNNER": str(PKG / "replay")})[0]

    # 3c. Bounded TLC baseline + counterexample.
    ok &= verify_tlc(run_dir, raven)

    # 4. Replay driver: directed, ITF traces, tampered control, table.
    replay_bin = run_dir / "replay-bin"
    ok &= run_stage(logs, "build-replay", [odin, "build", str(PKG / "replay"), f"-out:{replay_bin}"])[0]
    if replay_bin.exists():
        ok &= run_stage(logs, "replay-directed", [str(replay_bin)])[0]
        if directed_files:
            clean, _ = run_stage(logs, "replay-traces", [str(replay_bin), *[str(f) for f in directed_files]])
            ok &= clean
            if clean:
                doc = json.loads(directed_files[0].read_text(encoding="utf-8"))
                tampered = run_dir / "tampered.itf.json"
                state = doc["states"][1]["st"]
                v = state["prefs_serial"]
                state["prefs_serial"] = {"#bigint": str(int(v["#bigint"]) + 7)} if isinstance(v, dict) else v + 7
                tampered.write_text(json.dumps(doc), encoding="utf-8")
                rejected, reason = run_stage(logs, "replay-tampered", [str(replay_bin), str(tampered)],
                                             expect_code=1)
                if not rejected or f"replay-trace: FAIL {tampered} state 1: prefs_serial" not in reason.splitlines():
                    FAILURES.append("replay-tampered-witness")
                    ok = False
        else:
            FAILURES.append("replay-missing-traces")
            ok = False
        want = oracle_table()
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

    # 5. Executable exits + standalone clear-cache (S1/S3 executable part).
    app_bin = run_dir / "gauge-app"
    ok &= run_stage(logs, "build-app-none", [odin, "build", "odin/gauge_app/app", COLLECTION, ATTRS, "-o:none", f"-out:{app_bin}"])[0]
    ok &= run_stage(logs, "build-app-speed", [odin, "build", "odin/gauge_app/app", COLLECTION, ATTRS, "-o:speed", f"-out:{run_dir / 'gauge-app-speed'}"])[0]
    if app_bin.exists():
        ok &= run_stage(logs, "cli-syntax-exit2", [str(app_bin), "--bogus"], expect_code=2)[0]
        import fcntl
        lock_dir = run_dir / "lock-state"
        lock_dir.mkdir()
        os.chmod(lock_dir, 0o700)
        lock_path = lock_dir / "gauge.lock"
        lock_path.touch()  # 0644 under umask: N1 busy-before-mode gate
        (lock_dir / "a.jsonl").touch()
        lock_fd = os.open(lock_path, os.O_RDWR)
        # POSIX fcntl lock (lockf), matching the app's F_SETLK: BSD
        # flock(2) locks are independent and would not contend.
        fcntl.lockf(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            ok &= run_stage(logs, "duplicate-lock-exit3",
                            [str(app_bin), "--state-dir", str(lock_dir),
                             "--claude", str(lock_dir / "a.jsonl")],
                            expect_code=3)[0]
        finally:
            os.close(lock_fd)
        lock_fd2 = os.open(lock_path, os.O_RDWR)
        try:
            fcntl.lockf(lock_fd2, fcntl.LOCK_EX | fcntl.LOCK_NB)
            print("PASS duplicate-lock-reacquire lock free after exit", flush=True)
        finally:
            os.close(lock_fd2)
        # Standalone clear-cache on a seeded state (via crash harness
        # build from crash gate below would be too late; seed through
        # the app binary's own first-launch is GUI-bound, so use the
        # harness binary built in the crash stage by building here).
        harness = run_dir / "crash-harness"
        if not harness.exists():
            run_stage(logs, "build-crash-harness-x", [odin, "build", str(PKG / "crash_harness"), f"-out:{harness}"])
        if harness.exists():
            seeded = run_dir / "clear-seed"
            seeded.mkdir()
            os.chmod(seeded, 0o700)
            rc, out, _ = run_capture("seed", [str(harness), "prepare", str(seeded)])
            prefs_before = (seeded / "preferences.bin").read_bytes()
            ok &= run_stage(logs, "clear-cache-exit0",
                            [str(app_bin), "--state-dir", str(seeded), "--clear-cache"], expect_code=0)[0]
            prefs_after = (seeded / "preferences.bin").read_bytes() if (seeded / "preferences.bin").exists() else b""
            index_gone = not (seeded / "sessions.bin").exists()
            good = rc == 0 and prefs_before == prefs_after and index_gone
            print(f"{'PASS' if good else 'FAIL'} clear-cache-preserves-prefs rc={rc}", flush=True)
            if not good:
                FAILURES.append("clear-cache-preserves-prefs")
                ok = False

    # 6. Dependency closures + UI boundary.
    deps_py = ROOT / ".agents/skills/odin-package-design/scripts/deps.py"
    ok &= run_stage(logs, "deps-storage",
                    [sys.executable, "-B", str(deps_py), str(PKG),
                     "--forbid", "odin/gauge_app",
                     "--forbid", "odin/resident_app",
                     "--forbid", "vendor/gekko"])[0]
    ok &= run_stage(logs, "deps-app",
                    [sys.executable, "-B", str(deps_py), "odin/gauge_app/app",
                     "--collection", "gekko=vendor/gekko",
                     "--attribute", "raven_checked", "--attribute", "raven_wrap",
                     "--require", "odin/usage_storage",
                     "--forbid", "odin/usage_storage/replay",
                     "--forbid", "odin/usage_storage/crash_harness",
                     "--forbid", "odin/usage_storage/bench",
                     "--forbid", "quint-odin", "--forbid", "vendor/raven/quint-odin"])[0]
    ok &= run_stage(logs, "ui-boundary", [sys.executable, "-B", "tests/ui_boundary.py"])[0]

    # 7. S5 crash barriers, 8. S7 benchmarks, 9. S8 mutation controls.
    ok &= crash_scenarios(run_dir, logs, odin)
    ok &= benchmarks(run_dir, logs, odin)
    ok &= mutation_controls(run_dir, logs, odin)

    manifest = {"failures": FAILURES, "run_dir": str(run_dir)}
    (run_dir / "manifest.json").write_text(json.dumps(manifest, indent=1), encoding="utf-8")
    print(f"VERDICT {'PASS' if ok else 'FAIL'}; failures={FAILURES or 'none'}; run_dir={run_dir}", flush=True)
    print(str(run_dir), flush=True)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())


