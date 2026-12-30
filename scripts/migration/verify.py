"""Riela's independent verification node for the usage ingestion packages."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402
import raven_paths  # noqa: E402

os.chdir(Path(__file__).resolve().parents[2])
parser = argparse.ArgumentParser()
parser.add_argument("package", choices=("usage_sources", "usage_snapshot", "gauge_app", "dashboard_surface"))
parser.add_argument("--strict", action="store_true", help="Fail the process when a check fails")
args = parser.parse_args()
pkg = args.package
path = f"odin/{pkg}"
model = path + "/model.qnt"
evidence = raven_paths.run_dir(pkg)
# Riela retries read a stable path. Standalone checks must never replace it.
log = evidence / "check.log" if args.strict else raven_paths.output_dir() / f"gauge-{pkg}-check.log"
if args.strict:
    print(f"Verification log {log}", file=sys.stderr, flush=True)
audit = ["bin/raven", "lean", "prove", path + "/proofs/Verified.lean"]
commands = [audit]
for mode in check_modes.modes():
    commands.append(["odin", "test", path, "-vet", "-o:" + mode,
                     "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_THREADS=1",
                     "-out:" + str(evidence / mode)])
commands.extend([
    ["bin/raven", "quint", "check", model],
    ["quint", "test", model, "--backend", "rust", "--match", "_run$"],
    ["bin/raven", "quint", "test", model, "safe", "1000", "60", "12345"],
    ["python", "-B", path + "/check.py"],
    ["python", "-B", "tests/ui_boundary.py"],
    audit,
])
if pkg == "dashboard_surface":
    commands.insert(-1, ["python", "-B", "odin/dashboard_surface/test_quint_verify.py"])
    commands.insert(-1, ["python", "-B", "scripts/migration/test_surface_live.py"])
    commands.insert(-1, ["python", "-B", "scripts/migration/surface_live.py", str(evidence)])
ok = False
with log.open("w") as out:
    for command in commands:
        print(command, file=out, flush=True)
        result = subprocess.run(["mise", "exec", "--", *command], stdout=out,
                                stderr=subprocess.STDOUT, env=dict(os.environ, MISE_JOBS="1",
                                RAVEN_RUNNER=path + "/replay"))
        print("exit", result.returncode, file=out, flush=True)
        if result.returncode:
            break
    else:
        ok = True
print(json.dumps({"passed": ok}))
# Riela uses the JSON verdict to route failed checks back to implementation.
if args.strict and not ok:
    raise SystemExit(f"Verification failed. See {log}")
