"""Synthetic socket transcripts only. Never connect to a running profile."""
import contextlib
import gzip
import io
import json
import os
from pathlib import Path
from hashlib import sha256
import tempfile
import unittest
from unittest.mock import patch

from owned_files import atomic_bytes, atomic_record
import web_gzip as variants
import web_transfer as probe


class StubSocket:
    def __init__(self, respond):
        self.respond = respond

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        pass

    def connect(self, target):
        self.target = target

    def settimeout(self, value):
        pass

    def sendall(self, request):
        self.request = request

    def makefile(self, mode):
        return io.BytesIO(self.respond(self.target, self.request))


def response(body, *, coding=None, status=200, extra=""):
    headers = f"HTTP/1.1 {status} Test\r\nContent-Length: {len(body)}\r\n"
    if coding:
        headers += f"Content-Encoding: {coding}\r\n"
    return (headers + extra + "\r\n").encode() + body


class BundledTransfer(unittest.TestCase):
    def setUp(self):
        scope = tempfile.TemporaryDirectory()
        self.addCleanup(scope.cleanup)
        self.root = Path(scope.name)
        self.web = self.root / "app/build/web"
        self.cache = self.root / ".local/build/web-gzip"
        self.assets = {name: (name.encode() + b"_") * 256 for name in variants.SHELL}
        for name, data in self.assets.items():
            path = self.web / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        self.digests = {name: sha256(data).digest() for name, data in self.assets.items()}

    def invoke(self, script, flags=("--port", "8787")):
        stream = io.StringIO()
        with patch("web_transfer.socket.socket", side_effect=lambda *a: StubSocket(script)), \
                contextlib.redirect_stdout(stream):
            status = probe.main([*flags, "--json"], root=self.root)
        return status, json.loads(stream.getvalue())

    def test_negotiation_reports_actual_body_counts_only_and_verifies_identity(self):
        requests = []
        def serve(target, raw):
            requests.append((target, raw))
            name = raw.split(b" ")[1][1:].decode()
            source = self.assets[name]
            if b"Accept-Encoding: gzip" in raw and name != "index.html":
                return response(gzip.compress(source, mtime=0), coding="gzip")
            return response(source)
        code, result = self.invoke(serve, ("--port", "8787", "--require-gzip"))
        self.assertEqual(code, 0)
        self.assertEqual(result["identityBodyBytes"], sum(map(len, self.assets.values())))
        self.assertEqual(result["negotiatedBodyBytes"], sum(
            len(data) if name == "index.html" else len(gzip.compress(data, mtime=0))
            for name, data in self.assets.items()))
        self.assertEqual(result["gzipAssets"], 2)
        self.assertEqual(len(requests), 2 * len(self.assets))
        for target, raw in requests:
            self.assertEqual(target, ("127.0.0.1", 8787))
            self.assertTrue(raw.startswith(b"GET /"))
            self.assertNotIn(b"Cookie:", raw)
            self.assertNotIn(b"Authorization:", raw)
        self.assertNotIn(str(self.root), json.dumps(result))

    def test_probe_accepts_fallback_and_can_require_main_compression(self):
        def identity(_target, raw):
            return response(self.assets[raw.split(b" ")[1][1:].decode()])
        code, result = self.invoke(identity)
        self.assertEqual(code, 0)
        self.assertEqual(result["identityBodyBytes"], result["negotiatedBodyBytes"])
        self.assertEqual(result["gzipAssets"], 0)
        self.assertNotEqual(self.invoke(identity, ("--port", "8787", "--require-gzip"))[0], 0)

    def test_no_external_destination_redirects_private_replies_or_unbounded_decoding(self):
        first = self.assets["index.html"]
        encoded = gzip.compress(first, mtime=0)
        for reply in [
            response(b"sensitive", status=302, extra="Location: https://example.invalid\r\n"),
            response(first, extra="Content-Length: 1\r\n"),
            response(first, extra="Transfer-Encoding: chunked\r\n"),
            response(b"sensitive"), response(encoded, coding="br"),
            response(encoded + encoded, coding="gzip"),
            response(gzip.compress(b"x" * 1000000, mtime=0), coding="gzip"),
            response(encoded[:-1], coding="gzip"),
            response(first)[:-4],
        ]:
            with self.subTest(replyBytes=len(reply)):
                def reply_on_gzip(_target, raw):
                    return reply if b"Accept-Encoding: gzip" in raw else response(first)
                code, result = self.invoke(reply_on_gzip)
                self.assertNotEqual(code, 0)
                self.assertEqual(result, {"version": 1, "error": "transfer.unverified"})
        for flags in [("--port", "0"), ("--port", "65536"), ("--port", "host:80"),
                      ("--port", "8787", "--renderer", "../private"), ("--url", "https://example.invalid")]:
            code, result = self.invoke(lambda *_: self.fail("unexpected request"), flags)
            self.assertEqual(code, 2)
            self.assertEqual(result, {"version": 1, "error": "transfer.arguments"})

    def test_gzip_envelope_is_complete_and_excludes_non_assets(self):
        (self.web / "private.js").write_bytes(b"private" * 4096)
        (self.web / "book.json").write_bytes(b"private" * 4096)
        variants.prepare(self.root, self.digests)
        files = sorted(self.cache.iterdir())
        self.assertEqual([p.name for p in files], ["flutter_bootstrap.js.nrgz", "main.dart.js.nrgz"])
        for path in files:
            header, data = path.read_bytes().split(b"\n", 1)
            raw = self.assets[path.stem]
            self.assertEqual(gzip.decompress(data), raw)
            self.assertEqual(header, b"nextreader.web.gzip.v1 " + sha256(raw).hexdigest().encode()
                             + b" " + sha256(data).hexdigest().encode())
        with self.assertRaises(ValueError):
            variants.asset(self.root, "../private")
        with patch("web_gzip.MAX_SOURCE", 8):
            with self.assertRaises(ValueError):
                variants.asset(self.root, "main.dart.js")

    def test_atomic_records_and_variants_reject_aliases_and_preserve_interrupted_data(self):
        self.cache.mkdir(parents=True)
        record = self.cache / "record"
        atomic_record(record, {"z": "\u263a", "a": 1})
        previous = record.read_bytes()
        self.assertEqual(previous, b'{"a": 1, "z": "\\u263a"}')
        if os.name == "posix":
            self.assertEqual(record.stat().st_mode & 0o077, 0)
        with patch("owned_files.os.fsync", side_effect=OSError):
            with self.assertRaises(OSError):
                atomic_bytes(record, b"interrupted")
            variants.prepare(self.root, self.digests)
        self.assertEqual(record.read_bytes(), previous)
        self.assertEqual(list(self.cache.iterdir()), [record])
        alias = self.cache / "main.dart.js.nrgz"
        os.link(record, alias)
        with self.assertRaises(ValueError):
            atomic_record(record, {"value": 2})
        variants.prepare(self.root, self.digests)
        self.assertEqual(alias.read_bytes(), previous)
        self.assertEqual(record.read_bytes(), previous)


if __name__ == "__main__":
    unittest.main()
