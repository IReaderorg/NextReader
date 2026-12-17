import json
from pathlib import Path
import unittest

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

if __name__ == "__main__":
    unittest.main()
