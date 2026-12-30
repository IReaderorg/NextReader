"""Unit tests for automated GitHub release notes generation."""
from pathlib import Path
import tempfile
import unittest

import release_notes


class ReleaseNotesTests(unittest.TestCase):
    def test_find_previous_tag_skips_drafts_current_and_prereleases_for_stable(self):
        releases = [
            {"tag_name": "v1.0.1", "draft": True, "prerelease": False},
            {"tag_name": "v1.0.1-rc.1", "draft": False, "prerelease": True},
            {"tag_name": "v1.0.0", "draft": False, "prerelease": False},
            {"tag_name": "v0.9.0", "draft": False, "prerelease": False},
        ]
        self.assertEqual(release_notes.find_previous_tag(releases, "v1.0.1"), "v1.0.0")
        self.assertEqual(
            release_notes.find_previous_tag(releases, "v1.0.1-rc.2"),
            "v1.0.1-rc.1",
        )
        self.assertIsNone(release_notes.find_previous_tag([], "v1.0.0"))

    def test_categorizes_direct_commits_deduplicates_prs_and_skips_noise(self):
        commits = [
            {"sha": "1111111abcdef", "commit": {"message": "Bump app version to 1.0.1+3"}},
            {"sha": "2222222abcdef", "commit": {"message": "Merge pull request #42 from dev/branch"}},
            {"sha": "3333333abcdef", "commit": {"message": "feat(webview): Full-screen browser with Fetch (#42)"}},
            {"sha": "4444444abcdef", "commit": {"message": "Redesign Chapters header to compact single row"}},
            {"sha": "5555555abcdef", "commit": {"message": "Upgrade same-site HTTP redirects to HTTPS"}},
            {"sha": "6666666abcdef", "commit": {"message": "Speed up GitHub Actions CI workflow with caching"}},
            {"sha": "7777777abcdef", "commit": {"message": "Update README install links"}},
        ]
        pr_body = (
            "## What's Changed\n"
            "* Full-screen browser with Fetch by @dev in https://github.com/IReaderorg/Omnira/pull/42\n\n"
            "**Full Changelog**: https://github.com/IReaderorg/Omnira/compare/v1.0.0...v1.0.1\n"
        )
        notes = release_notes.compose_release_notes(
            tag="v1.0.1",
            repo="IReaderorg/Omnira",
            previous_tag="v1.0.0",
            generated_pr_body=pr_body,
            commits=commits,
        )
        self.assertIn("## Omnira v1.0.1", notes)
        self.assertIn("pull/42", notes)
        self.assertNotIn("1111111", notes)  # version bump skipped
        self.assertNotIn("2222222", notes)  # merge commit skipped
        self.assertNotIn("3333333", notes)  # deduplicated against PR #42
        self.assertIn("### ✨ What's New", notes)
        self.assertIn("Redesign Chapters header to compact single row ([`4444444`]", notes)
        self.assertIn("### 🐛 Fixes & Improvements", notes)
        self.assertIn("Upgrade same-site HTTP redirects to HTTPS ([`5555555`]", notes)
        self.assertIn("### ⚡ Performance & Build", notes)
        self.assertIn("Speed up GitHub Actions CI workflow with caching ([`6666666`]", notes)
        self.assertIn("### 📚 Documentation & Other", notes)
        self.assertIn("Update README install links ([`7777777`]", notes)
        self.assertIn(
            "[`v1.0.0...v1.0.1`](https://github.com/IReaderorg/Omnira/compare/v1.0.0...v1.0.1)",
            notes,
        )

    def test_builds_downloads_table_and_verification_from_dist(self):
        with tempfile.TemporaryDirectory() as work:
            dist = Path(work)
            (dist / "Omnira-v1.0.1-android-arm64.apk").write_bytes(b"a" * (2 * 1024 * 1024))
            (dist / "Omnira-v1.0.1-android-armeabi-v7a.apk").write_bytes(b"b" * (1024 * 1024))
            (dist / "Omnira-v1.0.1-android-x86_64.apk").write_bytes(b"c" * 512 * 1024)
            (dist / "Omnira-v1.0.1-windows-x64.zip").write_bytes(b"d" * (3 * 1024 * 1024))
            (dist / "omnira-cli-v1.0.1-x86_64-unknown-linux-gnu.zip").write_bytes(b"e" * 2048)
            (dist / "SHA256SUMS").write_text("deadbeef  Omnira-v1.0.1-android-arm64.apk\n", encoding="utf-8")
            (dist / "SHA256SUMS.sig").write_bytes(b"sig")

            notes = release_notes.compose_release_notes(
                tag="v1.0.1",
                repo="IReaderorg/Omnira",
                previous_tag="v1.0.0",
                dist_dir=dist,
            )
            self.assertIn("## Downloads", notes)
            self.assertIn("Omnira-v1.0.1-android-arm64.apk", notes)
            self.assertIn("2.0 MB", notes)
            self.assertIn("Omnira-v1.0.1-windows-x64.zip", notes)
            self.assertIn("CLI — Linux (x64)", notes)
            self.assertIn("sha256sum --check SHA256SUMS", notes)
            self.assertIn("gh attestation verify", notes)

    def test_custom_release_notes_file_takes_precedence_and_appends_downloads(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            custom = root / "v1.0.1.md"
            custom.write_text("# Omnira v1.0.1\n\nCustom highlights.\n", encoding="utf-8")
            dist = root / "dist"
            dist.mkdir()
            (dist / "Omnira-v1.0.1-android-arm64.apk").write_bytes(b"x" * 1024)
            notes = release_notes.compose_release_notes(
                tag="v1.0.1",
                repo="IReaderorg/Omnira",
                previous_tag="v1.0.0",
                dist_dir=dist,
                custom_notes_path=custom,
            )
            self.assertTrue(notes.startswith("# Omnira v1.0.1\n\nCustom highlights."))
            self.assertIn("## Downloads", notes)
            self.assertIn("v1.0.0...v1.0.1", notes)


if __name__ == "__main__":
    unittest.main()
