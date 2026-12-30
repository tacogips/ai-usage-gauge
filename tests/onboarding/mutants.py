"""Negative controls for the onboarding model gate.

Each control must be rejected by the same tooling that accepts the real
model: a Quint witness run, the exhaustive invariant check and the replay of
a doctored ITF trace through production code. Scratch files live in the
Raven run directory passed as argv[1].

usage: mutants.py RUN_DIR MODEL.qnt REPLAY_EXE
"""

import json
import pathlib
import subprocess
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "scripts"))
import raven_paths
import fault_controls


def run(command, **kwargs):
    return subprocess.run(command, text=True, capture_output=True, **kwargs)


def mutate(source: str, old: str, new: str) -> str:
    if source.count(old) != 1:
        raise SystemExit(f"mutation anchor not unique: {old!r}")
    return source.replace(old, new)


STALE = '    else if (expected != stored) "stale"\n'
BOUND = "rev >= 0 and rev <= LIMIT,"
APPROVAL = 'if (not(approved and valid and lease)) "denied"'


def main() -> int:
    run_dir = pathlib.Path(sys.argv[1])
    model = pathlib.Path(sys.argv[2])
    replay = pathlib.Path(sys.argv[3])
    text = model.read_text()
    failures = []

    def model_mutations():
        # 1. Dropping the stale-revision check must fail the stale witnesses.
        stale = mutate(text, STALE, "")
        stale_model = run_dir / "onboarding_nostale.qnt"
        stale_model.write_text(stale.replace("module onboarding", "module onboarding_nostale", 1))
        for witness in ("staleTest", "externalStaleTest"):
            result = run(["quint", "test", str(stale_model), "--backend", "rust", "--match", f"^{witness}$"])
            if result.returncode == 0:
                failures.append(f"stale mutant survived {witness}")

        # 2. An off-by-one revision bound must violate the invariant.
        bound = mutate(text, BOUND, "rev >= 0 and rev < LIMIT,")
        bound_model = run_dir / "onboarding_bound.qnt"
        bound_model.write_text(bound.replace("module onboarding", "module onboarding_bound", 1))
        result = run([
            "quint", "run", str(bound_model), "--backend", "rust", "--invariant", "safe",
            "--max-samples", "2000", "--max-steps", "40", "--seed", "12345",
        ])
        if result.returncode == 0:
            failures.append("bound mutant survived the invariant check")
        refutation = run([str(raven_paths.RAVEN), "quint", "refute", str(bound_model), "safe"])
        if refutation.returncode != 0:
            failures.append(f"Raven did not refute the bound mutant (exit {refutation.returncode})\n"
                            + refutation.stdout + refutation.stderr)

        # 3. Letting a commit succeed without approval breaks the lease-and-approval safety.
        approval = mutate(text, APPROVAL, "if (not(valid and lease)) \"denied\"")
        approval_model = run_dir / "onboarding_approval.qnt"
        approval_model.write_text(approval.replace("module onboarding", "module onboarding_approval", 1))
        result = run(["quint", "test", str(approval_model), "--backend", "rust", "--match", "^cancelTest$"])
        # cancelTest approves with no draft; without the approval check nothing
        # distinguishes it, so the failure test is the discriminating witness.
        witness = run(["quint", "test", str(approval_model), "--backend", "rust", "--match", "^failureTest$"])
        if result.returncode == 0 and witness.returncode == 0:
            failures.append("approval mutant survived")

    anchors = [fault_controls.Anchor(name, str(model.resolve().relative_to(fault_controls.ROOT)), needle)
               for name, needle in (("stale", STALE), ("bound", BOUND), ("approval", APPROVAL))]
    fault_controls.gate("verify:onboarding", 1, anchors, model_mutations)

    # 4. A doctored trace must be rejected by replay through production code.
    for name in ("staleTest", "changeTest"):
        trace_path = run_dir / f"{name}.itf.json"
        trace = json.loads(trace_path.read_text())
        final = trace["states"][-1]
        final["last"] = "committed" if final["last"] != "committed" else "stale"
        doctored = run_dir / f"{name}.doctored.json"
        doctored.write_text(json.dumps(trace))
        result = run([str(replay), str(doctored)])
        if result.returncode == 0:
            failures.append(f"replay accepted a doctored {name}")
    trace = json.loads((run_dir / "changeTest.itf.json").read_text())
    trace["states"][2]["rev"] = {"#bigint": "2"}
    drift = run_dir / "changeTest.drift.json"
    drift.write_text(json.dumps(trace))
    if run([str(replay), str(drift)]).returncode == 0:
        failures.append("replay accepted a drifted revision")

    if failures:
        print("\n".join(failures), file=sys.stderr)
        return 1
    print("negative controls rejected")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
