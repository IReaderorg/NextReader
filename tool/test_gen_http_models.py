"""Contract checks for the plain JSON mirror of bridge types."""
import unittest
import gen_http_models as models


class EnumTest(unittest.TestCase):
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

    def test_nontrivial_enums_require_explicit_wire_support(self):
        with self.assertRaises(ValueError):
            dict(models.parse_enums("enum Flag { one(1), two(2); }"))
