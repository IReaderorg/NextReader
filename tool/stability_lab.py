"""Run only selected build products, with a new private library and ephemeral loopback server."""

from contextlib import contextmanager
import http.client
import json
import os
from pathlib import Path
import queue
import re
import secrets
import shutil
import stat
import subprocess
import sys
import threading
import time

from measure_startup import assigned_port
from owned_files import plain


class CheckFailed(Exception):
    """Fixed check name only. Never include a path, response or command."""


def guard(condition, code):
    if not condition:
        raise CheckFailed(code)


def programs(root, target, release):
    if target == "engine":
        parts = ("engine", "target")
    else:
        guard(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,40}-target", target), "target")
        parts = (".local", target)
    folder = root
    for part in (*parts, "release" if release else "debug"):
        folder /= part
        guard(plain(folder, directory=True), "build")
    names = ("nextreader", "nextreader-server")
    binaries = tuple(folder / (name + (".exe" if os.name == "nt" else "")) for name in names)
    for binary in binaries:
        # Cargo can hard-link binaries into its output directory. We never modify them.
        info = binary.lstat()
        guard(stat.S_ISREG(info.st_mode) and 0 < info.st_size <= 512 * 1024**2
              and not getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT,
              "build")
    return binaries


def resident_bytes(child):
    """Only sample the server we launched. Missing samples stay missing."""
    try:
        if os.name == "nt":
            import ctypes as c

            class Counters(c.Structure):
                _fields_ = [("size", c.c_uint32), ("faults", c.c_uint32),
                            ("peak", c.c_size_t), ("working", c.c_size_t),
                            ("rest", c.c_size_t * 6)]

            counters = Counters()
            size = counters.size = c.sizeof(counters)
            handle = c.c_void_p(int(child._handle))
            if c.windll.kernel32.K32GetProcessMemoryInfo(handle, c.byref(counters), size):
                return counters.working
        elif sys.platform == "linux" and child.poll() is None:
            with Path(f"/proc/{child.pid}/statm").open("rb") as stream:
                return int(stream.read(256).split()[1]) * os.sysconf("SC_PAGE_SIZE")
    except (OSError, ValueError, IndexError, AttributeError):
        pass
    return None


class Lab:
    def __init__(self, work, binaries, seconds, report):
        self.work = work
        self.cli, self.host = binaries
        self.report = report
        self.deadline = time.monotonic() + seconds
        self.data = work / "library"
        self.data.mkdir(mode=0o700)
        self.child = None
        (work / "empty").mkdir(mode=0o700)
        (work / "empty/index.html").write_bytes(b"<!doctype html>")
        self.env = {name: os.environ[name] for name in ("SYSTEMROOT", "WINDIR") if name in os.environ}
        for name in ("HOME", "USERPROFILE", "XDG_DATA_HOME",
                     "TMP", "TEMP", "TMPDIR"):
            self.env[name] = str(work)
        # Windows checks the roaming application support directory before allowing
        # terminal access. Give the empty synthetic account both known directories.
        for key, name in (("APPDATA", "Roaming"), ("LOCALAPPDATA", "Local")):
            folder = work / "AppData" / name
            folder.mkdir(mode=0o700, parents=True)
            self.env[key] = str(folder)
        self.env.update(NEXTREADER_DEV_HOME=str(work / "development"),
                        NEXTREADER_DATA_DIR=str(work / "unused"))

    def budget(self, cap=10):
        left = self.deadline - time.monotonic()
        guard(left > 0, "deadline")
        guard(shutil.disk_usage(self.work).free >= 128 * 1024**2, "disk")
        return min(cap, left)

    def usage(self):
        size = 0
        count = 0
        for parent, directories, files in os.walk(self.work):
            for name in (*directories, *files):
                path = Path(parent) / name
                count += 1
                guard(count <= 512 and plain(path, directory=name in directories), "layout")
                size += path.stat().st_size
                guard(size <= 32 * 1024**2, "disk")
        self.report["maxSampledDiskBytes"] = max(self.report.get("maxSampledDiskBytes", 0), size)
        guard(not (self.work / "unused").exists(), "isolation")

    def output(self, child, *, announcement=False):
        # The server stays alive after its first line. CLI commands close stdout.
        # Read on a separate thread because Windows pipes do not support select().
        limit = 128 if announcement else 64 * 1024
        read = child.stdout.readline if announcement else child.stdout.read
        result = queue.SimpleQueue()
        timeout = self.budget()
        def collect():
            try:
                result.put(read(limit + 1))
            except (OSError, ValueError):
                result.put(b"")

        threading.Thread(target=collect, daemon=True).start()
        try:
            data = result.get(timeout=timeout)
        except queue.Empty as error:
            raise TimeoutError from error
        guard(0 < len(data) <= limit, "output")
        return data

    def launch(self, argv, env):
        self.budget()
        return subprocess.Popen(argv, cwd=self.work, env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, shell=False,
                                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))

    @contextmanager
    def server(self):
        key = secrets.token_hex(32)
        env = dict(self.env, NEXTREADER_SERVED_WORKSPACE=key)
        argv = [self.host, "--headless", "--no-webview", "--bind", "127.0.0.1:0",
                "--data-dir", self.data, "--web-root", self.work / "empty"]
        with self.launch(argv, env) as child:
            self.child = child
            self.interrupted = False
            try:
                self.port = assigned_port(self.output(child, announcement=True).decode("ascii"))
                self.expected = f"{self.port}:{key}"
                guard(self.call("doctor")["mode"] == "server", "identity")
                self.report["serverStarts"] += 1
                yield
            finally:
                unexpected = child.poll() is not None and not self.interrupted
                if child.poll() is None:
                    child.kill()
                child.wait(timeout=5)
                self.child = None
                if unexpected:
                    self.report["unexpectedServerExits"] += 1
                    raise CheckFailed("serverExit")

    def alive(self):
        guard(self.child.poll() is None, "serverExit")

    def interrupt(self):
        self.alive()
        self.interrupted = True
        self.child.kill()
        self.child.wait(timeout=5)
        self.report["forcedStops"] += 1

    @contextmanager
    def command(self, *args):
        env = self.env
        if self.child:
            self.alive()
            env = dict(env, NEXTREADER_EXPECT_WORKSPACE=self.expected)
        argv = [self.cli, "--json", "--data-dir", self.data, "--page-size", "128",
                "--mode", "server" if self.child else "local", *args]
        with self.launch(argv, env) as child:
            try:
                yield child
            finally:
                if child.poll() is None:
                    child.kill()
                child.wait(timeout=5)

    def result(self, child, *, failed=False):
        data = self.output(child)
        status = child.wait(timeout=self.budget())
        guard(0 <= status <= 130, "cliExit")
        response = json.loads(data)
        guard(response["version"] == 1 and response["ok"] is (not failed)
              and (status == 0) is (not failed), "cliStatus")
        return response["error" if failed else "result"]

    def call(self, *args):
        with self.command(*args) as child:
            return self.result(child)

    def rpc(self, method, **params):
        self.alive()
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=self.budget())
        try:
            body = json.dumps({"method": method, "params": params}).encode()
            conn.request("POST", "/rpc", body, {"Content-Type": "application/json"})
            reply = conn.getresponse()
            raw = reply.read(64 * 1024 + 1)
            guard(reply.status == 200 and len(raw) <= 64 * 1024, "readerHttp")
            result = json.loads(raw)
            guard(result["ok"] is True, "readerRpc")
            return result["result"]
        finally:
            conn.close()
