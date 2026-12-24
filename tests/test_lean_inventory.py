"""W3-LEAN-INVENTORY-ADMIT: every tracked *.lean file is gated by `mise run test`.

Checks, from the repository root:
  1. `git ls-files '*.lean'` is covered 100%: each file is either a proof proved by a
     gate reachable from `[tasks.test]` (task `depends` plus `mise run <task>` steps) or a
     driver/tooling file whose parent gate is reachable and references it.
  2. No tracked file (except the audit driver lean-odin/Audit.lean) contains a proof
     placeholder (`sorry`, tactic-position `admit`) or a custom `axiom` declaration.
     The scan is syntax-aware: comments and string literals are removed first, and
     `admit` is a placeholder only in tactic position, so the valid identifier
     `admit` / `GaugeMenu.admit` of odin/gauge_app/Menu.lean passes unedited.
     The gates themselves additionally run the real axiom audit (lean-odin/Audit.lean
     through `.raven/raven lean prove`).
  3. Built-in controls: positive Menu.lean and four negative controls.
"""
import re
import subprocess
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
AUDIT_DRIVER = "lean-odin/Audit.lean"
MIGRATION_VERIFY = "scripts/migration/verify.py"

# lean file -> (gate, kind). gate is a script path that must be reachable from
# `test` (named in a reachable task, or run by verify.py for the migration packages)
# and must reference the lean file by path or basename. kind is "proof" or "driver".
G = "mise:"  # gate is the text of a reachable mise task
GATES = {
    "proofs/Verified.lean": (G + "<raven-verify>", "proof"),
    "tests/usage_boundaries/Arithmetic.lean": (G + "verify:usage-scalar", "proof"),
    "odin/usage_windows/proofs/KernelCorrespondence.lean": (G + "verify:usage-scalar", "proof"),
    "odin/usage_windows/proofs/UsageWindowsProofs.lean": (G + "verify:usage-scalar", "proof"),
    "odin/gauge_app/proofs/Quota.lean": (G + "verify:codex-quota", "proof"),
    "odin/gauge_app/onboarding/proofs/Commit.lean": (G + "verify:onboarding", "proof"),
    "odin/dashboard_scene/panel_order/Order.lean": (G + "verify:dashboard-panels", "proof"),
    "odin/dashboard_scene/chart_pan/Chart.lean": (G + "verify:chart-pan", "proof"),
    "odin/gauge_app/Usage.lean": (G + "verify:menu-usage", "proof"),
    "odin/gauge_app/Menu.lean": (G + "verify:settings-clarity", "proof"),
    "odin/gauge_app/Prefs.lean": (G + "verify:settings-persistence", "proof"),
    "tests/login/Login.lean": ("tests/login/verify.py", "proof"),
    "odin/resident_app/proofs/SettingsGesture.lean": ("tests/settings_gesture.py", "proof"),
    "odin/resident_app/proofs/SettingsGeometry.lean": ("odin/resident_app/check.py", "proof"),
    "odin/resident_app/proofs/Verified.lean": ("odin/resident_app/check.py", "proof"),
    "odin/resident_app/proofs/Eval.lean": ("odin/resident_app/check.py", "driver"),
    "odin/dashboard_scene/proofs/Verified.lean": ("odin/dashboard_scene/check.py", "proof"),
    "odin/dashboard_scene/proofs/Compact.lean": ("odin/dashboard_scene/check.py", "proof"),
    "odin/dashboard_paint/proofs/Verified.lean": ("odin/dashboard_paint/check.py", "proof"),
    "odin/tray_model/proofs/TrayModel.lean": ("odin/tray_model/check.py", "proof"),
    "odin/tray_model/proofs/OracleDriver.lean": ("odin/tray_model/check.py", "driver"),
    "odin/tray_host/proofs/TrayHost.lean": ("odin/tray_host/check.py", "proof"),
    "odin/tray_host/proofs/Eval.lean": ("odin/tray_host/check.py", "driver"),
    "odin/usage_sources/proofs/Verified.lean": (MIGRATION_VERIFY + ":usage_sources", "proof"),
    "odin/usage_snapshot/proofs/Verified.lean": (MIGRATION_VERIFY + ":usage_snapshot", "proof"),
    "odin/gauge_app/proofs/Verified.lean": (MIGRATION_VERIFY + ":gauge_app", "proof"),
    "odin/dashboard_surface/proofs/Verified.lean": (MIGRATION_VERIFY + ":dashboard_surface", "proof"),
    "odin/gauge_app/proofs/PackedIdentity.lean": ("odin/gauge_app/check.py", "proof"),
    "odin/gauge_app/proofs/QueryRelease.lean": ("odin/gauge_app/check.py", "proof"),
    "odin/gauge_app/proofs/FilterPrefs.lean": ("odin/gauge_app/check.py", "proof"),
    "odin/gauge_app/proofs/FoldPlan.lean": ("odin/gauge_app/check.py", "proof"),
    AUDIT_DRIVER: ("lean-odin/audit_axioms.py", "driver"),
}
# Scripts that the migration verify.py runs for a package (see its `commands`).
MIGRATION_RUNS = {"usage_sources", "usage_snapshot", "gauge_app", "dashboard_surface"}


def tracked_lean(root=ROOT):
    out = subprocess.run(["git", "ls-files", "*.lean"], cwd=root, check=True,
                         capture_output=True, text=True).stdout
    return sorted(line for line in out.splitlines() if line)


def reachable_tasks(tasks, start="test"):
    """Tasks reachable through `depends` and `mise run <task>` steps."""
    seen, todo = set(), [start]
    while todo:
        name = todo.pop()
        if name in seen or name not in tasks:
            continue
        seen.add(name)
        spec = tasks[name]
        todo.extend(spec.get("depends", []))
        for cmd in run_commands(spec):
            todo.extend(re.findall(r"mise run ([\w:.-]+)", cmd))
    return seen


def run_commands(spec):
    run = spec.get("run", [])
    return [run] if isinstance(run, str) else list(run)


def reachable_scripts(tasks, names):
    """Repository scripts named by reachable task text, plus verify.py's check.py."""
    scripts = set()
    for name in names:
        text = "\n".join(run_commands(tasks[name]))
        for rel in re.findall(r"[\w./-]+\.py", text):
            if (ROOT / rel).is_file():
                scripts.add(rel)
        for pkg in re.findall(re.escape(MIGRATION_VERIFY) + r"\s+(\w+)", text):
            scripts.add(f"{MIGRATION_VERIFY}:{pkg}")
            scripts.add(f"odin/{pkg}/check.py")
    # lean-odin/audit_axioms.py runs under every `raven lean prove`.
    if any("raven lean prove" in "\n".join(run_commands(tasks[n])) or "raven verify" in "\n".join(run_commands(tasks[n]))
           for n in names) or scripts:
        scripts.add("lean-odin/audit_axioms.py")
    return scripts


def gate_text(gate, tasks, names, scripts):
    """Return the text of a reachable gate or None when it is not reachable from test."""
    if gate == G + "<raven-verify>":
        texts = [t for n in names for t in run_commands(tasks[n]) if ".raven/raven verify" in t]
        return "proofs/Verified.lean\n" + "\n".join(texts) if texts else None
    if gate.startswith(G):
        task = gate[len(G):]
        return "\n".join(run_commands(tasks[task])) if task in names else None
    if gate.startswith(MIGRATION_VERIFY + ":"):
        if gate not in scripts:
            return None
        # verify.py audits <package>/proofs/Verified.lean for every package it accepts.
        src = (ROOT / MIGRATION_VERIFY).read_text(encoding="utf-8")
        ok = 'path + "/proofs/Verified.lean"' in src and gate.split(":")[1] in MIGRATION_RUNS
        return "Verified.lean" if ok else None
    if gate not in scripts:
        return None
    return (ROOT / gate).read_text(encoding="utf-8")


def coverage(files, tasks, gates=GATES):
    """Return (problems, covered). A file is covered when its gate is reachable from
    `test` and the gate text names it; unmapped files are always a problem."""
    names = reachable_tasks(tasks)
    scripts = reachable_scripts(tasks, names)
    problems, covered = [], []
    for f in files:
        if f not in gates:
            problems.append(f"{f}: unmapped *.lean file (not gated by `mise run test`)")
            continue
        gate, kind = gates[f]
        text = gate_text(gate, tasks, names, scripts)
        if text is None:
            problems.append(f"{f}: gate {gate} is not reachable from `mise run test`")
        elif f not in text and Path(f).name not in text:
            problems.append(f"{f}: gate {gate} does not reference it")
        else:
            covered.append((f, gate, kind))
    for f in gates:
        if f not in files:
            problems.append(f"{f}: mapped but not tracked by git")
    return problems, covered


# ---- syntax-aware placeholder / axiom scan ----------------------------------------

def strip_lean(src):
    """Blank out comments (`--`, nested `/- -/`), string and char literals; keep newlines."""
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if src.startswith("--", i):
            while i < n and src[i] != "\n":
                i += 1
        elif src.startswith("/-", i):
            depth = 0
            while i < n:
                if src.startswith("/-", i):
                    depth += 1
                    i += 2
                elif src.startswith("-/", i):
                    depth -= 1
                    i += 2
                    if depth == 0:
                        break
                else:
                    out.append("\n" if src[i] == "\n" else " ")
                    i += 1
            out.append(" ")
        elif c == '"':
            i += 1
            while i < n and src[i] != '"':
                if src[i] == "\\":
                    i += 1
                if i < n and src[i] == "\n":
                    out.append("\n")
                i += 1
            i += 1
            out.append('""')
        elif re.match(r"'(?:\\.|[^\\'])'", src[i:i + 4]) and (i == 0 or not re.match(r"[\w'.]", src[i - 1])):
            i += len(re.match(r"'(?:\\.|[^\\'])'", src[i:i + 4]).group(0))
            out.append("' '")
        else:
            out.append(c)
            i += 1
    return "".join(out)


TOKEN = re.compile(r"<;>|<\|>|=>|[^\W\d](?:[\w'!?]|\.(?=[^\W\d]))*|\S")
TACTIC_INTRO = {"by", ";", "<;>", "<|>", "·", "|", "=>", "{", "then", "else", "do", "next"}
DECL_PREV = {"def", "theorem", "lemma", "abbrev", "unfold", "open", "namespace", "instance", "example"}


def violations(src):
    """List of (line, kind, text) for sorry, tactic `admit` and `axiom` declarations."""
    toks = []
    for ln, line in enumerate(strip_lean(src).split("\n"), 1):
        for m in TOKEN.finditer(line):
            toks.append((ln, m.group(0), m.start(), line))
    found = []
    for i, (ln, tok, col, line) in enumerate(toks):
        prev = toks[i - 1][1] if i else ""
        if tok in ("sorry", "sorryAx"):
            found.append((ln, "sorry", line.strip()))
        elif tok == "axiom":
            found.append((ln, "axiom", line.strip()))
        elif tok == "admit":
            nxt_same_line = i + 1 < len(toks) and toks[i + 1][0] == ln
            first_on_line = not line[:col].strip()
            # A tactic: after a tactic introducer, or a bare statement alone on its line.
            # An identifier use (`def admit`, `simp [admit]`, `admit s k e`) is never flagged.
            if prev not in DECL_PREV and (prev in TACTIC_INTRO or (first_on_line and not nxt_same_line)):
                found.append((ln, "admit", line.strip()))
    return found


# ---- controls -------------------------------------------------------------------

def self_test(tasks):
    failures = []
    menu = (ROOT / "odin/gauge_app/Menu.lean").read_text(encoding="utf-8")
    uses = len(re.findall(r"\badmit\b", strip_lean(menu)))
    if uses < 7 or "def admit" not in menu:
        failures.append(f"positive control is not meaningful: Menu.lean has {uses} admit tokens")
    if violations(menu):
        failures.append(f"positive control Menu.lean flagged: {violations(menu)}")
    negatives = {
        "tactic admit": ("theorem t : True := by admit\n", "admit"),
        "tactic admit on its own line": ("theorem t : True := by\n  admit\n", "admit"),
        "sorry": ("theorem t : True := by sorry\n", "sorry"),
        "custom axiom": ("axiom bogus : False\n", "axiom"),
    }
    for label, (src, kind) in negatives.items():
        got = [v[1] for v in violations(src)]
        if got != [kind]:
            failures.append(f"negative control '{label}': expected [{kind}], got {got}")
    clean = "-- sorry admit axiom\n/- sorry /- nested admit -/ axiom -/\ntheorem t : \"sorry\" = \"sorry\" := rfl\n"
    if violations(clean):
        failures.append(f"comments/strings flagged: {violations(clean)}")
    base_problems, _ = coverage(tracked_lean(), tasks)
    problems, _ = coverage(tracked_lean() + ["odin/zz_orphan/Orphan.lean"], tasks)
    if not any("Orphan.lean" in p and "unmapped" in p for p in problems):
        failures.append("negative control 'unmapped file' did not fail")
    if [p for p in problems if "Orphan.lean" not in p and p not in base_problems]:
        failures.append("orphan control also reported new problems")
    return failures


def main():
    tasks = tomllib.loads((ROOT / "mise.toml").read_text(encoding="utf-8"))["tasks"]
    files = tracked_lean()
    problems, covered = coverage(files, tasks)
    for f in files:
        if f == AUDIT_DRIVER:
            continue
        for ln, kind, text in violations((ROOT / f).read_text(encoding="utf-8")):
            problems.append(f"{f}:{ln}: {kind} placeholder/declaration: {text}")
    problems += self_test(tasks)
    proofs = sum(1 for _, _, k in covered if k == "proof")
    print(f"lean inventory: {len(covered)}/{len(files)} tracked *.lean files covered "
          f"({proofs} proofs, {len(covered) - proofs} drivers)")
    for f, gate, kind in covered:
        print(f"  {kind:6} {f} <- {gate}")
    if problems:
        print("FAILED:", *problems, sep="\n  ", file=sys.stderr)
        return 1
    print("positive control odin/gauge_app/Menu.lean: ok; negative controls "
          "(tactic admit, sorry, custom axiom, unmapped file): ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
