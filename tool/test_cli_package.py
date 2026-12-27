"""An archive contains only approved files with a runnable terminal program."""
import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import cli_package


class Archives(unittest.TestCase):
    def test_explicit_contents_reproducibility_and_no_clobber(self):
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home)
            exe = folder / "nextreader"
            exe.write_bytes(b"fixture")
            (folder / "private.db").write_bytes(b"secret")
            name = "nextreader-cli-0.1.0-local"
            contents = {"nextreader": exe, "LICENSE": cli_package.ROOT / "LICENSE"}
            first = cli_package.package(folder / "run", name, contents)
            second = cli_package.package(folder / "repeat", name, contents)
            self.assertEqual(first.read_bytes(), second.read_bytes())
            with ZipFile(first) as archive:
                self.assertEqual(sorted(archive.namelist()), ["LICENSE", "nextreader"])
                self.assertTrue(archive.getinfo("nextreader").external_attr >> 16 & 0o111)
                self.assertEqual(archive.read("nextreader"), b"fixture")
            digest = hashlib.sha256(first.read_bytes()).hexdigest()
            self.assertEqual(first.with_suffix(".zip.sha256").read_text().split()[0], digest)
            self.assertRaises(FileExistsError, cli_package.package, first.parent, name, contents)

    def test_release_archive_keeps_offline_notices_and_integrations_guide(self):
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home)
            binary = folder / "nextreader"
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
            with ZipFile(output / "nextreader-cli-0.1.0-fixture.zip") as archive:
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

    def test_bad_path_never_produces_an_archive(self):
        with tempfile.TemporaryDirectory() as home:
            contents = {"../private": cli_package.ROOT / "LICENSE"}
            self.assertRaises(ValueError, cli_package.package, Path(home), "safe", contents)
            self.assertFalse(list(Path(home).iterdir()))
