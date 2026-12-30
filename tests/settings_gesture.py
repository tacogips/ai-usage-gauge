"""Cross-check all native settings gesture decisions and replay Quint traces."""
import itertools
import json
import sys
from pathlib import Path
import subprocess
import tempfile



sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import raven_paths


def run(*args):
    result = subprocess.run(args, text=True, stdout=subprocess.PIPE)
    if result.returncode:
        print(result.stdout)
        result.check_returncode()
    return result.stdout


def vectors(output):
    table = {}
    for line in output.splitlines():
        if not line.startswith("gesture "):
            continue
        h, event, target, held, action = map(int, line.split()[1:])
        key = h, event, target
        if key in table:
            raise ValueError(f"duplicate case {key}")
        table[key] = held, action
    if set(table) != set(itertools.product(range(11), range(6), range(11))):
        raise ValueError("incomplete gesture table")
    return table


def replay(path, table):
    states = json.loads(path.read_text())["states"]
    held = 0
    for i, state in enumerate(states):
        prior, event, target, after, activated = (
            int(state[name]["#bigint"]) for name in ("prior", "event", "target", "held", "activated")
        )
        if i == 0 and any((prior, event, target, after, activated)):
            raise ValueError(f"unexpected initial state in {path}")
        if held != prior or table[held, event, target] != (after, activated):
            raise ValueError(f"gesture mismatch in {path} at state {i}")
        held = after
    if len(states) < 2:
        raise ValueError(f"empty transition trace {path}")
    return len(states) - 1


def main():
    model = "odin/resident_app/settings_gesture.qnt"
    proof = "odin/resident_app/proofs/SettingsGesture.lean"
    with tempfile.TemporaryDirectory(prefix="settings-gesture.", dir=raven_paths.output_dir()) as tmp:
        work = Path(tmp)
        subprocess.run([raven_paths.RAVEN, "lean", "prove", proof], check=True)
        subprocess.run([raven_paths.RAVEN, "quint", "check", model], check=True)
        lean = Path(run("mise", "where", "github:leanprover/lean4").strip()) / "bin" / "lean"
        expected = vectors(run(lean, "--run", proof))
        native = vectors(run(
            "odin", "test", "odin/resident_app", "-o:none", "-define:ODIN_TEST_THREADS=1", "-vet", "-collection:gekko=vendor/gekko",
            "-custom-attribute:raven_checked", "-define:ODIN_TEST_INLINE=true",
            "-define:ODIN_TEST_NAMES=resident_app.settings_gesture_vectors",
            "-define:GAUGE_GESTURE_VECTORS=true", f"-out:{work / 'gesture'}",
        ))
        for key, result in expected.items():
            if native[key] != result:
                raise ValueError(f"gesture {key} returned {native[key]}, expected {result}")
        run("quint", "test", model, "--backend=rust", "--match=.*Test$",
            f"--out-itf={work}/directed_{{test}}.itf.json")
        run("quint", "run", model, "--backend=rust", "--invariant=safe", "--seed=12345",
            "--max-samples=100", "--n-traces=100", "--max-steps=60",
            f"--out-itf={work}/random_{{seq}}.itf.json")
        directed = list(work.glob("directed_*.itf.json"))
        random = list(work.glob("random_*.itf.json"))
        if len(directed) != 4 or len(random) != 100:
            raise ValueError(f"unexpected trace counts {len(directed)} and {len(random)}")
        for trace in directed:
            replay(trace, native)
        if any(replay(trace, native) != 60 for trace in random):
            raise ValueError("short randomized trace")
        print("Settings gestures passed 726 decisions, 4 scenarios and 6000 random steps")


if __name__ == "__main__":
    main()
