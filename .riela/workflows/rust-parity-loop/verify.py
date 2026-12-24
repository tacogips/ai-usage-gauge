from pathlib import Path
import json
import os
import subprocess

root = Path(__file__).resolve().parents[3]
os.chdir(root)
Path(".raven").mkdir(exist_ok=True)
log = Path(".raven/rust-parity-loop.log")
commands = [
    ["python3", "-B", "tests/ui_boundary.py"],
    ["lean", "odin/gauge_app/proofs/FilterPrefs.lean"],
    ["quint", "run", "--invariant=inv", "--max-samples=1000", "odin/gauge_app/filter_prefs.qnt"],
    ["odin", "test", "odin/usage_sources", "-vet", "-custom-attribute:raven_checked", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"],
    ["odin", "test", "odin/dashboard_scene", "-vet", "-custom-attribute:raven_checked", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-collection:gekko=vendor/gekko"],
    ["odin", "test", "odin/gauge_app", "-vet", "-custom-attribute:raven_checked", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-collection:gekko=vendor/gekko"],
    ["odin", "test", "odin/gauge_app/app", "-vet", "-custom-attribute:raven_checked", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-collection:gekko=vendor/gekko",
     "-define:ODIN_TEST_NAMES=filter_prefs_roundtrip_all_valid,filter_prefs_rejects_malformed,filter_prefs_disk_save_and_restore"],
    ["mise", "run", "build:gauge-bundle"],
]
passed = False
with log.open("w") as out:
    try:
        for command in commands:
            print("$", *command, file=out, flush=True)
            result = subprocess.run(command, stdout=out, stderr=subprocess.STDOUT,
                                    env=dict(os.environ, MISE_JOBS="1"))
            print("exit", result.returncode, file=out, flush=True)
            if result.returncode != 0:
                break
        else:
            passed = True
    except OSError as error:
        print(error, file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
