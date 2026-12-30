"""Static no-implicit-write guard for launch at login. Reads sources only.

The OS write must be reachable solely from the explicit SetLaunchAtLogin
intent: adapter.set only inside login_request (called only from apply_intent),
native register/unregister only inside sm_mutate (called only through
login_native_set). Startup and OpenSettings use the read-only observer.
"""
import ast
import json
import re
import sys
from pathlib import Path

APP = Path(__file__).resolve().parents[2] / "odin/gauge_app/app"
SRC = {p.name: p.read_text() for p in sorted(APP.glob("*.odin")) if not p.name.endswith("_test.odin")}
bad = []


def span(text, name):
    m = re.search(r"^" + re.escape(name) + r" :: proc.*?^\}", text, re.S | re.M)
    return (m.start(), m.end()) if m else (0, 0)


def only_in(pattern, allowed):
    """Every match must lie inside one of the allowed (file, proc) bodies."""
    found = 0
    for fname, text in SRC.items():
        for m in re.finditer(pattern, text):
            found += 1
            ok = False
            for f, p in allowed:
                lo, hi = span(SRC[f], p)
                if f == fname and lo <= m.start() < hi:
                    ok = True
            if not ok:
                bad.append(f"{fname}: {pattern} outside {allowed}")
    if not found:
        bad.append(f"pattern never matched (guard stale): {pattern}")


LD = "login_darwin.odin"
only_in(r"\ba\.set\(", [(LD, "login_request")])
only_in(r"\bn\.mutate\(", [(LD, "login_native_set")])
only_in(r"\"(?:un)?registerAndReturnError:\"", [(LD, "sm_mutate"), (LD, "sm_service")])
only_in(r"\bsm_mutate\b", [(LD, "login_native_darwin"), (LD, "sm_mutate")])
only_in(r"\blogin_native_set\(", [(LD, "launch_set_native")])
only_in(r"\blaunch_set_native\(", [("main.odin", "launch_set")])
only_in(r"\blogin_request\(", [("main.odin", "apply_intent")])

main = SRC["main.odin"]
if len(re.findall(r"\blaunch_set\b", main)) != 2:  # definition + adapter wiring
    bad.append("launch_set referenced outside its definition and the adapter wiring")
lo, hi = span(main, "apply_intent")
intent = main[lo:hi]
open_case = intent.split("case .OpenSettings:")[1].split("case .", 1)[0]
if "login_request" in open_case or ".set(" in open_case or "launch_set" in open_case:
    bad.append("OpenSettings must only observe")
if "login_observe_adapter" not in open_case:
    bad.append("OpenSettings no longer refreshes the observed status")
if "login_request(c.launch, c.state.stopping" not in intent:
    bad.append("SetLaunchAtLogin no longer routes through login_request with the stopping guard")
# Startup is run_app (argument routing) plus run_session (the shared session
# body, split out of run_app when the automatic launch was added).
startup = "".join(main[a:b] for a, b in (span(main, "run_app"), span(main, "run_session")))
if "login_observe_adapter" not in startup:
    bad.append("startup no longer seeds from the read-only observer")

ROOT = APP.parents[2]
models = json.loads((ROOT / "raven.json").read_text())["models"]
for model in ("tests/login/login.qnt", "odin/gauge_app/onboarding/onboarding.qnt"):
    if models.get(model, {}).get("verify") != ["safe"]:
        bad.append(f"{model}: Raven must check safe exhaustively")

driver = ast.parse((ROOT / "tests/login/verify.py").read_text())
for node in ast.walk(driver):
    if isinstance(node, (ast.List, ast.Tuple)) and [
            getattr(item, "value", None) for item in node.elts[:2]] == "quint verify".split():
        bad.append("login verify.py runs bare quint verify")
for line in (ROOT / "mise.toml").read_text().splitlines():
    if re.search(r"(?<!raven )\bquint\s+verify\b", line):
        bad.append("mise.toml runs bare quint verify")

if bad:
    sys.exit("login guard failed:\n" + "\n".join(bad))
print("login guard ok")
