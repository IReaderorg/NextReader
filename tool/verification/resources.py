"""Resource policy for the fixed, reviewed verification commands."""
from contextlib import contextmanager, ExitStack
from dataclasses import dataclass
import os
from pathlib import Path
import shutil
import sys

from owned_files import Busy, directory, lease

_MIB = 1024 * 1024
_CARGO = frozenset(("rust.test", "rust.clippy", "server.test", "sources.test",
                    "sdk.test", "source-cli.test", "cli.test", "server.build", "web.lan"))
_FLUTTER = frozenset(("flutter.pub", "flutter.format", "flutter.analyze", "flutter.test",
                      "web.build", "windows.package", "native.windows"))
_ANDROID = frozenset(("android.build", "android.unit", "android.package", "native.android"))
_READ_ONLY = frozenset(("tooling.verification", "tooling.architecture", "contracts.models", "contracts.audit",
                        "l10n.test", "l10n.check", "architecture", "rust.format"))
_LOCKS = ("cargo", "fixture", "flutter", "device")


def groups(key: str) -> tuple[str, ...]:
    """Host tests and the server use Cargo's debug artifacts. The Flutter
    hook can inherit the same target root, but builds release by target triple.
    Serialize all Flutter writers. Keep release benchmarks exclusive.
    """
    if key in _READ_ONLY:
        return ()
    if key == "rust.fixture":
        return ("fixture",)
    if key in _CARGO:
        # Never replace the compiled module during WASM execution.
        return ("cargo", "fixture") if key.endswith(".test") else ("cargo",)
    if key in _FLUTTER:
        return ("flutter",)
    if key in _ANDROID:
        return ("flutter", "device") if key == "native.android" else ("flutter",)
    # A benchmark must be quiet. Any new command requires an explicit review.
    return ("exclusive",)


@contextmanager
def reserve(root, names):
    """Cooperate across invocations in the same checkout. No partial waits."""
    if not names:
        yield True
        return
    folder = directory(root, ".local", "verification", "locks")
    owned = _LOCKS if "exclusive" in names else sorted(set(names))
    with ExitStack() as stack:
        try:
            for name in owned:
                if name not in _LOCKS:
                    raise ValueError("Unknown verification resource.")
                stack.enter_context(lease(folder / (name + ".lock")))
        except Busy:
            stack.close()
            yield False
        else:
            yield True


def _memory_mib():
    if os.name == "nt":
        import ctypes
        class Memory(ctypes.Structure):
            _fields_ = [("length", ctypes.c_uint32), ("load", ctypes.c_uint32),
                        ("total", ctypes.c_uint64), ("available", ctypes.c_uint64),
                        ("other", ctypes.c_uint64 * 5)]
        record = Memory()
        record.length = ctypes.sizeof(record)
        if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(record)):
            return record.available // _MIB
    elif sys.platform.startswith("linux"):
        # Respect cgroup memory limits even on a large CI host.
        fields = Path("/proc/meminfo").read_text().splitlines()
        available = next(int(line.split()[1]) // 1024 for line in fields
                         if line.startswith("MemAvailable:"))
        cgroup = Path("/sys/fs/cgroup")
        if (cgroup / "memory.max").is_file():
            limit = (cgroup / "memory.max").read_text().strip()
            if limit != "max":
                used = int((cgroup / "memory.current").read_text())
                available = min(available, max(0, int(limit) - used) // _MIB)
        return available
    elif "SC_AVPHYS_PAGES" in os.sysconf_names:
        return os.sysconf("SC_AVPHYS_PAGES") * os.sysconf("SC_PAGE_SIZE") // _MIB
    return None


def _disk_mib(root):
    volumes = [root]
    if os.environ.get("CARGO_TARGET_DIR"):
        target = root / "engine" / os.environ["CARGO_TARGET_DIR"]
        while not target.exists() and target != target.parent:
            target = target.parent
        volumes.append(target)
    return min(shutil.disk_usage(path).free // _MIB for path in volumes)


@dataclass(frozen=True)
class Budget:
    threads: int
    memory_mib: int | None
    disk_mib: int | None

    @classmethod
    def measure(cls, root):
        def read(counter):
            try:
                return counter()
            except (OSError, ValueError, StopIteration, IndexError, AttributeError):
                return None
        threads = read(getattr(os, "process_cpu_count", os.cpu_count)) or 1
        return cls(threads, read(_memory_mib), read(lambda: _disk_mib(root)))

    def capacity(self, requested):
        # Cargo and the widget runner are already internally parallel. Leave
        # room for the editor, a warm server, device and compiler link steps.
        memory, disk = self.memory_mib or 0, self.disk_mib or 0
        if self.threads >= 8 and memory >= 10240 and disk >= 12288:
            ceiling = 3
        elif self.threads >= 4 and memory >= 5120 and disk >= 5120:
            ceiling = 2
        else:
            ceiling = 1
        return min(ceiling, requested or 3)

    def describe(self, requested):
        return {"requested": requested, "jobs": self.capacity(requested),
                "threads": self.threads, "availableMemoryMiB": self.memory_mib,
                "freeDiskMiB": self.disk_mib}
