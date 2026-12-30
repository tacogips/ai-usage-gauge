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
import tomllib

from gauge_bundle_paths import open_directory_chain, require_private_directory
from gauge_native_stage import APP, assemble, inspect_bundle, relative_to_fd, require

PROJECT = Path(__file__).resolve().parents[1]
RAVEN = PROJECT / "bin/raven"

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


def configured_dir(project):
    result = subprocess.run([RAVEN, "builds", "path", "--project", project], check=True,
                            text=True, stdout=subprocess.PIPE)
    target = Path(result.stdout.removesuffix("\n"))
    require(target.is_absolute(), "invalid Raven build path")
    return target


def explicit_build_policy():
    if os.environ.get("RAVEN_BUILD_ROOT"):
        return True
    root = os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config"
    config = Path(root) / "raven/config.toml"
    if not config.is_file():
        return False
    with config.open("rb") as stream:
        policy = tomllib.load(stream).get("build", {})
    require(isinstance(policy, dict), "expected a [build] table")
    return "build-dir" in policy


def output(stack, project_fd):
    explicit = explicit_build_policy()
    target = configured_dir(PROJECT)
    raven = entry(project_fd, ".raven")
    blocked = [entry(project_fd, "_apalache-out"), raven]
    for name in (".raven", "_apalache-out"):
        require(not target.is_relative_to(PROJECT / name), "recursive output directory")
    if explicit and raven is not None and not (
            stat.S_ISLNK(raven.st_mode) and os.readlink(".raven", dir_fd=project_fd) == str(target)):
        if stat.S_ISLNK(raven.st_mode):
            actual = f"symlink to {os.readlink('.raven', dir_fd=project_fd)}"
        else:
            actual = "directory" if stat.S_ISDIR(raven.st_mode) else "file"
        raise ValueError(f"{PROJECT / '.raven'} ({actual}) conflicts with expected output {target}. "
                         "Inspect with raven home and raven builds path, then use raven builds migrate.")
    if raven is not None and stat.S_ISDIR(raven.st_mode):
        fd = held(stack, os.open(".raven", DIR_FLAGS, dir_fd=project_fd))
        require_private_directory(fd)
        return fd
    if raven is not None:
        require(stat.S_ISLNK(raven.st_mode) and
                os.readlink(".raven", dir_fd=project_fd) == str(target), "unexpected Raven link")
        fd = held(stack, open_directory_chain(str(target)))
    else:
        parent = held(stack, os.open("/", DIR_FLAGS))
        for name in target.parts[1:]:
            if os.path.samestat(os.fstat(parent), os.fstat(project_fd)):
                require(name.casefold() not in (".raven", "_apalache-out"), "recursive output")
            parent = held(stack, ensure_dir(parent, name))
            require(not any(i and os.path.samestat(i, os.fstat(parent)) for i in blocked),
                    "recursive output alias")
        fd = parent
        require_private_directory(fd)
        try:
            os.symlink(str(target), ".raven", dir_fd=project_fd)
        except FileExistsError:
            pass
    require_private_directory(fd)
    require(os.readlink(".raven", dir_fd=project_fd) == str(target), "Raven link changed")
    require(os.path.samestat(os.stat(".raven", dir_fd=project_fd), os.fstat(fd)),
            "Raven destination changed")
    return fd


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
        checkout = held(stack, open_directory_chain(str(PROJECT)))
        root = output(stack, checkout)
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
            public = PROJECT / ".raven" / NAMESPACE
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
