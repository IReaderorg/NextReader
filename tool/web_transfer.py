"""Verify response bodies for a fixed public asset set on local NextReader."""
import argparse
import http.client
import json
from pathlib import Path
import socket
import sys
import threading
import time
import zlib

from web_gzip import MAX_GZIP, OPTIONAL, RENDERERS, SHELL, asset

ROOT = Path(__file__).resolve().parents[1]


def _shutdown(sock):
    try:
        sock.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass


def _check(response, raw, allow_gzip):
    if (response.status != 200 or response.getheader("Transfer-Encoding") is not None
            or len(response.headers.get_all("Content-Length", [])) != 1):
        raise ValueError
    encoding = response.getheader("Content-Encoding", "identity").lower()
    compressed = encoding == "gzip" and allow_gzip
    if not compressed and encoding != "identity":
        raise ValueError
    expected = len(raw)
    length = response.getheader("Content-Length")
    if not length.isascii() or not length.isdigit() or len(length) > 10:
        raise ValueError
    size = int(length)
    if size == 0 or size > expected or (compressed and size > MAX_GZIP) or (not compressed and size != expected):
        raise ValueError
    data = response.read(size)
    if len(data) != size:
        raise ValueError
    if compressed:
        decoder = zlib.decompressobj(wbits=31)
        data = decoder.decompress(data, expected + 1)
        if not decoder.eof or decoder.unused_data or decoder.unconsumed_tail:
            raise ValueError
    if data != raw:
        raise ValueError
    return size, compressed


def _get(port, name, raw, allow_gzip, deadline):
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError
    # Fixed IPv4 literal and request paths. No proxy discovery, redirects, cookies,
    # credentials, TLS client configuration or persistent browser state.
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.settimeout(min(remaining, 5))
        timer = threading.Timer(remaining, _shutdown, (sock,))
        timer.daemon = True
        timer.start()
        try:
            sock.connect(("127.0.0.1", port))
            coding = "gzip, identity;q=0.1" if allow_gzip else "identity"
            sock.sendall((f"GET /{name} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
                          f"Accept-Encoding: {coding}\r\nConnection: close\r\n\r\n").encode("ascii"))
            with http.client.HTTPResponse(sock) as response:
                response.begin()
                return _check(response, raw, allow_gzip)
        finally:
            timer.cancel()


def measure(root, port, renderer, require_gzip):
    deadline = time.monotonic() + 30
    names = SHELL + OPTIONAL
    if renderer != "none":
        names += tuple(RENDERERS[renderer] + member for member in ("canvaskit.js", "canvaskit.wasm"))
    count = identity = negotiated = gzip = 0
    for name in names:
        raw = asset(root, name)
        if raw is None:
            if name in OPTIONAL:
                continue
            raise ValueError
        size, _ = _get(port, name, raw, False, deadline)
        identity += size
        size, encoded = _get(port, name, raw, True, deadline)
        if require_gzip and name == "main.dart.js" and not encoded:
            raise ValueError
        negotiated += size
        count += 1
        gzip += int(encoded)
    return {"version": 1, "renderer": renderer, "assets": count, "gzipAssets": gzip,
            "identityBodyBytes": identity, "negotiatedBodyBytes": negotiated}


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise ValueError


def main(args=None, *, root=ROOT):
    args = sys.argv[1:] if args is None else args
    parser = Parser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--port", type=int, required=True, help="Local NextReader HTTP port")
    parser.add_argument("--renderer", choices=("none", *RENDERERS), default="none")
    parser.add_argument("--require-gzip", action="store_true", help="Require a compressed main script")
    parser.add_argument("--json", action="store_true")
    try:
        options = parser.parse_args(args)
        if not 1 <= options.port <= 65535:
            raise ValueError
    except ValueError:
        result, status = {"version": 1, "error": "transfer.arguments"}, 2
    else:
        try:
            result = measure(root, options.port, options.renderer, options.require_gzip)
            status = 0
        except (ValueError, OSError, http.client.HTTPException, zlib.error):
            result, status = {"version": 1, "error": "transfer.unverified"}, 1
    print(json.dumps(result, indent=None if "--json" in args else 2, sort_keys=True))
    return status


if __name__ == "__main__":
    raise SystemExit(main())
