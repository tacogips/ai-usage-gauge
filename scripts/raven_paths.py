"""Locate this checkout's Raven executable and output directory."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RAVEN = ROOT / "bin/raven"


def output_dir(project=ROOT, raven=RAVEN):
    """Create and return Raven's output directory, or raise RuntimeError."""
    try:
        result = subprocess.run(
            [str(raven), "home", "--create", "--project", str(project)],
            capture_output=True, text=True, timeout=1800,
        )
    except OSError as error:
        raise RuntimeError(f"cannot start {raven}; run mise run build:cli") from error
    except subprocess.TimeoutExpired as error:
        raise RuntimeError("raven home timed out") from error
    path = Path(result.stdout.removesuffix("\n"))
    if result.returncode or not path.is_absolute():
        raise RuntimeError(result.stderr.strip() or "raven home returned no absolute path")
    return path


def run_dir(prefix):
    """Create a private directory owned by the caller."""
    return Path(tempfile.mkdtemp(prefix=prefix + ".", dir=output_dir()))


if __name__ == "__main__":
    print(output_dir())
