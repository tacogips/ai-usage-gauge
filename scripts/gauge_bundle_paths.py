"""Descriptor-based directory primitives for gauge bundle publication."""
import os
import stat


def open_directory_chain(path):
    """Open an absolute directory without following any path-component links.

    The caller owns the returned descriptor. Existing ancestors must exist.
    """
    if not os.path.isabs(path):
        raise ValueError("directory path must be absolute")
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open(os.path.sep, flags)
    try:
        for part in path.split(os.path.sep):
            if not part:
                continue
            if part in ('.', '..'):
                raise ValueError("noncanonical directory path")
            next_fd = os.open(part, flags, dir_fd=fd)
            os.close(fd)
            fd = next_fd
        return fd
    except BaseException:
        os.close(fd)
        raise


def require_private_directory(fd):
    """Reject directories writable by other users or owned by another UID."""
    info = os.fstat(fd)
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o022:
        raise ValueError("output directory must be owned and not group/other writable")
    return info
