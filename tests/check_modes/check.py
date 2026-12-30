"""Only the release setting may compile an optimized check.

Usage: check.py [--root DIR]

Reads mise.toml and the .py and .sh files git does not ignore, outside vendor, .agents,
tests/check_modes and the helper. Compiles nothing. Every failure names a rule (C1 to C7)
and a task or file:line. A flag assembled from pieces gets past C1; review has to catch that.
"""

import argparse
import ast
import hashlib
from pathlib import Path
import re
import subprocess
import sys
import tomllib

VARIABLE = "ODIN_CHECK_RELEASE"
CONTROLS_VARIABLE = "ODIN_CHECK_CONTROLS"
HELPER = "scripts/check_modes.py"
HELPER_SHA256 = "225b338feb9f0504506ce9dd15b6780d1663098b8f4190f3f00304f6ec86a7f5"
EXEMPT = ("tests/check_modes/", "tests/fault_controls/")
GATES = {
    "odin/dashboard_paint/check.py": 1,
    "odin/dashboard_scene/check.py": 1,
    "odin/dashboard_surface/check.py": 1,
    "odin/gauge_app/check.py": 1,
    "odin/gauge_app/query_check.py": 1,
    "odin/resident_app/check.py": 2,
    "odin/tray_host/check.py": 1,
    "odin/tray_model/check.py": 1,
    "odin/usage_snapshot/check.py": 2,
    "odin/usage_sources/check.py": 1,
    "odin/usage_windows/tools/verify.py": 1,
    "tests/onboarding/mutants.py": 1,
}
CONTROLS_HELPER = "scripts/fault_controls.py"
# file: number of optimized literals that stay. The number must match exactly.
ALLOWED = {
    "scripts/build_homebrew_cask_release.sh": 2,  # release packaging
    "scripts/gauge_native_stage.py": 1,  # the product build a user starts
    "odin/tray_model/check_test.py": 9,  # test data for the stage list and the command builder
}
# Python checkers that take their modes from the helper.
USERS = (
    "odin/dashboard_paint/check.py", "odin/dashboard_scene/check.py", "odin/dashboard_surface/check.py",
    "odin/gauge_app/check.py", "odin/gauge_app/query_check.py", "odin/resident_app/check.py",
    "odin/tray_host/check.py", "odin/tray_model/check.py", "odin/usage_snapshot/check.py",
    "odin/usage_sources/check.py", "odin/usage_windows/check.py", "odin/usage_windows/tools/verify.py",
    "scripts/migration/surface_live.py", "scripts/migration/verify.py", "tests/finder_bundle.py",
    "tests/login/verify.py",
)
# Tasks that loop over the modes in the shell.
SHELL_TASKS = ("verify:codex-quota", "verify:onboarding", "verify:finder", "verify:menu-usage",
               "verify:settings-persistence")
RELEASE_TASK = {"env": {VARIABLE: "1"}, "run": "mise run test"}
OPTIMIZED = re.compile(r"(?<![\w-])speed(?!\w)|-o:(?:speed|size|aggressive)")
OPTIMIZED_TEXT = re.compile(r"-o:(?:speed|size|aggressive)")
ASSIGNMENT = re.compile(r"modes=\$\(python3 -B scripts/check_modes\.py modes\) \|\| exit 2")
CONTROL_ASSIGNMENT = re.compile(r"controls=\$\(python3 -B scripts/check_modes\.py controls\) \|\| exit 2")
LOOP = re.compile(r"\bfor \w+ in \$\{?modes\b")
FLOORS = {"tasks": 43, "files": 80}


def files(root):
    """Tracked files and new files git does not ignore. A plain directory is walked."""
    if (root / ".git").exists():
        listed = subprocess.run(["git", "-C", str(root), "ls-files", "-z", "-co", "--exclude-standard"],
                                check=True, capture_output=True).stdout.decode().split("\0")
    else:
        listed = [p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file()]
    return sorted(n for n in listed if n and not n.startswith(("vendor/", ".raven/", ".agents/"))
                  and (root / n).is_file())


def code_lines(script):
    return [(number, line) for number, line in enumerate(script.split("\n"), 1) if not line.lstrip().startswith("#")]


def shell_hits(script):
    return [(number, line.strip()) for number, line in code_lines(script) if OPTIMIZED.search(line)]


def python_hits(tree):
    """Optimized string constants outside docstrings and check_modes.select(...) arguments."""
    ignored = set()
    for node in ast.walk(tree):
        if (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr == "select"
                and isinstance(node.func.value, ast.Name) and node.func.value.id == "check_modes"):
            ignored.update(id(child) for argument in node.args for child in ast.walk(argument))
        elif isinstance(node, ast.Expr) and isinstance(node.value, ast.Constant):
            ignored.add(id(node.value))
    return sorted((node.lineno, repr(node.value[:60])) for node in ast.walk(tree)
                  if isinstance(node, ast.Constant) and isinstance(node.value, str) and id(node) not in ignored
                  and (node.value == "speed" or node.value.endswith("-speed") or OPTIMIZED_TEXT.search(node.value)))


def calls_helper(tree):
    imported = any(isinstance(n, ast.Import) and any(a.name == "check_modes" for a in n.names) for n in ast.walk(tree))
    return imported and any(isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute)
                            and isinstance(n.func.value, ast.Name) and n.func.value.id == "check_modes"
                            for n in ast.walk(tree))


def check(root):
    """(failures, counts) for the tree at root."""
    failures = []
    data = tomllib.loads((root / "mise.toml").read_text())
    tasks = data.get("tasks", {})
    names = [n for n in files(root) if n.endswith((".py", ".sh")) and n != HELPER and not n.startswith(EXEMPT)]
    allowed = dict(ALLOWED)

    def literals(where, hits):
        expected = allowed.pop(where, 0)
        if len(hits) != expected:
            for number, text in hits:
                failures.append(f"C1 {where}:{number} optimized literal ({len(hits)} found, {expected} allowed): {text[:90]}")
            if not hits:
                failures.append(f"C1 {where} no optimized literal, {expected} allowed")

    for name, task in tasks.items():
        run = task.get("run", [])
        script = "\n".join([run] if isinstance(run, str) else run)
        text = "\n".join(line for _, line in code_lines(script))
        for number, line in shell_hits(script):
            failures.append(f"C1 {name}:{number} optimized build outside the helper: {line[:90]}")
        if "check_modes.py" in ASSIGNMENT.sub("", CONTROL_ASSIGNMENT.sub("", text)):
            failures.append(f"C2 {name}: a check_modes.py call is not modes=$(... modes) || exit 2")
        wanted = int(name == "verify:codex-quota")
        if len(CONTROL_ASSIGNMENT.findall(text)) != wanted:
            failures.append(f"C8 {name}: expected {wanted} controls helper assignments")
        if CONTROLS_VARIABLE in str(task) and name != "test:controls":
            failures.append(f"C8 {name}: only the helper reads {CONTROLS_VARIABLE}")
        first, loop = ASSIGNMENT.search(text), LOOP.search(text)
        if (loop and not (first and first.start() < loop.start())) or (name in SHELL_TASKS and not (first and loop)):
            failures.append(f"C2 {name}: needs the helper assignment before a loop over $modes")
        if VARIABLE in str(task) and name != "test:release":
            failures.append(f"C4 {name}: only the helper reads {VARIABLE}")
    for name in SHELL_TASKS:
        if name not in tasks:
            failures.append(f"C2 {name}: task not found")
    if VARIABLE in str({k: v for k, v in data.items() if k != "tasks"}):
        failures.append(f"C4 mise.toml: sets {VARIABLE} outside test:release")
    missing = GATES.keys() - set(names)
    failures.extend(f"C8 {name}: fault-control driver missing" for name in sorted(missing))
    for name in names:
        text = (root / name).read_text()
        if VARIABLE in text:
            failures.append(f"C4 {name}: only the helper reads {VARIABLE}")
        # Verdict fixtures may ask for controls via the helper's constant.
        if CONTROLS_VARIABLE in text:
            failures.append(f"C8 {name}: only the helper reads {CONTROLS_VARIABLE}")
        if name.endswith(".sh"):
            literals(name, shell_hits(text))
            continue
        try:
            tree = ast.parse(text, name)
        except SyntaxError as error:
            failures.append(f"C1 {name}:{error.lineno} cannot be parsed")
            continue
        calls = [(n.value.id, n.attr) for n in ast.walk(tree)
                 if isinstance(n, ast.Attribute) and isinstance(n.value, ast.Name)]
        expected = GATES.get(name, 0)
        if calls.count(("fault_controls", "gate")) != expected:
            failures.append(f"C8 {name}: expected {expected} fault_controls.gate calls")
        if calls.count(("check_modes", "controls")) != int(name == CONTROLS_HELPER):
            failures.append(f"C8 {name}: fault_controls.gate owns the Python controls switch")
        literals(name, python_hits(tree))
        if name in USERS and not calls_helper(tree):
            failures.append(f"C3 {name}: does not take its modes from check_modes")
    failures += [f"C1 {name}: listed in ALLOWED and not found" for name in allowed]
    failures += [f"C3 {name}: listed in USERS and not found" for name in USERS if name not in names]
    controls = tasks.get("test:controls", {})
    if controls.get("env") != {CONTROLS_VARIABLE: "1"} or controls.get("run") != "mise run test":
        failures.append(f"C8 test:controls: must set {CONTROLS_VARIABLE}=1 and run mise run test")
    if CONTROLS_VARIABLE in str({k: v for k, v in data.items() if k != "tasks"}):
        failures.append(f"C8 mise.toml: sets {CONTROLS_VARIABLE} outside test:controls")
    release = tasks.get("test:release", {})
    if {k: release.get(k) for k in RELEASE_TASK} != RELEASE_TASK or set(release) - {"env", "run", "description"}:
        failures.append(f"C5 test:release: must set only {VARIABLE}=1 and run `mise run test`")
    if "verify:check-modes" not in tasks.get("test", {}).get("depends", []):
        failures.append("C5 test: does not depend on verify:check-modes")
    helper = root / HELPER
    if not helper.is_file() or hashlib.sha256(helper.read_bytes()).hexdigest() != HELPER_SHA256:
        failures.append(f"C6 {HELPER}: missing or not the shared copy")
    counts = {"tasks": len(tasks), "files": len(names)}
    failures += [f"C7 scan: saw {counts[k]} {k}, expected at least {floor}"
                 for k, floor in FLOORS.items() if counts[k] < floor]
    return failures, counts


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    failures, counts = check(parser.parse_args().root)
    for failure in failures:
        print(failure)
    verdict = f"FAIL {len(failures)} findings" if failures else "PASS"
    print(f"check-modes: {verdict}: {counts['tasks']} tasks, {counts['files']} files")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
