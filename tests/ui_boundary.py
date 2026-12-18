"""Enforce the application/framework split for all Gauge code, including examples."""
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
NATIVE = re.compile(
    r'\b(?:MTL|NSStatusBar|NSStatusItem|NSMenu)\b|darwin/(?:Metal\w*|AppKit)\b|'
    r'gekko[/:]metal\b|metal_stdlib|->\s*(?:commandBuffer|drawPrimitives\w*|'
    r'renderCommandEncoder\w*|setVertex\w*|setFragment\w*|endEncoding|statusItemWithLength)\b'
)


def check(root):
    for directory in ("odin", "tests", "bench", "examples"):
        for path in (root / directory).rglob("*"):
            if path.suffix == ".metal" or (path.suffix == ".odin" and NATIVE.search(path.read_text())):
                raise ValueError(f"{path.relative_to(root)} must use Gekko for native UI and rendering")


if __name__ == "__main__":
    check(ROOT)
    # Compiler dependency reports also catch indirect imports through other packages.
    subprocess.run([
        sys.executable, "-B", ".agents/skills/odin-package-design/scripts/deps.py",
        "odin/usage_windows", "--attribute", "raven_checked", "--attribute", "raven_wrap",
        "--forbid", "vendor/gekko",
    ], cwd=ROOT, check=True)

    # The windowed example is a production consumer. Trace decoders belong
    # only in tests and dedicated replay executables.
    example = "odin/dashboard_scene/example"
    if (ROOT / example / "main.odin").is_file():
        subprocess.run([
            sys.executable, "-B", ".agents/skills/odin-package-design/scripts/deps.py",
            example, "--attribute", "raven_checked", "--attribute", "raven_wrap",
            "--forbid", "quint-odin", "--forbid", "vendor/raven/quint-odin", "--forbid", "odin/dashboard_scene/replay",
        ], cwd=ROOT, check=True)
