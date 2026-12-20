"""Exercise HTTPS client authentication using only a temporary loopback library."""

import argparse
import http.client
import json
import os
from pathlib import Path
import shutil
import ssl
import subprocess
import tempfile
import unittest


def openssl():
    executable = shutil.which("openssl")
    if executable:
        return executable
    if os.name == "nt":
        candidate = Path(os.environ["ProgramFiles"]) / "Git/usr/bin/openssl.exe"
        if candidate.is_file():
            return candidate
    raise RuntimeError("The LAN test requires OpenSSL 3.")


def certificates(directory):
    def generate(*args):
        subprocess.run(
            [openssl(), *args], cwd=directory, check=True, capture_output=True
        )

    generate("req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
             "-x509", "-nodes", "-days", "1", "-subj", "/CN=NextReader test root",
             "-out", "ca.crt", "-keyout", "ca.key",
             "-addext", "basicConstraints=critical,CA:TRUE",
             "-addext", "keyUsage=critical,keyCertSign,cRLSign")
    for role, usage in (("server", "serverAuth"), ("client", "clientAuth")):
        ext = directory / "ext.cnf"
        ext.write_text("basicConstraints=critical,CA:FALSE\nkeyUsage=digitalSignature\n"
                       f"extendedKeyUsage={usage}\nsubjectAltName=IP:127.0.0.1\n",
                       encoding="ascii")
        generate("req", "-new", "-nodes", "-newkey", "ec", "-pkeyopt",
                 "ec_paramgen_curve:prime256v1", "-subj", f"/CN=Test {role}",
                 "-keyout", f"{role}.key", "-out", "leaf.csr")
        generate("x509", "-req", "-in", "leaf.csr", "-days", "1",
                 "-CA", "ca.crt", "-CAkey", "ca.key", "-CAcreateserial",
                 "-extfile", ext.name, "-out", f"{role}.crt")


@unittest.skipUnless(__name__ == "__main__", "Run test_lan.py with the built loopback server")
class LanTest(unittest.TestCase):
    def test_only_authenticated_same_origin_clients_can_use_the_library(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            certificates(root)
            environment = dict(os.environ)
            environment.pop("NEXTREADER_ALLOWED_ORIGIN", None)
            for variable, file in (("CERT", "server.crt"), ("KEY", "server.key"),
                                   ("CLIENT_CA", "ca.crt")):
                environment["NEXTREADER_LAN_" + variable] = str(root / file)
            web = root / "web"
            web.mkdir()
            (web / "index.html").write_text("Private test", encoding="ascii")
            command = [binary, "--headless", "--no-webview", "--lan", "--web-root", str(web),
                       "--bind", "127.0.0.1:0", "--data-dir", str(root / "library")]
            flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
            for overrides, hint in (
                ({"NEXTREADER_LAN_CERT": ""}, "NEXTREADER_LAN_CERT"),
                ({"NEXTREADER_LAN_KEY": str(root / "client.key")}, "server identity"),
                ({"NEXTREADER_ALLOWED_ORIGIN": "http://localhost:8080"}, "same-origin"),
            ):
                failed = subprocess.run(command, env=environment | overrides, text=True,
                                        capture_output=True, timeout=10, creationflags=flags)
                self.assertNotEqual(failed.returncode, 0)
                self.assertIn(hint, failed.stderr)
                self.assertFalse((root / "library").exists())
            # Binding loopback on a random port keeps all test traffic on this device.
            with subprocess.Popen(
                command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                env=environment, creationflags=flags
            ) as server:
                try:
                    first = server.stdout.readline().strip()
                    self.assertIn("listening on https://127.0.0.1:", first)
                    origin = first.split()[-1].rstrip("/")
                    port = int(origin.rsplit(":", 1)[1])

                    def request(authenticated, source, *, split=False):
                        context = ssl.create_default_context(cafile=str(root / "ca.crt"))
                        if authenticated:
                            context.load_cert_chain(root / "client.crt", root / "client.key")
                        conn = http.client.HTTPSConnection("127.0.0.1", port, context=context, timeout=6)
                        try:
                            data = json.dumps({
                                "method": "create_category", "params": {"name": "Private test"}
                            }).encode()
                            # A header rejection may race a body in separate TLS records.
                            # The client must still receive the complete final response.
                            body = (data[:1], data[1:]) if split else data
                            conn.request("POST", "/rpc", body, {
                                "Content-Type": "application/json", "Origin": source,
                                "Content-Length": str(len(data)),
                            })
                            reply = conn.getresponse()
                            return reply.status, reply.read()
                        finally:
                            conn.close()

                    with self.assertRaises((ssl.SSLError, ConnectionError)):
                        request(False, origin)
                    self.assertFalse((root / "library/library.sqlite3").exists())
                    self.assertEqual(request(True, "https://foreign.invalid", split=True),
                                     (403, b"request origin is not allowed"))
                    self.assertEqual(request(True, origin.replace("https:", "http:"))[0], 403)
                    self.assertFalse((root / "library/library.sqlite3").exists())
                    status, payload = request(True, origin)
                    self.assertEqual(status, 200)
                    self.assertTrue(json.loads(payload)["ok"])
                    self.assertTrue((root / "library/library.sqlite3").is_file())
                finally:
                    server.terminate()
                    server.wait(timeout=10)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    binary = parser.parse_args().binary.resolve(strict=True)
    unittest.main(argv=["test_lan.py"])
