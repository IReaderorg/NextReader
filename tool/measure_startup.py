"""Measure a fresh local server process and its first synthetic SQLite library."""
import argparse
import http.client
import json
from pathlib import Path
import platform
import queue
import re
import statistics
import subprocess
import tempfile
import threading
import time


def assigned_port(line: str) -> int:
    match = re.fullmatch(
        r"(?:Omnira|NextReader) server listening on http://127\.0\.0\.1:([1-9][0-9]{0,4})",
        line.rstrip("\r\n"),
    )
    if not match or int(match[1]) > 65535:
        raise ValueError("Missing local process announcement")
    return int(match[1])


def require_empty(data):
    if not isinstance(data, dict) or data.get("ok") is not True or data.get("result") != []:
        raise ValueError("Expected an empty synthetic library")


def list_books(port):
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    try:
        client.request(
            "POST", "/rpc", b'{"method":"list_books","params":{}}',
            {"Content-Type": "application/json"},
        )
        with client.getresponse() as response:
            if response.status != 200:
                raise ValueError("Server rejected the synthetic probe")
            require_empty(json.loads(response.read(1024)))
    finally:
        client.close()


def sample(binary: Path) -> dict:
    executable = binary.resolve(strict=True)
    clock = time.perf_counter_ns
    started = clock()
    with tempfile.TemporaryDirectory(prefix="nextreader-startup-") as work:
        # Windows release builds use the GUI subsystem. Capture the explicit
        # --no-webview child pipe and never attach to an existing listener.
        launch = clock()
        proc = subprocess.Popen(
            [str(executable), "--headless", "--no-webview", "--bind", "127.0.0.1:0",
             "--data-dir", work],
            cwd=work, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        try:
            lines = queue.Queue(maxsize=1)
            reader = threading.Thread(
                target=lambda: lines.put(proc.stdout.readline(128)), daemon=True
            )
            reader.start()
            port = assigned_port(lines.get(timeout=10).decode("ascii"))
            ready = clock()
            list_books(port)
            opened = clock()
            if not (Path(work) / "library.sqlite3").is_file():
                raise ValueError("Synthetic library missing")
            warm = clock()
            list_books(port)
            end = clock()
            return {
                "temporaryRootMs": (launch - started) / 1e6,
                "processToListenMs": (ready - launch) / 1e6,
                "firstListAndInitMs": (opened - ready) / 1e6,
                "warmListMs": (end - warm) / 1e6,
                "launchToFirstResultMs": (opened - launch) / 1e6,
            }
        finally:
            if proc.poll() is None:
                proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)
            proc.stdout.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--repeat", type=int, default=5)
    options = parser.parse_args()
    if not 1 <= options.repeat <= 100:
        parser.error("--repeat must be between 1 and 100")
    try:
        samples = [sample(options.binary) for _ in range(options.repeat)]
    except (OSError, ValueError, http.client.HTTPException, queue.Empty, subprocess.TimeoutExpired):
        parser.exit(1, "Local startup probe failed. Check the headless server build.\n")
    print(json.dumps({
        "version": 1,
        "workload": "emptyLibraryHttp",
        "os": platform.system(),
        "arch": platform.machine(),
        "binaryBytes": options.binary.stat().st_size,
        "median": {key: statistics.median(row[key] for row in samples) for key in samples[0]},
        "samples": samples,
    }))


if __name__ == "__main__":
    main()
