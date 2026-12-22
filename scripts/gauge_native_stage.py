"""Build and inspect the private macOS stage. Caller owns locking and publication."""
import contextlib
import os
from pathlib import Path
import platform
import plistlib
import stat
import subprocess

from gauge_bundle_metadata import bundle_plist

APP = Path("AI Usage Gauge.app")
CONTENTS = APP / "Contents"
BINARY = CONTENTS / "MacOS/ai-usage-gauge-app"
ICON = CONTENTS / "Resources/AppIcon.icns"
INFO = CONTENTS / "Info.plist"


@contextlib.contextmanager
def relative_to_fd(fd):
    """Only for the single-threaded builder. Never resolve the public link here."""
    saved = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fchdir(fd)
        yield
    finally:
        try:
            os.fchdir(saved)
        finally:
            os.close(saved)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def regular(path):
    entry = path.lstat()
    require(stat.S_ISREG(entry.st_mode) and entry.st_uid == os.geteuid()
            and entry.st_nlink == 1 and entry.st_size > 0, f"invalid file {path}")
    return entry


def check_icon(path):
    regular(path)
    data = path.read_bytes()
    require(data[:4] == b"icns" and int.from_bytes(data[4:8], "big") == len(data)
            and len(data) > 16, "invalid icon header")
    result = subprocess.run(["/usr/bin/sips", "-g", "format", str(path)],
                            capture_output=True, text=True, timeout=30, check=True)
    require("format: icns" in result.stdout.lower(), "unreadable macOS icon")
    return data


def check_binary():
    executable = regular(BINARY)
    require(executable.st_mode & stat.S_IXUSR, "missing executable bit")
    description = subprocess.check_output(
        ["/usr/bin/file", "-b", BINARY], text=True, timeout=30)
    require(f"Mach-O 64-bit executable {platform.machine()}" in description,
            f"not a native Gauge executable: {description.strip()}")


def check_tree(path):
    entry = path.lstat()
    require(stat.S_ISDIR(entry.st_mode) and entry.st_uid == os.geteuid()
            and not entry.st_mode & 0o022, f"invalid directory {path}")
    for child in path.iterdir():
        if stat.S_ISDIR(child.lstat().st_mode):
            check_tree(child)
        else:
            regular(child)


def inspect_bundle(checkout, namespace_stat):
    """Inspect an app relative to the pinned cwd. Never execute a prior build."""
    check_tree(APP)
    expected = bundle_plist(checkout, namespace_stat, APP.lstat())
    actual = plistlib.loads(INFO.read_bytes())
    require(plistlib.dumps(actual) == plistlib.dumps(expected), "bundle identity mismatch")
    check_binary()
    check_icon(ICON)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--verbose=2", APP],
                   timeout=60, check=True)
    identity = subprocess.run(["/usr/bin/codesign", "-dv", "--verbose=4", APP],
                              timeout=30, check=True, capture_output=True, text=True)
    lines = identity.stderr.splitlines()
    require("Signature=adhoc" in lines and
            "Identifier=" + expected["CFBundleIdentifier"] in lines, "wrong code signature")


def assemble(checkout, namespace_stat, stage_fd, compiler):
    """Create and probe a fresh app in an existing, empty private stage."""
    require(checkout.is_absolute() and os.path.isabs(compiler), "expected absolute build inputs")
    source_icon = check_icon(checkout / "Resources/AppIcon.icns")
    with relative_to_fd(stage_fd):
        APP.mkdir()
        BINARY.parent.mkdir(parents=True)
        ICON.parent.mkdir()
        ICON.write_bytes(source_icon)
        INFO.write_bytes(plistlib.dumps(bundle_plist(checkout, namespace_stat, APP.lstat())))
        subprocess.run([compiler, "build", checkout / "odin/gauge_app/app",
                        f"-collection:gekko={checkout / 'vendor/gekko'}",
                        "-custom-attribute:raven_checked,raven_wrap", "-o:speed",
                        f"-out:{BINARY}"],
                       check=True, timeout=600)
        check_tree(APP)
        check_binary()
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", APP],
                       timeout=60, check=True)
        inspect_bundle(checkout, namespace_stat)
        require(ICON.read_bytes() == source_icon, "packaged icon differs from source")
        for args, reason in [(["--refresh", "60"], "State_Dir"), (["--claude", "/nonexistent/usage.jsonl"], "State_Dir"),
                          (["--unknown"], "Usage")]:
            result = subprocess.run([f"./{BINARY}", *args], timeout=30, capture_output=True, text=True)
            require(result.returncode == 2 and
                    f"gauge: invalid arguments ({reason})" in result.stderr,
                    f"invalid-argument check failed for {args}: exit {result.returncode}")
