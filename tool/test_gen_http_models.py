"""Contract checks for the plain JSON mirror of bridge types."""
import unittest
import gen_http_models as models


class EnumTest(unittest.TestCase):
    def test_escaped_field_names_round_trip_on_the_original_wire_keys(self):
        result = models.emit_class("Track", [("String", "extension_"), ("bool", "deferred_")], {})
        for key in ("extension", "deferred"):
            self.assertIn(f"final {'String' if key == 'extension' else 'bool'} {key}_;", result)
            self.assertIn(f"{key}_: json['{key}']", result)
            self.assertIn(f"'{key}': {key}_", result)
            self.assertNotIn(f"'{key}_'", result)

    def test_nullable_nested_values_can_round_trip(self):
        output = models.emit_class(
            "Shelf", [("Book?", "resume"), ("List<Book>?", "items")], {}
        )
        self.assertIn("json['resume'] == null ? null : Book.fromJson", output)
        self.assertIn("'resume': resume?.toJson()", output)
        self.assertIn("'items': items?.map((e) => e.toJson()).toList()", output)
        self.assertEqual(models.to_json_expr("Uint32List?", "ids", {}), "ids?.toList()")

    def test_named_variants_use_serde_camel_case_names(self):
        source = """enum HealthReason {
  errorPage,
  tooShort,
  html,
}
"""
        enums = dict(models.parse_enums(source))
        self.assertEqual(enums, {"HealthReason": ["errorPage", "tooShort", "html"]})
        output = models.emit_class("Issue", [("HealthReason", "reason")], enums)
        self.assertIn("HealthReason.values.byName(json['reason'] as String)", output)
        self.assertIn("'reason': reason.name", output)

    def test_dart_keyword_escapes_do_not_change_transport_names(self):
        names = ["auth", "library_"]
        declaration = models.emit_enum("Project", names)
        self.assertIn("library_('library')", declaration)
        output = models.emit_class(
            "Settings",
            [("Project", "project"), ("Project?", "selection"), ("List<Project>", "projects")],
            {"Project": names},
        )
        self.assertIn("Project.fromWire(json['project'] as String)", output)
        self.assertIn("'selection': selection?.wireName", output)
        self.assertIn("Project.fromWire(e as String)", output)
        self.assertIn("projects.map((e) => e.wireName)", output)

    def test_project_lists_preserve_enum_names_without_object_codecs(self):
        output = models.emit_class(
            "Access", [("List<Project>", "projects"), ("List<Project>?", "roles")],
            {"Project": ["auth", "bookReviews"]},
        )
        self.assertIn("Project.values.byName(e as String)", output)
        self.assertIn("'projects': projects.map((e) => e.name).toList()", output)
        self.assertIn("'roles': roles?.map((e) => e.name).toList()", output)

    def test_nontrivial_enums_require_explicit_wire_support(self):
        with self.assertRaises(ValueError):
            dict(models.parse_enums("enum Flag { one(1), two(2); }"))
