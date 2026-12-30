"""Build a local, ad-hoc signed macOS Gauge using the checkout's Raven directory."""
import ctypes
from contextlib import ExitStack
import fcntl
import os
from pathlib import Path
import secrets
import shutil
import stat
import subprocess
import sys

from gauge_bundle_paths import open_directory_chain, require_private_directory
import raven_paths
from gauge_native_stage import APP, assemble, inspect_bundle, relative_to_fd, require

PROJECT = Path(__file__).resolve().parents[1]
RAVEN = raven_paths.RAVEN

DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
NAMESPACE = "gauge-bundle"
LOCK = "build.lock"


def held(stack, fd):
    stack.callback(os.close, fd)
    return fd


def entry(parent, name):
    try:
        return os.stat(name, dir_fd=parent, follow_symlinks=False)
    except FileNotFoundError:
        return None


def ensure_dir(parent, name):
    try:
        os.mkdir(name, 0o700, dir_fd=parent)
    except FileExistsError:
        pass
    return os.open(name, DIR_FLAGS, dir_fd=parent)


def raven_build_path(project):
    result = subprocess.run([str(RAVEN), "builds", "path", "--project", str(project)],
                            capture_output=True, text=True, timeout=1800)
    require(result.returncode == 0, result.stderr.strip() or "raven builds path failed")
    path = Path(result.stdout.removesuffix("\n"))
    require(path.is_absolute(), "Raven returned a nonabsolute output path")
    return path


def raven_home(project):
    try:
        return raven_paths.output_dir(project, RAVEN)
    except RuntimeError as error:
        raise ValueError(str(error)) from error


def output(stack):
    target = raven_build_path(PROJECT)
    for name in (".raven", "_apalache-out"):
        require(not target.is_relative_to(PROJECT / name), "recursive output directory")
    require(raven_home(PROJECT) == target,
            f"Raven output conflicts with expected output {target}; "
            "run raven builds unlink or raven builds migrate")
    fd = held(stack, open_directory_chain(str(target)))
    require_private_directory(fd)
    require(os.path.samestat(os.stat(target), os.fstat(fd)), "Raven destination changed")
    return target, fd


def exchange(stage, namespace, replace):
    # Darwin stdio.h, RENAME_SWAP for replacement and RENAME_EXCL for first build.
    rename = ctypes.CDLL(None, use_errno=True).renameatx_np
    rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    name = os.fsencode(APP)
    if rename(stage, name, namespace, name, 2 if replace else 4):
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))


def build():
    compiler = shutil.which("odin")
    require(compiler, "Odin is unavailable")
    compiler = os.path.abspath(compiler)
    with ExitStack() as stack:
        target, root = output(stack)
        ns = held(stack, ensure_dir(root, NAMESPACE))
        owner = require_private_directory(ns)
        require(stat.S_IMODE(owner.st_mode) == 0o700, "expected private bundle directory")
        lock = held(stack, os.open(LOCK, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK,
                                   0o600, dir_fd=ns))
        info = os.fstat(lock)
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.geteuid() and
                info.st_nlink == 1 and stat.S_IMODE(info.st_mode) == 0o600, "invalid build lock")
        fcntl.flock(lock, fcntl.LOCK_EX)
        require(os.path.samestat(info, entry(ns, LOCK)), "build lock changed")
        previous = entry(ns, APP)
        if previous is not None:
            old = held(stack, os.open(APP, DIR_FLAGS, dir_fd=ns))
            require(os.path.samestat(previous, os.fstat(old)), "prior app changed")
            with relative_to_fd(ns):
                inspect_bundle(PROJECT, owner)
        name = ".stage-" + secrets.token_hex(12)
        os.mkdir(name, 0o700, dir_fd=ns)
        stage = held(stack, os.open(name, DIR_FLAGS, dir_fd=ns))
        committed = False
        try:
            assemble(PROJECT, owner, stage, compiler)
            public = target / NAMESPACE
            require(os.path.samestat(public.stat(), owner) and
                    os.path.samestat(entry(ns, LOCK), info) and os.fstat(lock).st_nlink == 1,
                    "bundle namespace or lock changed")
            if previous is not None:
                require(os.path.samestat(entry(ns, APP), previous), "prior bundle replaced")
            exchange(stage, ns, previous is not None)
            committed = True
        finally:
            try:
                if not os.path.samestat(os.fstat(stage), entry(ns, name)):
                    raise OSError("stage changed")
                shutil.rmtree(name, dir_fd=ns)
            except OSError as error:
                if not committed:
                    raise
                print(f"Warning: cleanup after publication failed: {error}", file=sys.stderr)
        return public / APP


if __name__ == "__main__":
    print(build())
