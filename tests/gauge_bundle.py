#!/usr/bin/env python3
"""Offline checks for the locally built developer bundle; never start its GUI."""
import fcntl
import os
import signal
from pathlib import Path
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
import raven_paths
from gauge_native_stage import APP, BINARY, ICON, inspect_bundle, relative_to_fd, require


def main():
    subprocess.run([sys.executable, '-B', str(ROOT / 'scripts/gauge_bundle.py')], check=True, timeout=900)
    namespace = raven_paths.output_dir() / "gauge-bundle"
    fd = os.open(namespace, os.O_RDONLY | os.O_DIRECTORY)
    try:
        lock = os.open('build.lock', os.O_RDONLY | os.O_NOFOLLOW, dir_fd=fd)
        try:
            fcntl.flock(lock, fcntl.LOCK_SH)
        except BaseException:
            os.close(lock)
            raise
        with os.fdopen(lock, 'rb'), relative_to_fd(fd):
            inspect_bundle(ROOT, os.fstat(fd))
            require(ICON.read_bytes() == (ROOT / 'Resources/AppIcon.icns').read_bytes(), 'icon mismatch')
            for args, reason in [(['--refresh', '60'], 'State_Dir'), (['--claude', '/nonexistent/usage.jsonl'], 'State_Dir'),
                              (['--unknown'], 'Usage')]:
                result = subprocess.run([f'./{BINARY}', *args], capture_output=True, text=True, timeout=30)
                require(result.returncode == 2 and f'gauge: invalid arguments ({reason})' in result.stderr,
                        f'argument probe failed: {args}, status {result.returncode}')
    finally:
        os.close(fd)
    # Use disposable namespaces for fault injection. No other builder can
    # replace the reference app while a preservation assertion is running.
    for script in ('test_gauge_bundle_workflow.py', 'test_gauge_bundle_paths.py',
                   'test_gauge_output.py', 'test_gauge_publication.py'):
        process = subprocess.Popen([sys.executable, '-B', str(ROOT / 'tests' / script), '-v'],
                                   start_new_session=True)
        try:
            status = process.wait(timeout=2400)
        except BaseException:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
            raise
        if status:
            raise subprocess.CalledProcessError(status, process.args)
    print('Bundle validation and failed-compiler preservation passed')


if __name__ == '__main__':
    main()
