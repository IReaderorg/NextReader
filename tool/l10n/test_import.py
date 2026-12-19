import json
from pathlib import Path
import re
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import import_catalog
from import_catalog import convert, extract, english_label, source_values

class CatalogTests(unittest.TestCase):
    def test_literal_escapes_and_indexed_arguments(self):
        self.assertEqual(convert(r"Book \'%1$s\' %2$d%%", ["s","d"]), "Book '{0}' {1}%")
        self.assertEqual(convert("%2$d %1$s", ["s","d"]), "{1} {0}")
        for bad in ("%1$s", "%1$d %2$d", "%1$ %2$d", "%2$d %3$s", "%1$s %s"):
            self.assertIsNone(convert(bad, ["s","d"]))

    def test_plural_categories_are_preserved_and_validated(self):
        xml = """<resources><plurals name="count"><item quantity="one">%1$d book</item><item quantity="other">%1$d books</item></plurals></resources>"""
        self.assertEqual(extract(xml)["count"], {"one":"%1$d book", "other":"%1$d books"})

    def test_only_english_label_case_and_punctuation_may_change(self):
        self.assertEqual(english_label("Book Title", {"english":"Book title"}), "Book title")
        self.assertEqual(english_label("No match", {"english":"No match."}), "No match.")
        self.assertEqual(english_label("Reset", "reset"), "Reset")
        for override in ["Delete account", "Reset now", ""]:
            with self.assertRaises(ValueError):
                english_label("Reset", {"english":override})

    def test_welcome_title_uses_the_project_name_only_once(self):
        key = "welcome_to_ireader_1"
        spec = {"key":key, "args":["appName"]}
        title, args = source_values(spec, {key:"Welcome to IReader"})
        self.assertEqual(args, ["appName"])
        self.assertEqual(convert(title, ["s"]), "Welcome to {0}")
        for invalid in ("Welcome", "IReader, IReader", "IReader %1$s"):
            self.assertIsNone(source_values(spec, {key:invalid})[0])
        self.assertEqual(source_values("other", {"other":"IReader"})[0], "IReader")

    def test_english_contract(self):
        path = Path(__file__).resolve().parents[2] / "app/assets/l10n/en.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        self.assertEqual(data["useAppStorage"],"Use App Storage Instead")
        self.assertEqual(data["requireAuthenticationToOpenTheApp"],"Require authentication to open the app")
        self.assertEqual(data["pinsDoNotMatch"],"PINs do not match")
        self.assertEqual(data["textColor"],"Text Color")
        self.assertEqual(data["ttsSettings"],"TTS Settings")
        self.assertEqual(data["increaseSpeed"],"Increase speed")
        self.assertEqual(data["decreaseSpeed"],"Decrease speed")
        self.assertEqual(data["pinCode"],"PIN")
        self.assertEqual(data["showNsfwContent"],"Show NSFW Content")
        self.assertEqual(data["voiceSelection"],"Voice Selection")
        self.assertEqual(data["popularBook"],"Most Popular")
        self.assertEqual(data["welcomeTo"],"Welcome to {0}")
        self.assertEqual(data["completeSetup"],"Complete Setup")
        self.assertEqual(data["chapterFilterDuplicates"],"Duplicates")
        self.assertEqual(data["filterAndSort"],"Filter & Sort")
        self.assertEqual(data["chaptersQueuedForDownload"],"{0} chapters queued for download")
        self.assertEqual(data["showCategoryTabs"],"Show Category Tabs")
        self.assertEqual(data["totalChapters"],"Total Chapters")
        self.assertEqual(data["createBackup"],"Create Backup")
        self.assertEqual(data["restoreBackup"],"Restore Backup")
        self.assertEqual(data["automaticBackup"],"Automatic Backup")
        self.assertEqual(data["tapZones"],"Tap Zones")
        self.assertEqual(data["invertVolumeKeys"],"Invert Volume Keys")
        self.assertEqual(data["sources"],"Sources")
        self.assertEqual(data["readingGoals"],"Reading goals")
        self.assertEqual(data["exportEpub"],"Export EPUB")
        self.assertEqual(data["appearanceTheme"],"Appearance & Theme")
        self.assertEqual(data["showPageNumber"],"Show Page Number")
        self.assertEqual(data["showCurrentTime"],"Show Current Time")
        self.assertEqual(data["keepScreenOn"],"Keep Screen On")
        self.assertEqual(data["comfortableLayout"],"Comfortable Grid")
        self.assertEqual(data["ruleCount"]["other"],"{0} rules")


class NextReaderTests(unittest.TestCase):
    def test_missing_shelf_labels_are_translated_in_all_three_locales(self):
        _, catalogs = import_catalog.local_only()
        for tag in ("es", "fa", "ar"):
            for key in ("chapterFilterShowAll", "chapterFilterOnly", "hideCategorizedFromAll", "importFile"):
                with self.subTest(tag=tag, key=key):
                    self.assertNotEqual(catalogs[tag][key], catalogs["en"][key])

    def test_fallbacks_must_match_existing_imported_message_signatures(self):
        base = {"en": {"count": "{0} books"}, "es": {"count": "{0} libros"}, "fa": {}}
        for bad in (
            {"missing": {"fa": "Text"}},
            {"count": {"en": "{0} novels"}},
            {"count": {"zz": "{0} books"}},
            {"count": {"es": "Missing count"}},
            {"count": {"fa": "Bad {1}"}},
            {"count": {"fa": {"other": "{0} items"}}},
            {"count": {}},
        ):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                import_catalog.fill_missing(base, bad)

    def test_full_import_and_offline_merge_preserve_upstream_attribution(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "LICENSE").write_bytes((import_catalog.ROOT / "LICENSE").read_bytes())
            specs = root / "catalog.json"
            specs.write_text('{"library":"library_title"}', encoding="utf-8")
            fallbacks = root / "fallbacks.json"
            fallbacks.write_text('{"library":{"fa":"کتابخانه","es":"Biblioteca"}}', encoding="utf-8")
            resources = root / "i18n/src/commonMain/composeResources"
            for catalog in import_catalog.OUTPUT.glob("*.json"):
                tag = "" if catalog.stem == "en" else "-" + catalog.stem
                path = resources / ("values" + tag)
                path.mkdir(parents=True)
                (path / "strings.xml").write_text(
                    '<resources/>' if tag == "-fa" else
                    '<resources><string name="library_title">Library</string></resources>',
                    encoding="utf-8",
                )
            with patch.object(import_catalog, "KEYS", specs), \
                    patch.object(import_catalog, "FALLBACKS", fallbacks), \
                    patch.object(import_catalog, "COVERAGE", root / "coverage.json"), \
                    patch.object(import_catalog, "OUTPUT", root / "out"):
                files, catalogs = import_catalog.generate(root)
                self.assertEqual(catalogs["fa"]["library"], "کتابخانه")
                self.assertEqual(catalogs["es"]["library"], "Library")
                self.assertIn(import_catalog.REVISION, files[import_catalog.OUTPUT / "NOTICE.txt"])
                for path, text in files.items():
                    if path != import_catalog.DART:
                        path.parent.mkdir(exist_ok=True)
                        path.write_text(text, encoding="utf-8")
                offline, merged = import_catalog.local_only()
                self.assertEqual(catalogs, merged)
                for path, text in offline.items():
                    self.assertEqual(files[path], text, path.name)
                fallbacks.write_text('{"library":{"fa":"کتابخانه من"}}', encoding="utf-8")
                self.assertEqual(import_catalog.local_only()[1]["fa"]["library"], "کتابخانه من")
                with patch("sys.argv", ["import_catalog.py", "--local-only", "--check"]):
                    with self.assertRaisesRegex(SystemExit, "fa.json"):
                        import_catalog.main()
                fallbacks.write_text('{}', encoding="utf-8")
                self.assertNotIn("library", import_catalog.local_only()[1]["fa"])
            self.assertIn("String get library", files[import_catalog.DART])
            self.assertNotIn("review.", files[import_catalog.DART])
            self.assertEqual(catalogs["en"]["review.save"], "Save review")
            self.assertEqual(catalogs, import_catalog.merge_local(catalogs))
            (root / "LICENSE").write_text("Different license", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "license differs"):
                import_catalog.generate(root)

    def test_every_local_message_has_a_matching_appstrings_accessor(self):
        _, catalogs = import_catalog.local_only()
        expected = {
            (key, "plural" if isinstance(value, dict) else "text")
            for key, value in catalogs["en"].items() if "." in key
        }
        references = set()
        pattern = re.compile(r"""\b_(text|plural)\(\s*['"]([a-zA-Z0-9]+\.[a-zA-Z0-9.]+)['"]""")
        for part in import_catalog.DART.parent.glob("*.dart"):
            if part.name.endswith(".g.dart"):
                continue
            for kind, key in pattern.findall(part.read_text(encoding="utf-8")):
                references.add((key, kind))
        self.assertEqual(expected, references)

    def test_supplements_are_reproducible_offline(self):
        files, catalogs = import_catalog.local_only()
        self.assertNotIn(import_catalog.DART, files)
        self.assertEqual(catalogs["es"]["review.save"], "Guardar reseña")
        self.assertEqual(catalogs["ar"]["review.stars"]["two"], "نجمتان")
        self.assertEqual(catalogs["fa"]["review.book"], "نقد کتاب")
        for path, text in files.items():
            self.assertEqual(path.read_text(encoding="utf-8"), text, path.name)

    def test_replaces_only_dotted_keys_and_allows_missing_locales(self):
        base = {"en": {"title": "Title", "review.old": "Retired"}, "es": {}, "de": {}}
        with TemporaryDirectory() as folder:
            values = {
                "review.summary": {"en": "{0}: {1}", "es": "{1} · {0}"},
                "review.count": {"en": {"one": "{0} item", "other": "{0} items"}},
            }
            (Path(folder) / "review.json").write_text(json.dumps(values), encoding="utf-8")
            result = import_catalog.merge_local(base, Path(folder))
            self.assertEqual(result["de"], {})
            self.assertEqual(result["es"], {"review.summary": "{1} · {0}"})
            self.assertEqual(result["en"]["title"], "Title")
            self.assertNotIn("review.old", result["en"])
            self.assertEqual(result, import_catalog.merge_local(result, Path(folder)))

    def test_rejects_broken_messages_before_writing_assets(self):
        invalid = [
            {"title": {"en": "Replace an upstream key"}},
            {"other.title": {"en": "Wrong feature"}},
            {"review.title": {"es": "Missing English"}},
            {"review.title": {"en": "English", "zz": "Unknown locale"}},
            {"review.title": {"en": "English", "es": "  "}},
            {"review.title": {"en": "{0}", "es": "{1}"}},
            {"review.title": {"en": "{0}", "es": "Missing argument"}},
            {"review.title": {"en": "{0}", "es": "Unclosed {0"}},
            {"review.title": {"en": "Text", "es": {"other": "{0} items"}}},
            {"review.title": {"en": {"one": "{0} item"}}},
            {"review.title": {"en": {"other": "{0}"}, "es": {"other": "{1}"}}},
            {"review.title": {"en": {"other": "{0}", "three": "{0}"}}},
        ]
        with TemporaryDirectory() as folder:
            path = Path(folder) / "review.json"
            for values in invalid:
                with self.subTest(values=values), self.assertRaises(ValueError):
                    path.write_text(json.dumps(values), encoding="utf-8")
                    import_catalog.merge_local({"en": {}, "es": {}}, Path(folder))
            for duplicate in (
                '{"review.title":{"en":"First"},"review.title":{"en":"Second"}}',
                '{"review.title":{"en":"First","en":"Second"}}',
                '{"review.title":{"en":{"other":"{0}","other":"{0}"}}}',
            ):
                path.write_text(duplicate, encoding="utf-8")
                with self.assertRaisesRegex(ValueError, "Duplicate"):
                    import_catalog.merge_local({"en": {}}, Path(folder))

if __name__ == "__main__":
    unittest.main()
