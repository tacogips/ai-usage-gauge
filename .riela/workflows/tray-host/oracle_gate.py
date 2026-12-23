"""Independently audit the current tray host run, including negative controls."""
import json
from pathlib import Path
import re

FAMILIES = {
    "geometry-doubling-skipped": "strip",
    "numbering-last-row-rejected": "lookup",
    "stale-revision-accepted": "route",
    "revision-ceiling-removed": "replace",
}


def cases(text):
    rows = []
    for line in text.splitlines():
        match = re.fullmatch(r"CASE (\d+) (\S+) ([0-9 ]+) = (\S+)", line)
        if match and int(match[1]) == len(rows):
            rows.append(match.group(2, 3, 4))
        elif line.startswith("CASE"):
            raise ValueError("malformed or unordered oracle output")
    if not rows:
        raise ValueError("empty oracle output")
    return rows


def compare(original, lean, mutants):
    if lean != [(str(i), row[2]) for i, row in enumerate(original)]:
        raise ValueError("clean Odin and Lean results disagree")
    for name, family in FAMILIES.items():
        rows = mutants[name]
        if len(rows) != len(original) or any(a[:2] != b[:2] for a, b in zip(original, rows)):
            raise ValueError(f"{name} changed the oracle corpus")
        if not any(a[0] == family and a[2] != b[2] for a, b in zip(original, rows)):
            raise ValueError(f"{name} missed the {family} decision")


def audit(log, previous):
    [path] = re.findall(r"^PASS \(manifest (.+)\)$", log.read_text(), re.M)
    manifest = Path(path).resolve()
    if manifest in previous or manifest.parent.parent != log.parent.resolve():
        raise ValueError("expected a new tray host manifest")
    report = json.loads(manifest.read_text())
    if report["passed"] is not True or report["failures"]:
        raise ValueError("tray host verification failed")
    records = report["records"]

    def output(name):
        [record] = [r for r in records if r["name"] == name]
        if record["status"] != "ok" or record["rc"] != 0:
            raise ValueError(f"{name} did not exit cleanly, rc={record['rc']}")
        return (manifest.parent / "logs" / (name + ".log")).read_text()

    original = cases(output("oracle-odin"))
    lean = re.findall(r"^ORACLE (\d+) (\S+)$", output("oracle-lean"), re.M)
    mutants = {k: cases(output(f"oracle-{k}-run")) for k in FAMILIES}
    compare(original, lean, mutants)
