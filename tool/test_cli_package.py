"""An archive contains only approved files with a runnable terminal program."""
import hashlib
from pathlib import Path
import tempfile
import unittest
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

    def test_bad_path_never_produces_an_archive(self):
        with tempfile.TemporaryDirectory() as home:
            contents = {"../private": cli_package.ROOT / "LICENSE"}
            self.assertRaises(ValueError, cli_package.package, Path(home), "safe", contents)
            self.assertFalse(list(Path(home).iterdir()))
