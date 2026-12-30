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
log = raven_paths.output_dir() / "port-check.log"
scratch = raven_paths.run_dir("usage-windows-loop")
commands = [['exec', '--', 'odin', 'test', 'odin/usage_windows', '-o:none', '-custom-attribute:raven_checked,raven_wrap', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', f"-out:{scratch}/loop-usage"], ['run', 'test'], ['exec', '--', 'python', '-B', 'odin/usage_windows/check.py']]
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
print(json.dumps(dict(passed=passed, log=str(log))))
