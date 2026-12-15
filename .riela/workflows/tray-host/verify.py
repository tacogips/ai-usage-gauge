from pathlib import Path
import json
import os
import subprocess
from oracle_gate import audit

# The CLI runs command nodes from the project root. Never read a prior verdict.
root = Path(__file__).resolve().parents[3]
os.chdir(root)
Path(".raven").mkdir(exist_ok=True)
log = Path(".raven/tray-host-check.log")
commands = [['exec', '--', 'python', '-B', 'tests/ui_boundary.py'], ['exec', '--', 'python', '-B', 'odin/tray_host/check.py']]
passed = False
previous = {p.resolve() for p in log.parent.glob("tray-host.*/manifest.json")}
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
            out.flush()
            audit(log, previous)
            passed = True
    except (OSError, ValueError, TypeError, KeyError) as error:
        print(error, file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
