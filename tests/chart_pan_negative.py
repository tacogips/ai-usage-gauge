"""Check that the Odin replay rejects a wrong observation at the intended step."""
import json
from pathlib import Path
import subprocess
import sys


def check(root, case, key, expected, wrong, action=None):
    original = root / f"{case}Test.itf.json"
    subprocess.run([root / "replay", original], check=True, capture_output=True)
    trace = json.loads(original.read_text())
    states = trace["states"]
    step = next(
        i for i in reversed(range(1, len(states)))
        if states[i][key] == expected and (action is None or states[i]["op"] == action)
    )
    row = states[step]
    row[key] = wrong
    path = root / f"{case}-negative.itf.json"
    path.write_text(json.dumps(trace))
    result = subprocess.run([root / "replay", path], capture_output=True, text=True)
    marker = f"{path} step {step} action {row['op']} expected map["
    if result.returncode != 1 or marker not in result.stdout + result.stderr:
        raise SystemExit(f"{case} did not report the expected mismatch at step {step}")
    print(f"{case} rejected incorrect {key} at step {step}")


if __name__ == "__main__":
    directory = Path(sys.argv[1])
    check(directory, "click", "held", True, False, "down")
    check(directory, "click", "held", False, True, "up")
    check(directory, "click", "last", {"#bigint": "120"}, {"#bigint": "121"})
    check(directory, "click", "pos", {"#bigint": "23040"}, {"#bigint": "25600"})
    check(directory, "edgeClick", "pageDelta", {"#bigint": "1"}, {"#bigint": "0"}, "wheel")
    check(directory, "edgeClick", "pos", {"#bigint": "25599"}, {"#bigint": "25600"}, "wheel")
    check(directory, "capture", "held", False, True)
    check(directory, "wheel", "pos", {"#bigint": "22528"}, {"#bigint": "22529"})
    check(directory, "wheel", "pageDelta", {"#bigint": "2560"}, {"#bigint": "0"})
    check(directory, "capture", "pageDelta", {"#bigint": "-2560"}, {"#bigint": "0"})
    for name, direction in (("left", "-1"), ("right", "1")):
        check(directory, name, "period", {"#bigint": direction}, {"#bigint": "0"})
