"""Require production dashboard observations from both Mac builds."""
import os
from pathlib import Path
import re
import signal
import subprocess
import sys


def accepted(status, text):
    return (status == 0 and text.splitlines().count("GAUGE_SURFACE_OK") == 1
            and "Metal API Validation Enabled" in text
            and re.search(r"^Finished 1 test in .*The test was successful\.$", text, re.M)
            and not re.search(r"failed assertion|GPU[^\n]*(?:Fault|Hang|Timeout|Error)|"
                              r"command buffer[^\n]*(?:aborted|failed|error)|bad free|"
                              r"memory leak|validate[^\n]*error", text, re.I))


def main(directory):
    for mode in ("none", "speed"):
        binary = directory / ("dashboard-live-" + mode)
        cmd = ["odin", "test", "odin/resident_app", "-vet", "-o:" + mode,
               "-collection:gekko=vendor/gekko", "-custom-attribute:raven_checked,raven_wrap",
               "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_THREADS=1",
               "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_TRACK_MEMORY=true",
               "-define:ODIN_TEST_NAMES=resident_app.dashboard_surface_live", "-out:" + str(binary),
               "-keep-executable"]
        log = directory / ("dashboard-live-" + mode + ".log")
        with log.open("wb") as stream:
            with subprocess.Popen(cmd, stdout=stream, stderr=subprocess.STDOUT,
                                  env=dict(os.environ, MTL_DEBUG_LAYER="1"), start_new_session=True) as result:
                try:
                    result.wait(timeout=1200)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(result.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    result.wait()
                    raise
        text = log.read_text(errors="replace")
        print(text, flush=True)
        if not accepted(result.returncode, text):
            raise SystemExit("missing validated live surface evidence for " + mode)


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve(strict=True))
