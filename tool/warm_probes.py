"""Read-only probes for already reserved developer resources. Never enumerate devices or tabs."""
import http.client
import json
import os
import re
import socket
import subprocess
import time

from owned_files import plain


def cli(binary, worker, command, expected=None):
    # Keep the platform and library-root settings used by the CLI overlap guard.
    # A health inspection needs no inherited credentials or provider settings.
    env = {key: os.environ[key] for key in ("SYSTEMROOT", "WINDIR", "HOME", "APPDATA",
           "XDG_DATA_HOME", "NEXTREADER_DATA_DIR") if key in os.environ}
    env.update(NEXTREADER_DEV_HOME=str(worker / "home"), TEMP=str(worker / "temp"),
               TMP=str(worker / "temp"), TMPDIR=str(worker / "temp"))
    if expected:
        env["NEXTREADER_EXPECT_WORKSPACE"] = expected
    result = subprocess.run([binary, "--json", "--quiet", "--timeout", "4s", *command],
                            env=env, cwd=worker / "temp", stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=5)
    if result.returncode or len(result.stdout) > 8192:
        return {}
    body = json.loads(result.stdout)
    if (isinstance(body, dict) and body.get("version") == 1 and body.get("ok") is True
            and isinstance(body.get("result"), dict)):
        return body["result"]
    return {}


def server(binary, worker, port, key):
    result = cli(binary, worker, ["--mode", "server", "--data-dir", str(worker / "server"), "doctor"],
                 expected=f"{port}:{key}")
    db = result.get("database", {})
    return result.get("mode") == "server" and (db.get("status") == "missing" or (
        db.get("status") == "counted" and type(result.get("targetSchema")) is int
        and db.get("schemaVersion") == result["targetSchema"]))


def profile(binary, worker, fixture):
    result = cli(binary, worker, ["dev", "profile", "inspect", worker.name])
    return (result.get("profile") == worker.name and result.get("fixtureVersion") == 1
            and result.get("fixture", {}).get("preset") == fixture
            and result.get("database", {}).get("status") == "healthy")


def services(binary, worker, preset):
    # The first response and refresh state are significant in these scenarios.
    if preset in ("retryable", "expired"):
        return False
    result = cli(binary, worker, ["--profile", worker.name, "dev", "services", "status"])
    return (result.get("apiVersion") == 1 and result.get("running") is True
            and result.get("preset") == preset and result.get("host") == "127.0.0.1"
            and type(result.get("port")) is int and 1024 <= result["port"] <= 65535)


def browser(worker):
    # Chromium creates this marker for --remote-debugging-port=0. Do not query
    # a default port, a personal profile, the debugger websocket or page titles.
    marker = worker / "browser/DevToolsActivePort"
    if not plain(marker) or marker.stat().st_mtime_ns < (worker / ".workspace.json").stat().st_mtime_ns:
        return False
    with marker.open("rb") as stream:
        active = stream.read(513)
    if len(active) > 512:
        return False
    port_text, path = active.decode("ascii").splitlines()
    if not re.fullmatch(r"[0-9]{4,5}", port_text) or not re.fullmatch(
            r"/devtools/browser/[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}", path):
        return False
    port = int(port_text)
    if not 1024 <= port <= 65535:
        return False
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=1)
    try:
        client.request("GET", "/json/version")
        response = client.getresponse()
        if response.status != 200:
            return False
        raw = response.read(8193)
        if len(raw) > 8192:
            return False
        version = json.loads(raw)
        if (version.get("webSocketDebuggerUrl") != f"ws://127.0.0.1:{port}{path}"
                or not re.match(r"^(?:HeadlessChrome|Chrome|Chromium|Edg)/[0-9]", version.get("Browser", ""))
                or not plain(marker)):
            return False
        with marker.open("rb") as stream:
            return stream.read(513) == active
    finally:
        client.close()


def properties(device):
    """Use only the existing local ADB smart socket. The adb launcher can start a daemon."""
    deadline = time.monotonic() + 2.0

    def read(peer, size, partial=False):
        result = bytearray()
        while len(result) < size:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError
            peer.settimeout(remaining)
            chunk = peer.recv(size - len(result))
            if not chunk:
                if partial:
                    break
                raise ValueError
            result.extend(chunk)
        return bytes(result)

    def send(peer, request):
        payload = request.encode("ascii")
        peer.sendall(f"{len(payload):04x}".encode() + payload)
        if read(peer, 4) != b"OKAY":
            raise ValueError

    # No enumeration, auto-connect, authorization or forwarding requests. Check
    # the protocol before sending the transient serial. All shell text is fixed.
    address = ("127.0.0.1", 5037)
    with socket.create_connection(address, timeout=0.5) as peer:
        send(peer, "host:version")
        if read(peer, 4) != b"0004" or not re.fullmatch(b"[0-9a-fA-F]{4}", read(peer, 4)):
            raise ValueError
    with socket.create_connection(address, timeout=0.5) as peer:
        send(peer, "host:transport:" + device)
        send(peer, "shell:getprop sys.boot_completed; getprop ro.kernel.qemu; getprop ro.product.manufacturer")
        raw = read(peer, 257, partial=True)
        if len(raw) > 256:
            raise ValueError
        boot, virtual, manufacturer = raw.decode("ascii").replace("\r", "").splitlines()
    return boot.strip(), virtual.strip(), manufacturer.strip().lower()
