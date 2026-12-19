"""Interrupt a real profile reset. Requires an explicitly selected CLI build."""

import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import threading


def _interrupt(child):
    if os.name == "nt":
        # Ctrl+C broadcasts to a console on Windows. Ctrl+Break selects a
        # single process group and exercises the same installed console handler.
        import ctypes
        if not ctypes.windll.kernel32.GenerateConsoleCtrlEvent(signal.CTRL_BREAK_EVENT, child.pid):
            raise OSError("Could not signal the test-only process group")
    else:
        child.send_signal(signal.SIGINT)


def _probe(binary):
    with tempfile.TemporaryDirectory(prefix="nextreader-cancel-") as work:
        root = Path(work)
        env = dict(os.environ, NEXTREADER_DATA_DIR=str(root / "ordinary"),
                   NEXTREADER_DEV_HOME=str(root / "dev"))
        cmd = [binary, "--json", "dev", "profile"]

        def run(*args, expected=0):
            proc = subprocess.run([*cmd, *args], env=env, cwd=work, capture_output=True, timeout=30)
            if proc.returncode != expected:
                raise RuntimeError("Unexpected CLI exit during cancellation check")
            return json.loads(proc.stdout)

        run("create", "probe", "--books", "2")
        before = run("inspect", "probe")["result"]
        flags = subprocess.CREATE_NEW_PROCESS_GROUP if os.name == "nt" else 0
        args = [*cmd, "reset", "probe", "--yes", "--preset", "large"]
        with subprocess.Popen(args, env=env, cwd=work, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, creationflags=flags) as child:
            ready = threading.Event()

            def watch():
                for line in child.stderr:
                    if b"fixtureSeed" in line:
                        ready.set()

            monitor = threading.Thread(target=watch, daemon=True)
            monitor.start()
            try:
                if not ready.wait(15) or child.poll() is not None:
                    raise RuntimeError("Profile reset did not signal fixture preparation")
                _interrupt(child)
                status = child.wait(10)
                monitor.join(2)
                if status != 130 or json.load(child.stdout)["error"]["code"] != "interrupted":
                    raise RuntimeError("Unexpected cancellation contract")
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait()
                monitor.join(2)
        timed = run("reset", "probe", "--yes", "--preset", "large", "--timeout", "1ms", expected=124)
        if timed["error"]["code"] != "timeout":
            raise RuntimeError("Expected a timeout")
        if run("inspect", "probe")["result"] != before or (root / "ordinary").exists():
            raise RuntimeError("Interrupted generation changed the active library")
        run("reset", "probe", "--yes", "--preset", "empty")
        print("CLI interruption, deadline, rollback, profile isolation and retry passed")


def main():
    binary = Path(sys.argv[1]).resolve(strict=True)
    if os.name == "nt" and "--console" not in sys.argv:
        # Hosted CI can start without a console. Give the probe a private
        # hidden console so the test cannot signal any development process.
        startup = subprocess.STARTUPINFO()
        startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
        startup.wShowWindow = subprocess.SW_HIDE
        return subprocess.run([sys.executable, "-B", __file__, binary, "--console"],
                              creationflags=subprocess.CREATE_NEW_CONSOLE, startupinfo=startup,
                              stdout=sys.stdout, stderr=sys.stderr, timeout=75).returncode
    _probe(binary)
    return 0


if __name__ == "__main__":
    sys.exit(main())
