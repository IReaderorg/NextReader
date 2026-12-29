"""An archive contains only approved files with a runnable terminal program."""
import hashlib
import io
import json
from pathlib import Path, PurePosixPath, PureWindowsPath
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import cli_package


class Archives(unittest.TestCase):
    def test_explicit_contents_reproducibility_and_no_clobber(self):
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home)
            exe = folder / "omnira"
            exe.write_bytes(b"fixture")
            (folder / "private.db").write_bytes(b"secret")
            name = "omnira-cli-0.1.0-local"
            contents = {"omnira": exe, "LICENSE": cli_package.ROOT / "LICENSE"}
            first = cli_package.package(folder / "run", name, contents)
            second = cli_package.package(folder / "repeat", name, contents)
            self.assertEqual(first.read_bytes(), second.read_bytes())
            with ZipFile(first) as archive:
                self.assertEqual(sorted(archive.namelist()), ["LICENSE", "omnira"])
                self.assertTrue(archive.getinfo("omnira").external_attr >> 16 & 0o111)
                self.assertEqual(archive.read("omnira"), b"fixture")
            digest = hashlib.sha256(first.read_bytes()).hexdigest()
            self.assertEqual(first.with_suffix(".zip.sha256").read_text().split()[0], digest)
            self.assertRaises(FileExistsError, cli_package.package, first.parent, name, contents)

    def test_package_only_builds_without_executing_the_cli(self):
        with tempfile.TemporaryDirectory() as home:
            binary = Path(home) / "omnira"
            binary.write_bytes(b"synthetic CLI")
            output = Path(home) / "dist"
            with (patch("sys.argv", ["cli_package.py", "--output", str(output), "--package-only"]),
                  patch.object(cli_package, "build", return_value=binary),
                  patch.object(cli_package, "_probe", side_effect=AssertionError),
                  patch.object(cli_package.subprocess, "check_output",
                               return_value="rustc 1.98.1\nhost: x86_64-unknown-linux-gnu\n"),
                  patch("builtins.print")):
                cli_package.main()
            archive = next(output.glob("omnira-cli-*-x86_64-unknown-linux-gnu.zip"))
            self.assertTrue(archive.with_suffix(".zip.sha256").is_file())
            with ZipFile(archive) as package:
                self.assertEqual(package.read("omnira"), binary.read_bytes())

    def test_release_archive_keeps_offline_notices_and_integrations_guide(self):
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home)
            binary = folder / "omnira"
            binary.write_bytes(b"synthetic CLI")
            output = folder / "dist"
            identity = {"version": "0.1.0", "platform": "fixture"}
            with (patch("sys.argv", ["cli_package.py", "--output", str(output)]),
                  patch.object(cli_package, "check_dependencies"),
                  patch.object(cli_package, "build", return_value=binary),
                  patch.object(cli_package, "_probe", return_value=identity),
                  patch("builtins.print")):
                cli_package.main()

            notices = "app/assets/licenses/native/Rust.txt"
            with ZipFile(output / "omnira-cli-0.1.0-fixture.zip") as archive:
                self.assertCountEqual(archive.namelist(), [
                    binary.name, "LICENSE", "NOTICE.md", notices, *cli_package.GUIDES,
                ])
                self.assertEqual(archive.read(binary.name), binary.read_bytes())
                for name in ("LICENSE", "NOTICE.md", notices):
                    self.assertEqual(archive.read(name), (cli_package.ROOT / name).read_bytes(), name)
                guide = "integrations-cli.md"
                self.assertIn(guide, archive.namelist())
                self.assertEqual(archive.read(guide),
                                 (cli_package.ROOT / "docs/engineering" / guide).read_bytes())

    def test_release_rejects_embedded_roots_before_publication(self):
        roots = (PurePosixPath("/home/synthetic"), PureWindowsPath("D:/Build/Checkout"),
                 PureWindowsPath("E:/Cache/Cargo"), PurePosixPath("/tmp/fixture-target"))
        with (tempfile.TemporaryDirectory() as home,
              patch.object(cli_package, "release_roots", return_value=roots)):
            folder = Path(home)
            binary = folder / "omnira.exe"
            output = folder / "dist"
            for payload in (
                b"/home/synthetic/.rustup/library",
                b"d:/build/checkout/engine/src/lib.rs",
                rb"E:\Cache\Cargo\registry\src\fixture\lib.rs",
                rb"E:\\Cache\\Cargo\\registry\\src\\fixture",
                r"e:/Cache\Cargo/registry/src/fixture".encode("utf-16le"),
                b"/tmp/fixture-target/release/build",
            ):
                binary.write_bytes(b"\0" * (128 * 1024 - 4) + payload)
                with self.assertRaisesRegex(ValueError, "^Private build path in CLI executable$"):
                    cli_package.package(output, "safe", {binary.name: binary})
                self.assertFalse(list(output.iterdir()))

            binary.write_bytes(b"CARGO_HOME\0CARGO_TARGET_DIR\0registry/src\0USERPROFILE")
            archive = cli_package.package(output, "safe", {binary.name: binary})
            with ZipFile(archive) as check:
                self.assertEqual(check.read(binary.name), binary.read_bytes())

    def test_release_redacts_percent_encoded_plugin_registrant_uri(self):
        private = PureWindowsPath("C:/Users/Fixture #1")
        registrant = b"/app/.dart_tool/flutter_build/dart_plugin_registrant.dart"
        with (tempfile.TemporaryDirectory() as work,
              patch.object(cli_package, "release_roots", return_value=(private,))):
            binary = Path(work) / "omnira.exe"
            output = Path(work) / "dist"
            binary.write_bytes(b"\0file:///C:/Users/Fixture%20%231" + registrant + b"\0")
            with self.assertRaisesRegex(ValueError, "^Private build path in CLI executable$"):
                cli_package.package(output, "safe", {binary.name: binary})
            self.assertFalse(list(output.iterdir()))

            binary.write_bytes(b"\0file:///C:/Build/Fixture%20%231" + registrant + b"\0")
            archive = cli_package.package(output, "safe", {binary.name: binary})
            with ZipFile(archive) as check:
                self.assertEqual(check.read(binary.name), binary.read_bytes())

    def test_release_requires_known_build_roots(self):
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home)
            binary = folder / "omnira"
            binary.write_bytes(b"fixture")
            with patch.object(cli_package, "release_roots", return_value=()):
                with self.assertRaisesRegex(ValueError, "^Cannot verify CLI build roots$"):
                    cli_package.package(folder / "dist", "safe", {binary.name: binary})
            self.assertFalse(list((folder / "dist").iterdir()))

    def test_bad_path_never_produces_an_archive(self):
        with tempfile.TemporaryDirectory() as home:
            contents = {"../private": cli_package.ROOT / "LICENSE"}
            self.assertRaises(ValueError, cli_package.package, Path(home), "safe", contents)
            self.assertFalse(list(Path(home).iterdir()))

    def test_source_build_reports_only_verified_executable_metadata(self):
        with tempfile.TemporaryDirectory() as home:
            binary = Path(home) / "omnira-source"
            data = b"synthetic author CLI"
            binary.write_bytes(data)
            identity = dict(name="omnira-source", version="0.1.0", protocol=1, abi=1)
            commands = ["new", "build", "test", "inspect", "compare", "run", "package", "validate",
                        "selector", "docs", "popular", "search", "details", "chapters", "chapter"]
            report = dict(identity, packageVariants=1, commands=commands, path=str(binary))
            with (patch("sys.argv", ["cli_package.py", "--source"]),
                  patch.object(cli_package, "check_dependencies"),
                  patch.object(cli_package, "build", return_value=binary) as build,
                  patch.object(cli_package.subprocess, "run") as run,
                  patch.object(cli_package, "package") as package,
                  patch("sys.stdout", new_callable=io.StringIO) as out):
                run.return_value.stdout = json.dumps(report).encode()
                cli_package.main()
                build.assert_called_once_with(release=True, source=True)
                run.assert_called_once()
                self.assertEqual(list(map(str, run.call_args.args[0])), [str(binary), "--version", "--json"])
                result = json.loads(out.getvalue())
                self.assertEqual(result, dict(identity, binaryBytes=len(data), verified=True,
                                              sha256=hashlib.sha256(data).hexdigest()))
                self.assertIs(result["verified"], True)
                self.assertIs(type(result["protocol"]), int)
                self.assertIs(type(result["abi"]), int)
                for key in ("protocol", "abi", "packageVariants"):
                    for value in (True, 1.0, "1", 2):
                        with self.subTest(key=key, value=value):
                            run.return_value.stdout = json.dumps({**report, key: value}).encode()
                            self.assertRaises(ValueError, cli_package.main)
                for bad in (None, [], ["build"], ["build", 1], commands[1:], commands[:-1],
                            [*commands, "  "]):
                    with self.subTest(commands=bad):
                        run.return_value.stdout = json.dumps({**report, "commands": bad}).encode()
                        self.assertRaises(ValueError, cli_package.main)
                for failure in (OSError(str(binary)),
                                subprocess.CalledProcessError(1, [str(binary)], output=b"sensitive"),
                                subprocess.TimeoutExpired([str(binary)], 2)):
                    with self.subTest(error=type(failure).__name__):
                        run.side_effect = failure
                        with self.assertRaisesRegex(ValueError, "^Source author verification failed$") as caught:
                            cli_package.main()
                        self.assertTrue(caught.exception.__suppress_context__)
                        self.assertNotIn(home, out.getvalue())
                        self.assertNotIn("sensitive", out.getvalue())
                package.assert_not_called()
                self.assertEqual(list(Path(home).iterdir()), [binary])
