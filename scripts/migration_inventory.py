"""Rebuild the Gauge migration evidence index from a pinned Rust tree."""
import json
from pathlib import Path
import re
import subprocess
import sys

BASE = "f30689398f1c79a65fde283a91ebb981c1e15643"
OUT = Path(__file__).resolve().parents[1] / "docs/migration"
# Route by evidence, including the body of plans with opaque task IDs.
RULES = {
    "sources": r"scanner|file.scan|log.reader|session.source|jsonl|incremental|antigravity",
    "snapshot": r"aggregation|aggregate|pricing|litellm|reconcil|cost.series|effort|rolling|snapshot|budget|usage.window",
    "storage": r"cache|sqlite|dashboard.state|configuration|directory.name|session.store|bootstrap.log|subdirector",
    "limits": r"rate.limit|subscription|kiro|vendor.login|pie.chart|ratio.text|command.path|reset.window|signed.out",
    "remote": r"remote|ssh|machine|ccusage.client",
    "query": r"cli\b|client|router|http|dashboard/api|routes|query|serve\b|/api/",
    "views": r"dashboard|frontend|bento|theme|color|chart|settings|gpui|tauri|sidebar|filter|/ui/",
    "resident": r"resident|tray|menu.bar|child.manager|control.|launch.at.login|state.lock|runtime|icon",
    "ship": r"sandbox|bookmark|app.store|packaging|release|homebrew|validation|review|workflow|asset|ci\b|verification",
}


def git(*args):
    return subprocess.check_output(["git", *args], cwd=OUT).decode()


def routes(s):
    return ",".join(k for k, p in RULES.items() if re.search(p, s, re.I)) or "foundation"


def build():
    paths = git("ls-tree", "--full-tree", "-r", "--name-only", BASE).splitlines()
    rows = ["path\tareas\ttitle\topen_boxes\tdone_boxes"]
    claims = ["path\tline\tareas\tkind\tevidence"]
    for path in paths:
        if not path.startswith(("design-docs/", "impl-plans/", ".riela/", "frontend/", "crates/", "src/", "verification/")):
            continue
        if path.endswith(".gitkeep"):
            continue
        if not path.endswith((".md", ".json", ".rs", ".ts", ".tsx", ".lean")):
            rows.append(f"{path}\t{routes(path)}\tasset or build input\t-\t-")
            continue
        body = git("show", BASE + ":" + path)
        title = re.search(r"^#\s+(.+)$", body, re.M)
        label = " ".join(title[1].split()) if title else Path(path).name
        boxes = re.findall(r"^\s*[-*] \[([ xX])\]", body, re.M)
        todo = boxes.count(" ")
        rows.append(f"{path}\t{routes(path+' '+body)}\t{label}\t{todo}\t{len(boxes)-todo}")

        def add(line, kind, value):
            value = " ".join(value.split())
            claims.append(f"{path}\t{line}\t{routes(path+' '+value)}\t{kind}\t{value}")

        if path.endswith("-dispatch.json"):
            for plan in json.loads(body)["plans"]:
                add("-", "dispatch", plan["planPath"]+" after "+", ".join(plan.get("dependsOn", [])))
        lines = body.splitlines()
        for i, line in enumerate(lines, 1):
            if path.endswith(".md") and re.match(r"^(?:#{2,4} |\s*[-*] \[[ xX]\] )", line):
                add(i, "plan", line)
            elif path.endswith(".rs"):
                test = re.match(r"\s*(?:async )?fn (\w+)\(", line)
                if test and (re.search(r"#\[(?:tokio::)?test\b", "\n".join(lines[max(i-4,0):i-1]))):
                    add(i, "Rust test", test[1])
                if '"/api/' in line and "router.rs" in path:
                    add(i, "route", line)
            elif path.endswith((".ts", ".tsx")) and re.match(r"\s*(?:test|it|describe)\(", line):
                add(i, "web case", line)
    return {"sources.tsv": rows, "cases.tsv": claims}


if __name__ == "__main__":
    for name, rows in build().items():
        target = OUT / name
        data = "\n".join(rows) + "\n"
        if sys.argv[1:] == ["--check"]:
            if target.read_text() != data:
                raise SystemExit(f"stale inventory {target}")
        elif len(sys.argv) == 1:
            target.write_text(data)
        else:
            raise SystemExit("expected no argument or --check")
        print(name, len(rows)-1)
