"""Unit tests for tool/bump_version.py."""

from __future__ import annotations

import io
import json
from pathlib import Path
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout

import bump_version


PUBSPEC_TEMPLATE = """name: omnira\r\nversion: {version}\r\n\r\nenvironment:\r\n  sdk: ^3.14.3\r\n"""

RUNNER_RC_TEMPLATE = """#if defined(FLUTTER_VERSION_MAJOR)\r\n#define VERSION_AS_NUMBER FLUTTER_VERSION_MAJOR,FLUTTER_VERSION_MINOR,FLUTTER_VERSION_PATCH,FLUTTER_VERSION_BUILD\r\n#else\r\n#define VERSION_AS_NUMBER {rc_number}\r\n#endif\r\n\r\n#if defined(FLUTTER_VERSION)\r\n#define VERSION_AS_STRING FLUTTER_VERSION\r\n#else\r\n#define VERSION_AS_STRING "{rc_string}"\r\n#endif\r\n"""

INFO_PAGES_TEMPLATE = """class AboutPage {{\n  static const appVersion = String.fromEnvironment(\n    'APP_VERSION',\n    defaultValue: '{about_version}',\n  );\n}}\n"""


def _seed_checkout(
    root: Path,
    *,
    pubspec: str = "1.0.2+4",
    rc_number: str = "1,0,2,4",
    rc_string: str = "1.0.2",
    about_version: str = "1.0.2",
) -> None:
    files = {
        bump_version.PUBSPEC_REL: PUBSPEC_TEMPLATE.format(version=pubspec),
        bump_version.RUNNER_RC_REL: RUNNER_RC_TEMPLATE.format(
            rc_number=rc_number,
            rc_string=rc_string,
        ),
        bump_version.INFO_PAGES_REL: INFO_PAGES_TEMPLATE.format(
            about_version=about_version,
        ),
    }
    for rel, content in files.items():
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content.encode("utf-8"))


class BumpVersionTests(unittest.TestCase):
    def _run_cli(self, root: Path, *args: str) -> tuple[int, str, str]:
        out = io.StringIO()
        err = io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = bump_version.main([*args, "--root", str(root)])
        return code, out.getvalue(), err.getvalue()

    def test_bump_patch_minor_major_and_build(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_checkout(root)

            code, out, err = self._run_cli(root, "patch", "--json")
            self.assertEqual(code, 0, err)
            data = json.loads(out)
            self.assertEqual(data["previous"]["version"], "1.0.2+4")
            self.assertEqual(data["current"]["version"], "1.0.3+5")
            self.assertEqual(
                data["changedFiles"],
                [
                    "app/pubspec.yaml",
                    "app/windows/runner/Runner.rc",
                    "app/lib/features/more/presentation/info_pages.dart",
                ],
            )
            # Line endings are preserved verbatim.
            self.assertIn(b"version: 1.0.3+5\r\n", (root / bump_version.PUBSPEC_REL).read_bytes())
            self.assertIn(b"#define VERSION_AS_NUMBER 1,0,3,5\r\n", (root / bump_version.RUNNER_RC_REL).read_bytes())
            self.assertIn(b'#define VERSION_AS_STRING "1.0.3"\r\n', (root / bump_version.RUNNER_RC_REL).read_bytes())
            self.assertIn(b"defaultValue: '1.0.3',\n", (root / bump_version.INFO_PAGES_REL).read_bytes())

            code, out, err = self._run_cli(root, "minor", "--json")
            self.assertEqual(code, 0, err)
            self.assertEqual(json.loads(out)["current"]["version"], "1.1.0+6")

            code, out, err = self._run_cli(root, "major", "--json")
            self.assertEqual(code, 0, err)
            self.assertEqual(json.loads(out)["current"]["version"], "2.0.0+7")

            code, out, err = self._run_cli(root, "build", "--json")
            self.assertEqual(code, 0, err)
            self.assertEqual(json.loads(out)["current"]["version"], "2.0.0+8")

            code, _, _ = self._run_cli(root, "--check")
            self.assertEqual(code, 0)

    def test_explicit_version_and_build_override(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_checkout(root)

            code, out, err = self._run_cli(root, "1.2.0", "--json")
            self.assertEqual(code, 0, err)
            self.assertEqual(json.loads(out)["current"]["version"], "1.2.0+5")

            code, out, err = self._run_cli(root, "1.3.0+12", "--json")
            self.assertEqual(code, 0, err)
            self.assertEqual(json.loads(out)["current"]["version"], "1.3.0+12")

            code, out, err = self._run_cli(root, "patch", "--build", "20", "--json")
            self.assertEqual(code, 0, err)
            self.assertEqual(json.loads(out)["current"]["version"], "1.3.1+20")

    def test_dry_run_does_not_modify_files(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_checkout(root)
            before = (root / bump_version.PUBSPEC_REL).read_bytes()

            code, out, err = self._run_cli(root, "patch", "--dry-run", "--json")
            self.assertEqual(code, 0, err)
            payload = json.loads(out)
            self.assertTrue(payload["dryRun"])
            self.assertEqual(payload["current"]["version"], "1.0.3+5")
            self.assertEqual((root / bump_version.PUBSPEC_REL).read_bytes(), before)

    def test_check_detects_drift_and_sync_repairs_it(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_checkout(root, pubspec="1.0.2+4", rc_number="1,0,2,4", rc_string="1.0.2", about_version="1.0.0")

            code, out, _ = self._run_cli(root, "--check", "--json")
            self.assertEqual(code, 1)
            payload = json.loads(out)
            self.assertFalse(payload["inSync"])
            self.assertEqual(len(payload["mismatches"]), 1)

            code, out, err = self._run_cli(root, "sync", "--json")
            self.assertEqual(code, 0, err)
            self.assertEqual(
                json.loads(out)["changedFiles"],
                ["app/lib/features/more/presentation/info_pages.dart"],
            )

            code, _, _ = self._run_cli(root, "--check")
            self.assertEqual(code, 0)

    def test_rejects_invalid_targets_and_overflow(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_checkout(root)

            for bad in (["v1.2.3"], ["1.2"], ["1.2.3+0"], ["1.2.3+70000"], ["1.2.3+9", "--build", "10"], ["sync", "--build", "5"]):
                code, out, _ = self._run_cli(root, *bad, "--json")
                self.assertEqual(code, 2, f"expected error for {bad}, got {out}")

    def test_release_check_tag_accepts_bumped_pubspec(self) -> None:
        import release

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _seed_checkout(root)
            code, _, err = self._run_cli(root, "minor")
            self.assertEqual(code, 0, err)
            manifest = (root / bump_version.PUBSPEC_REL).read_text(encoding="utf-8")
            release.check_tag("v1.1.0", manifest)
            release.check_tag("v1.1.0-rc.1", manifest)


if __name__ == "__main__":
    unittest.main()
