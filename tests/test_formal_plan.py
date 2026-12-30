"""Check model coverage and prevent project commands from reopening legacy paths."""
import ast
from collections import deque
import json
from pathlib import Path
import re
import shlex
import subprocess
import tomllib
import unittest

ROOT = Path(__file__).resolve().parents[1]

# Coverage from the base Raven config, mise tasks and package drivers.
EXPECTED = {
    ("odin/gauge_app/quota.qnt", None, "init", "step", "safe", None),
    ("odin/gauge_app/query.qnt", None, "init", "step", "safe", None),
    ("odin/dashboard_scene/panel_order/order.qnt", None, "init", "step", "safe", None),
    ("odin/resident_app/settings_gesture.qnt", None, "init", "step", "safe", None),
    ("specs/itf_showcase.qnt", "showcase_bounded", "init", "bounded_step", "bounded", None),
    ("specs/counter.qnt", None, "init", "step", "safe", None),
    ("specs/kv_lease.qnt", None, "init", "step", "safe", None),
    ("odin/gauge_app/period_nav.qnt", "period_nav_bounded", "boundedInit", "boundedStep", "boundedSafe", None),
    ("odin/gauge_app/budget.qnt", "budget_bounded", "boundedInit", "boundedStep", "boundedSafe", None),
    ("odin/gauge_app/menu.qnt", "menu_bounded", "boundedInit", "boundedStep", "boundedSafe", None),
    ("odin/gauge_app/prefs.qnt", "prefs_bounded", "boundedInit", "boundedStep", "boundedSafe", None),
    ("odin/gauge_app/remote_status.qnt", None, "init", "step", "inv", None),
    ("odin/gauge_app/first_run.qnt", None, "init", "step", "safe", None),
    ("odin/gauge_app/limits.qnt", None, "init", "step", "safe", None),
    ("odin/gauge_app/onboarding/onboarding.qnt", None, "init", "step", "safe", None),
    ("odin/gauge_app/bounded.qnt", "bounded", "boundedInit", "boundedStep", "boundedSafe", None),
    ("odin/usage_sources/bounded.qnt", "bounded", "boundedInit", "boundedStep", "boundedSafe", None),
    ("odin/usage_snapshot/model.qnt", None, "init", "step", "safe", None),
    ("odin/dashboard_paint/model/dashboard_paint.qnt", "dashboard_paint_bounded", "bounded_init", "bounded_step", "safe", None),
    ("odin/dashboard_scene/model/dashboard_scene.qnt", None, "t_init_ready", "t_nav", "safe", None),
    ("odin/dashboard_scene/model/dashboard_scene.qnt", None, "t_init", "t_filter", "safe", None),
    ("odin/dashboard_scene/model/dashboard_scene.qnt", None, "t_init_ready", "t_scroll", "safe", None),
    ("odin/dashboard_surface/model.qnt", None, "init", "step", "safe", None),
    ("odin/resident_app/model/resident.qnt", "resident_near", "nearInit", "tlcStep", "safe", "veil"),
    ("odin/resident_app/model/settings_geometry.qnt", None, "init", "step", "safe", None),
    ("odin/tray_host/model/host.qnt", None, "init", "tlcStep", "safe", None),
    ("odin/tray_model/model/tray_model.qnt", None, "init", "stepSmall", "safe", "tlc"),
    ("tests/login/login.qnt", None, "init", "step", "safe", None),
}
PAINT = "odin/dashboard_paint/model/dashboard_paint.qnt"
EXPECTED_REFUTATIONS = {(PAINT, "dashboard_paint_bounded", "bounded_init",
                         "bounded_step", "before_turn_limit", None)}
LEGACY = re.compile(r"(^|[^\w])\.raven([^\w-]|$)|_apalache-out|builds prepare")
LEGACY_FIXTURES = {
    ".agents/odin-safety/check.py",
    ".agents/skills/odin-package-design/scripts/deps.py",
    "odin/resident_app/check.py",
    "odin/resident_app/check_mirror_test.py",
    "odin/tray_host/check.py",
    "odin/tray_host/check_test.py",
    "scripts/gauge_bundle.py",
    "tests/check_modes/check.py",
    "tests/test_formal_plan.py",
    "tests/test_gauge_output.py",
    "tests/test_gauge_publication.py",
    "tests/test_resident_mirror.py",
}


def model_rows(config, operation="verify"):
    rows = set()
    for model, entries in config["models"].items():
        for entry in entries if isinstance(entries, list) else [entries]:
            engine = entry.get("engine")
            if "engine" in entry and (
                    not engine or not engine.get("reason", "").strip()
                    or not entry.get("verify")):
                raise ValueError(f"{model}: engine override needs a check and a reason")
            for invariant in entry.get(operation, []):
                row = (model, entry.get("main"), entry.get("init", "init"),
                       entry.get("step", "step"), invariant, engine["name"] if engine else None)
                if row in rows:
                    raise ValueError(f"duplicate check: {row}")
                rows.add(row)
    return rows


def legacy_files(sources):
    return {path for path, source in sources.items() if LEGACY.search(source)}


def python_searches(source):
    matches = []
    for node in ast.walk(ast.parse(source)):
        if isinstance(node, (ast.List, ast.Tuple)):
            literals = [item.value if isinstance(item, ast.Constant) else None for item in node.elts]
            if literals[:2] == "quint verify".split():
                matches.append((node.lineno, "bare Quint"))
            elif "verify" in literals and "--backend" in literals and "tlc" in literals:
                matches.append((node.lineno, "TLC"))
    return matches


def shell_searches(source):
    forbidden = re.compile(r"(?<![\w./-])quint\s+verify\b")
    native = re.compile(r"(?:^|[\s/\x22'])[^\s\x22']*raven[\x22']?\s+$")
    return [line for line in source.splitlines() if
            re.search(r"--backend\s+tlc\b", line)
            or any(not native.search(line[:match.start()]) for match in forbidden.finditer(line))]


class FormalPlan(unittest.TestCase):
    def test_every_exhaustive_check(self):
        config = json.loads((ROOT / "raven.json").read_text())
        self.assertEqual(model_rows(config), EXPECTED)
        self.assertEqual(model_rows(config, "refute"), EXPECTED_REFUTATIONS)

    def test_mise_runs_formal_plan(self):
        tasks = tomllib.loads((ROOT / "mise.toml").read_text())["tasks"]
        self.assertIn("verify:formal", tasks["test"]["depends"])
        self.assertEqual(shlex.split(tasks["verify:formal"]["run"])[:2], ["bin/raven", "verify"])

    def test_counter_reachability(self):
        initial = (0, "init", 0)
        pending = deque([initial])
        seen = {initial}
        while pending:
            value, _, _ = pending.popleft()
            self.assertIn(value, range(11))
            successors = [(0, "reset", 0)]
            successors.extend((min(10, value + n), "add", n) for n in range(1, 6))
            for state in successors:
                if state not in seen:
                    pending.append(state)
                    seen.add(state)
        self.assertEqual(len(seen), 42)

    def test_only_fixtures_and_guards_mention_old_paths(self):
        self.assertEqual(legacy_files(self.sources()), LEGACY_FIXTURES)

    def test_no_direct_tlc_or_quint_verify(self):
        matches = [(path, kind) for path, source in self.sources().items() if path.endswith(".py")
                   for _, kind in python_searches(source)]
        self.assertEqual(matches, [])
        self.assertEqual(shell_searches((ROOT / "mise.toml").read_text()), [])

    def test_guards_reject_regressions(self):
        config = json.loads((ROOT / "raven.json").read_text())
        del config["models"][PAINT][1]["refute"]
        self.assertEqual(EXPECTED_REFUTATIONS - model_rows(config, "refute"), EXPECTED_REFUTATIONS)
        config["models"]["odin/dashboard_scene/model/dashboard_scene.qnt"].pop(2)
        row = ("odin/dashboard_scene/model/dashboard_scene.qnt", None, "t_init", "t_filter", "safe", None)
        self.assertEqual(EXPECTED - model_rows(config), {row})
        config["models"]["odin/usage_sources/bounded.qnt"]["step"] = "step"
        self.assertNotEqual(model_rows(config), EXPECTED - {row})
        self.assertEqual(legacy_files({"example.py": 'Path(".raven/x")'}), {"example.py"})
        self.assertEqual(python_searches('[QUINT, "verify", "m.qnt", "--backend", "tlc"]'), [(1, "TLC")])
        self.assertEqual(python_searches('["quint", "verify", "m.qnt"]'), [(1, "bare Quint")])
        self.assertEqual(shell_searches('run = "quint verify m.qnt"'), ['run = "quint verify m.qnt"'])
        self.assertEqual(shell_searches('run = "bin/raven quint verify m.qnt"'), [])

    @staticmethod
    def sources():
        paths = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT).decode().split("\0")
        # Include this test before its first git add.
        paths = set(paths) | {"tests/test_formal_plan.py"}
        return {path: (ROOT / path).read_text(errors="replace") for path in sorted(paths)
                if not path.startswith(("vendor/", "impl-plans/", "design-docs/"))
                and not path.endswith(".md") and (ROOT / path).is_file()}


if __name__ == "__main__":
    unittest.main()
