"""Short-lived leases and atomic metadata for tool-owned local state."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import stat
import tempfile


class Busy(RuntimeError):
    """The resource already has an owner."""


class UnsafePath(ValueError):
    """A path does not match the local state layout."""


def plain(path: Path, *, directory=False):
    """Refuse links, reparse points, pipes and aliased records."""
    try:
        meta = path.lstat()
    except FileNotFoundError:
        return False
    if (getattr(meta, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT
            or not (stat.S_ISDIR(meta.st_mode) if directory else
                    stat.S_ISREG(meta.st_mode) and meta.st_nlink == 1)):
        raise UnsafePath("Expected a regular local tool entry.")
    return True


def _unique_record(fields):
    record = dict(fields)
    if len(record) != len(fields):
        raise UnsafePath
    return record


def read_record(path, limit=512 * 1024):
    """Reject oversized or ambiguous metadata before making an ownership decision."""
    if not plain(path):
        raise UnsafePath
    with path.open("rb") as source:
        data = source.read(limit + 1)
    if len(data) > limit:
        raise UnsafePath
    return json.loads(data, object_pairs_hook=_unique_record)


def directory(root: Path, *names: str) -> Path:
    for name in names:
        if name in ("", ".", "..") or Path(name).name != name or ":" in name:
            raise UnsafePath("Expected one directory name.")
        root = root / name
        root.mkdir(mode=0o700, exist_ok=True)
        plain(root, directory=True)
    return root


@contextmanager
def lease(path: Path):
    plain(path)
    with path.open("a+b") as handle:
        handle.seek(0)
        try:
            if os.name == "nt":
                import msvcrt
                msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as error:
            raise Busy("Another process owns this development resource.") from error
        # Closing the descriptor also releases the lease after a failed command.
        yield


def atomic_record(path: Path, record: dict):
    atomic_bytes(path, json.dumps(record, sort_keys=True).encode("utf-8"))


def atomic_bytes(path: Path, *chunks: bytes):
    """Publish a complete file inside a guarded parent under the caller's lease."""
    plain(path)
    with tempfile.NamedTemporaryFile(
        mode="wb", dir=path.parent, delete=False,
    ) as stream:
        temporary = Path(stream.name)
        try:
            for chunk in chunks:
                stream.write(chunk)
            stream.flush()
            os.fsync(stream.fileno())
        except BaseException:
            stream.close()
            temporary.unlink(missing_ok=True)
            raise
    try:
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)
