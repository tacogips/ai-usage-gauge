from pathlib import Path
import sys
import json
import os
import subprocess

# The CLI runs command nodes from the project root. Never read a prior verdict.
root = Path(__file__).resolve().parents[3]
os.chdir(root)
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_paths
log = raven_paths.output_dir() / "tray-model-check.log"
commands = [
    ["exec", "--", "bin/raven", "verify", "odin/tray_model/proofs"],
    ["exec", "--", "python", "-B", "odin/tray_model/check.py"],
]
passed = False
with log.open("w") as out:
    try:
        for command in commands:
            print("$ mise", *command, file=out, flush=True)
            result = subprocess.run(["mise", *command], stdout=out, stderr=subprocess.STDOUT,
                                    env=dict(os.environ, MISE_JOBS="1"))
            print("exit", result.returncode, file=out, flush=True)
            if result.returncode:
                break
        else:
            passed = True
    except OSError as error:
        print(error, file=out)
# The model workspace uses a private Raven output directory. Expose only
# bounded compiler diagnostics here, never use this copy as a verdict.
feedback = Path("odin/tray_model/verification.local.txt")
if feedback.parent.is_dir():
    with log.open("rb") as source:
        source.seek(max(0, log.stat().st_size - 4096))
        tail = source.read().decode(errors="replace").replace(str(root), ".")
    feedback.write_text(
        "Coordinator verification: " + ("PASS" if passed else "FAIL") + "\n"
        + "If tool execution is unavailable, keep implementing the approved design. "
        + "Write check.py and the tests. The command node runs them independently.\n"
        + tail
    )
print(json.dumps(dict(passed=passed, log=str(log))))
