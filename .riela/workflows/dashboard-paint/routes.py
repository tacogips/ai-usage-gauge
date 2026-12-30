"""Run from the repository root. Mock all workers, including the check command."""
import json
from pathlib import Path
import sys
import subprocess
import tempfile

name = Path(__file__).resolve().parent.name
cli = ["riela", "workflow"]
args = [name, "--workflow-definition-dir", ".riela/workflows", "--output", "json"]
def run(action, *extra):
    return subprocess.run([*cli, action, *args, *extra], capture_output=True, text=True)

assert json.loads(run("validate").stdout)["valid"]
steps = ["design", "design-review", "implement", "test", "verify", "review", "accepted"]
inspection = json.loads(run("inspect").stdout)
assert set(inspection["stepIds"]) == set(steps) | {"design-revision"}
yes = {"when":{"approved":True}, "payload":{"passed":True,"accepted":True}}
no = {"when":{"approved":False}, "payload":{"passed":False}}
good = dict.fromkeys([*steps,"design-revision"],yes)
retry = dict(good, **{s:[no,yes,yes] for s in ("design-review","verify","review")})
expected = steps[:2] + ["design-revision","design-review"] + steps[2:5] + steps[2:6] + steps[2:]
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_paths
with tempfile.TemporaryDirectory(dir=raven_paths.output_dir()) as tmp:
    path = Path(tmp)/"scenario.json"
    for scenario, order, rejected in [(good,steps,None), (retry,expected,None),
            (dict(good,review=[no]*20),None,"review"),
            (dict(good,**{"design-review":[no]*20}),None,"design-review")]:
        path.write_text(json.dumps(scenario))
        p = run("run", "--mock-scenario", str(path))
        result = json.loads(p.stdout)
        if order is None:
            assert result["status"] == "failed" and p.returncode != 0
            assert result["failureKind"] == "maxStepsExceeded"
            diag = result["stepBudgetDiagnostic"]
            counts = diag["perStepExecutionCounts"]
            assert counts.get("accepted", 0) == 0 and counts[rejected] > 1
            if rejected == "design-review":
                assert counts["design"] == 1 and counts["design-revision"] > 1
                assert counts.get("implement", 0) == 0
            assert diag["executionCount"] == inspection["defaultMaxSteps"]
            print(name, "blocked after repeated rejection", counts, flush=True)
        else:
            history = [e["stepId"] for e in result["session"]["executions"]]
            print(name, result["status"], history, flush=True)
            assert p.returncode == 0 and result["status"] == "completed" and history == order
            assert result["rootOutput"]["accepted"] is True
