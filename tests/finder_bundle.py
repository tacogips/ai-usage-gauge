#!/usr/bin/env python3
"""Run the real no-argument Gauge entry in isolated, signed fixture applications.

Never starts the production app. Each fixture is a separate build whose
Application Support location, dialog script and resident actions live in one
build-time directory in the Raven output directory. There is no runtime override in Gauge itself:
this harness only rewrites the fixture files between runs. Dialogs are answered
by the build-time script, no global UI events are sent, and the login item and
preferences are never touched. Checked (-o:none) builds are run; the release check adds speed builds.
"""
import fcntl
import os
from pathlib import Path

import sys
import plistlib
import secrets
import shutil
import signal
import stat
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.append(str(ROOT / "scripts"))
import raven_paths
import check_modes  # noqa: E402
MODES = check_modes.select(("checked", "none"), ("speed", "speed"))
RUN_TIMEOUT = 90


def require(condition, message):
    if not condition:
        raise AssertionError(message)


class Fixture:
    def __init__(self, directory, binary, mode):
        self.dir, self.binary, self.mode = directory, binary, mode
        self.count = 0

    @property
    def state(self):
        return self.dir / "support/Gauge"

    @property
    def record(self):
        return self.state / "selection-v1"

    def reset(self, script="", actions=""):
        """Archive the previous scenario's files by renaming; nothing is deleted."""
        self.count += 1
        for name in ("support", "log", "release", "script", "actions"):
            path = self.dir / name
            if path.exists() or path.is_symlink():
                path.rename(self.dir / f"{name}.{self.count}")
        (self.dir / "support").mkdir(mode=0o700)
        (self.dir / "log").write_text("")
        (self.dir / "script").write_text(script)
        (self.dir / "actions").write_text(actions)

    def log(self):
        return (self.dir / "log").read_text().splitlines()

    def start(self, *args):
        env = {"PATH": "/usr/bin:/bin", "HOME": str(self.dir / "home"),
               "CFFIXED_USER_HOME": str(self.dir / "home"), "TMPDIR": str(self.dir)}
        (self.dir / "home").mkdir(exist_ok=True)
        return subprocess.Popen([str(self.binary), *args], cwd=self.dir, env=env,
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, text=True, start_new_session=True)

    def finish(self, process, timeout=RUN_TIMEOUT):
        try:
            out, err = process.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.communicate()
            raise AssertionError(f"{self.mode}: fixture app hung")
        try:
            os.killpg(process.pid, 0)
            os.killpg(process.pid, signal.SIGKILL)
            raise AssertionError(f"{self.mode}: a resident process was left behind")
        except ProcessLookupError:
            pass
        require("leak" not in err and "bad free" not in err, f"{self.mode}: memory report: {err}")
        return process.returncode, err

    def run(self, *args, timeout=RUN_TIMEOUT):
        return self.finish(self.start(*args), timeout)

    def wait_log(self, text, process, timeout=60):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if any(text in line for line in self.log()):
                return
            if process.poll() is not None:
                break
            time.sleep(0.1)
        os.killpg(process.pid, signal.SIGKILL)
        process.communicate()
        raise AssertionError(f"{self.mode}: never logged {text!r}")

    def release(self):
        (self.dir / "release").write_text("go")

    def can_lock(self):
        """True when this process can take the lease the way a fresh Gauge would."""
        fd = os.open(self.state / "gauge.lock", os.O_RDWR)
        try:
            fcntl.lockf(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.lockf(fd, fcntl.LOCK_UN)
            return True
        except OSError:
            return False
        finally:
            os.close(fd)


def build(odin, run_dir, label, optimization):
    directory = run_dir / label
    app = directory / "Gauge Finder Fixture.app"
    binary = app / "Contents/MacOS/gauge-finder-fixture"
    binary.parent.mkdir(parents=True)
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "invalid.test.gauge-finder-fixture",
        "CFBundleName": "Gauge Finder Fixture", "CFBundleExecutable": binary.name,
        "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "0",
        "CFBundleVersion": "0", "LSUIElement": True}))
    subprocess.run([odin, "build", str(ROOT / "odin/gauge_app/app"),
                    f"-collection:gekko={ROOT / 'vendor/gekko'}",
                    "-custom-attribute:raven_checked,raven_wrap", f"-o:{optimization}", "-vet",
                    f"-define:GAUGE_FIXTURE_DIR={directory}", f"-out:{binary}"],
                   check=True, timeout=900)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", str(app)],
                   check=True, timeout=60)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(app)], check=True, timeout=60)
    return Fixture(directory, binary, label)


def logs(fix, name):
    """A synthetic usage log whose content is a valid empty-usage line."""
    path = fix.dir / "logs" / name
    path.parent.mkdir(exist_ok=True)
    if not path.exists():
        path.write_text("{}\n")
    return str(path)


def prompts(fix):
    return [line for line in fix.log() if line.startswith(("choose ", "open "))]


def scenario_cancel(fix):
    fix.reset("x")
    code, _ = fix.run()
    require(code == 0, f"{fix.mode}: cancel must exit 0, got {code}")
    require(any("Set up Gauge" in line for line in prompts(fix)), "consent not shown")
    require(not fix.record.exists(), "cancel published a record")
    require(fix.can_lock(), "lease still held after cancel")


def scenario_busy(fix):
    fix.reset("")
    fix.state.mkdir(mode=0o700)
    lock = os.open(fix.state / "gauge.lock", os.O_RDWR | os.O_CREAT, 0o600)
    fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    try:
        code, _ = fix.run()
        require(code == 3, f"{fix.mode}: busy must exit 3, got {code}")
        require(not prompts(fix), "busy launch showed setup")
        require(any("Gauge is already running" in line for line in fix.log()), "no busy notice")
        require(not fix.record.exists(), "busy launch published a record")
    finally:
        fcntl.lockf(lock, fcntl.LOCK_UN)
        os.close(lock)
    fix.reset("x")
    code, _ = fix.run()
    require(code == 0, f"{fix.mode}: a fresh process must acquire after release, got {code}")


def save_script(first, second, limits=None):
    tokens = ["c0", "c0", f"f{first}", "c0", "c1", f"f{second}", "c1"]
    tokens += ["c0", f"f{limits}"] if limits else ["c1"]
    return "|".join(tokens + ["c0"])


def scenario_two_providers_and_reload(fix):
    a, b = logs(fix, "claude.jsonl"), logs(fix, "codex.jsonl")
    sentinel = logs(fix, "unselected.jsonl")
    fix.reset(save_script(a, b), "idle,hold,quit")
    process = fix.start()
    fix.wait_log("hold waiting", process)
    # The worker has run once; a contender must see the lease as busy.
    require(not fix.can_lock(), "lease not held while the worker is alive")
    second = fix.start()
    code2, _ = fix.finish(second)
    require(code2 == 3, f"{fix.mode}: second launch must exit 3, got {code2}")
    fix.release()
    code, _ = fix.finish(process)
    require(code == 0, f"{fix.mode}: setup run exited {code}")
    data = fix.record.read_bytes()
    require(a.encode() in data and b.encode() in data, "record lacks selected paths")
    require(sentinel.encode() not in data and b"rate-limits.json" not in data, "record holds unselected paths")
    require(stat.S_IMODE(fix.record.stat().st_mode) == 0o600, "record is not private")
    require(fix.can_lock(), "lease still held after exit")
    # Reload: no prompts at all.
    code, _ = second_run(fix, "", "idle,quit")
    require(code == 0 and not prompts(fix), f"{fix.mode}: reload prompted or failed ({code})")
    require(fix.record.read_bytes() == data, "reload rewrote the record")


def scenario_limits_and_recovery(fix):
    a, a2, lim = logs(fix, "claude.jsonl"), logs(fix, "claude2.jsonl"), logs(fix, "limits.json")
    fix.reset(save_script(a, logs(fix, "codex.jsonl"), lim), "idle,quit")
    code, _ = fix.run()
    require(code == 0, f"{fix.mode}: limits setup exited {code}")
    require(lim.encode() in fix.record.read_bytes(), "approved limits path not recorded")

    # Stale selection: the log disappears. Cancelling recovery leaves bytes alone.
    held = Path(a + ".moved")
    Path(a).rename(held)
    original = fix.record.read_bytes()
    (fix.dir / "script").write_text("c2")
    (fix.dir / "actions").write_text("")
    (fix.dir / "log").write_text("")
    code, _ = fix.run()
    require(code == 0 and fix.record.read_bytes() == original, "cancelled recovery changed the record")
    require(any("Saved setup is damaged" in line for line in fix.log()), "recovery not offered")

    # Confirmed repair: Start Fresh then pick a replacement.
    (fix.dir / "script").write_text("c1|c0|c0|f" + a2 + "|c1|c1|c0")
    (fix.dir / "actions").write_text("idle,quit")
    (fix.dir / "log").write_text("")
    code, _ = fix.run()
    require(code == 0, f"{fix.mode}: repair exited {code}")
    repaired = fix.record.read_bytes()
    require(a2.encode() in repaired and lim.encode() not in repaired, "repair did not replace the record")

    # Unrecognized data is preserved and explained, not replaced.
    fix.record.write_bytes(b"not a gauge record")
    (fix.dir / "script").write_text("")
    (fix.dir / "actions").write_text("")
    (fix.dir / "log").write_text("")
    code, err = fix.run()
    require(code == 1 and fix.record.read_bytes() == b"not a gauge record", "unrecognized record not preserved")
    require(any("could not start" in line for line in fix.log()), "no failure feedback")


def scenario_callback_failure(fix):
    fix.reset("c0|e")
    code, _ = fix.run()
    require(code == 1 and not fix.record.exists(), f"{fix.mode}: callback failure must exit 1 without a record")
    require(fix.can_lock(), "lease held after a failed setup")


def saved(fix, tag):
    a, b = logs(fix, "claude.jsonl"), logs(fix, "codex.jsonl")
    fix.reset(save_script(a, b), "idle,quit")
    code, _ = fix.run()
    require(code == 0, f"{fix.mode}: {tag} setup exited {code}")
    return fix.record.read_bytes()


def second_run(fix, script, actions):
    (fix.dir / "script").write_text(script)
    (fix.dir / "actions").write_text(actions)
    (fix.dir / "log").write_text("")
    return fix.run()


def scenario_change_sources(fix):
    base = saved(fix, "change")
    # Both input routes reach the dialog; each Save quits and advances the revision.
    code, _ = second_run(fix, "c1|c0", "settings,live,key")
    require(code == 0, f"{fix.mode}: keyboard change exited {code}")
    changed = fix.record.read_bytes()
    require(changed != base and any("Gauge sources saved" in line for line in fix.log()), "keyboard Save did not publish")
    code, _ = second_run(fix, "c1|c0", "settings,live,pointer")
    require(code == 0 and fix.record.read_bytes() != changed, "pointer Save did not publish")
    # Cancel keeps running, changes nothing, and exits only through Quit.
    now = fix.record.read_bytes()
    code, _ = second_run(fix, "x", "settings,live,key,idle,quit")
    require(code == 0 and fix.record.read_bytes() == now, "cancelled change altered the record")
    require(any("Usage logs" in line for line in prompts(fix)), "change dialog not shown")
    # A dialog failure reports and keeps the old selection.
    code, _ = second_run(fix, "e", "settings,live,pointer,idle,quit")
    require(code == 0 and fix.record.read_bytes() == now, "failed change altered the record")
    # The Menu bar page never starts the flow.
    code, _ = second_run(fix, "", "settings,live,page,pointer,idle,quit")
    require(code == 0 and not prompts(fix), "wrong page started source selection")


def scenario_explicit_arguments(fix):
    for args, reason in [(["--refresh", "60"], "State_Dir"), (["--claude", "/none/x.jsonl"], "State_Dir"),
                         (["--unknown"], "Usage")]:
        fix.reset("")
        code, err = fix.run(*args)
        require(code == 2 and f"gauge: invalid arguments ({reason})" in err, f"{args}: exit {code}, {err!r}")
        require(not prompts(fix) and not fix.state.exists(), "invalid explicit arguments reached setup")
    # Valid explicit arguments never prompt and never touch the saved setup.
    a = logs(fix, "explicit.jsonl")
    state = fix.dir / "explicit-state"
    fix.reset("", "idle,quit")
    code, _ = fix.run("--state-dir", str(state), "--claude", a)
    require(code == 0 and not prompts(fix), f"{fix.mode}: explicit launch exited {code}")
    require(not fix.state.exists(), "explicit launch used the automatic state directory")
    require((state / "gauge.lock").exists(), "explicit launch did not use its own lock")


SCENARIOS = (scenario_cancel, scenario_busy, scenario_callback_failure, scenario_two_providers_and_reload,
             scenario_limits_and_recovery, scenario_change_sources, scenario_explicit_arguments)


def main():
    odin = shutil.which("odin")
    require(odin is not None, "odin not found; run through mise")
    base = Path(os.environ.get("RAVEN_RUN_DIR") or raven_paths.output_dir()).resolve()
    run_dir = base / f"finder-{secrets.token_hex(4)}"
    run_dir.mkdir(parents=True)
    for label, optimization in MODES:
        fix = build(odin, run_dir, label, optimization)
        for scenario in SCENARIOS:
            scenario(fix)
            print(f"{label}: {scenario.__name__} ok", flush=True)
    print("Finder fixture applications passed")


if __name__ == "__main__":
    sys.exit(main())
