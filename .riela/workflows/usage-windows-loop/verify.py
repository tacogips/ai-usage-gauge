from pathlib import Path
import fcntl
import json
import os
import subprocess

# The CLI runs command nodes from the project root. Never read a prior verdict.
root = Path(__file__).resolve().parents[3]
os.chdir(root)
Path(".raven").mkdir(exist_ok=True)
Path.home().joinpath(".builds/odin").mkdir(parents=True, exist_ok=True)
log = Path(".raven/port-check.log")
commands = [['exec', '--', 'odin', 'test', 'odin/usage_windows', '-custom-attribute:raven_checked,raven_wrap', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:.raven/loop-usage'], ['run', 'test'], ['exec', '--', 'python', '-B', 'odin/usage_windows/check.py']]
passed = False
with log.open("w") as out:
    try:
        for command in commands:
            print("$ mise", *command, file=out, flush=True)
            # Apalache uses a fixed local port shared by the two app suites.
            with Path.home().joinpath(".builds/odin/.riela-quint.lock").open("a") as lock:
                if command == ["run", "test"]:
                    fcntl.flock(lock, fcntl.LOCK_EX)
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
