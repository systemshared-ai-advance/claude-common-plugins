import glob
import json
import os
import shutil
import tempfile
import unittest

import docgen
import schemacheck

DOCSYS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class Loading(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)

    def load(self, schema):
        path = os.path.join(self.dir, "s.json")
        with open(path, "w", encoding="utf-8") as f:
            json.dump(schema, f)
        return schemacheck.load(path)

    def test_shipped_schemas_load(self):
        for path in sorted(glob.glob(os.path.join(DOCSYS, "schemas", "*.json"))):
            schemacheck.load(path)

    def test_unknown_keyword_is_rejected(self):
        for bad in ({"oneOf": []}, {"type": "object", "properties": {"a": {"minimum": 1}}},
                    {"$defs": {"x": {"format": "date"}}}, {"description": "x"}):
            with self.subTest(bad), self.assertRaisesRegex(schemacheck.SchemaError, "unknown"):
                self.load(bad)

    def test_ref_must_be_local_defs(self):
        for ref in ("other.json#/$defs/a", "#/definitions/a", "#/$defs/missing", "http://x/s.json"):
            with self.subTest(ref), self.assertRaises(schemacheck.SchemaError):
                self.load({"$ref": ref, "$defs": {"a": {"type": "string"}}})

    def test_circular_ref_is_rejected(self):
        schema = {"$defs": {"a": {"type": "array", "items": {"$ref": "#/$defs/b"}},
                            "b": {"type": "object", "properties": {"x": {"$ref": "#/$defs/a"}}}}}
        with self.assertRaisesRegex(schemacheck.SchemaError, "circular"):
            self.load(schema)
        with self.assertRaisesRegex(schemacheck.SchemaError, "circular"):
            self.load({"$defs": {"a": {"type": "array", "items": {"$ref": "#/$defs/a"}}}})

    def test_enum_only_on_scalars(self):
        for t in ("array", "object"):
            with self.subTest(t), self.assertRaisesRegex(schemacheck.SchemaError, "enum"):
                self.load({"type": t, "enum": [[]]})

    def test_enum_needs_an_explicit_scalar_type(self):
        with self.assertRaisesRegex(schemacheck.SchemaError, "enum"):
            self.load({"enum": ["a"]})
        self.load({"type": "string", "enum": ["a"]})

    def test_type_must_be_known(self):
        for t in ("null", "", ["string", "null"], [""]):
            with self.subTest(t), self.assertRaisesRegex(schemacheck.SchemaError, "unsupported type"):
                self.load({"type": t})
        with self.assertRaisesRegex(schemacheck.SchemaError, "enum needs an explicit scalar type"):
            self.load({"type": [], "enum": ["a"]})
        self.load({"type": ["string", "integer"], "enum": ["a"]})

    def test_a_schema_must_be_an_object(self):
        with self.assertRaisesRegex(schemacheck.SchemaError, r"\(root\)\.a: a schema must be an object"):
            self.load({"type": "object", "properties": {"a": "string"}})

    def test_ref_with_trailing_newline_is_rejected(self):
        with self.assertRaises(schemacheck.SchemaError):
            self.load({"$ref": "#/$defs/a\n", "$defs": {"a": {"type": "string"}}})

    def test_additional_properties_must_be_false(self):
        with self.assertRaises(schemacheck.SchemaError):
            self.load({"type": "object", "additionalProperties": True})


def check(schema, value):
    errs = []
    out = schemacheck.validate(schema, schema, value, (), errs)
    first = min((e[0] for e in errs), default=None)
    return out, [(p, m) for ph, p, m in errs if ph == first], first


class Phases(unittest.TestCase):
    S = {"type": "object", "required": ["n", "s"], "additionalProperties": False,
         "properties": {"n": {"type": "integer"}, "s": {"type": "string", "enum": ["a"]},
                        "b": {"type": "boolean"}, "l": {"type": "array", "minItems": 1}}}

    def test_conversion_only_when_schema_says(self):
        out, errs, _ = check(self.S, {"n": "12", "s": "a", "b": "true"})
        self.assertEqual((out, errs), ({"n": 12, "s": "a", "b": True}, []))

    def test_structure_errors_of_one_object(self):
        self.assertEqual(check(self.S, {"extra": "1", "l": []})[1],
                         [((), "missing required key 'n'"), ((), "missing required key 's'"),
                          (("extra",), "unknown key 'extra'"), (("l",), "needs at least 1 item(s)")])

    def test_conversion_error_comes_first(self):
        _, errs, phase = check(self.S, {"n": "x", "s": [], "extra": "1"})
        self.assertEqual((phase, errs), (2, [(("n",), "cannot convert 'x' to integer")]))

    def test_type_before_structure_before_values(self):
        self.assertEqual(check(self.S, {"n": "1", "s": [], "extra": "1"})[2], 3)
        self.assertEqual(check(self.S, {"n": "1", "s": "z", "extra": "1"})[2], 4)
        self.assertEqual(check(self.S, {"n": "1", "s": "z", "l": []})[2], 4)
        self.assertEqual(check(self.S, {"n": "1", "s": "z"})[2], 5)
        self.assertEqual(check(self.S, {"n": "1", "s": "a" * 200})[2], 5)

    def test_type_may_be_a_list(self):
        s = {"type": ["string", "object"]}
        self.assertEqual(check(s, "a")[1], [])
        self.assertEqual(check(s, {"k": "v"})[1], [])
        self.assertEqual(check(s, ["a"])[1:], ([((), "expected string or object, got array")], 3))

    def test_enum_tells_booleans_from_integers(self):
        s = {"type": ["integer", "boolean"]}
        self.assertEqual(check({**s, "enum": [True]}, "1")[2], 5)
        self.assertEqual(check({**s, "enum": [1]}, "true")[2], 5)
        self.assertEqual(check({**s, "enum": [True]}, "true")[1], [])
        self.assertEqual(check({**s, "enum": [1]}, "1")[1], [])

    def test_uniform_constraints_last(self):
        s = {"type": "string"}
        self.assertEqual(check(s, "あ" * schemacheck.MAX_CHARS)[1], [])
        self.assertEqual(check(s, "あ" * (schemacheck.MAX_CHARS + 1))[2], 6)
        self.assertEqual(check(s, "一文目。二文目。")[2], 6)
        self.assertEqual(check(s, "一文だけ。")[1], [])
        self.assertEqual(check(s, "a\nb")[2], 6)

    def test_huge_integer_is_a_conversion_error(self):
        _, errs, phase = check({"type": "integer"}, "9" * 40)
        self.assertEqual(phase, 2)

    def test_uniform_checks_keys_and_unicode_line_separators(self):
        self.assertEqual(check({"type": "string"}, "a\u2028b")[2], 6)
        self.assertEqual(check({"type": "string"}, "a\u2029b")[2], 6)
        self.assertEqual(check({"type": "string"}, "a\x85b")[2], 6)
        _, errs, phase = check({"type": "object"}, {"a": ["x" * 161]})
        self.assertEqual((phase, errs[0][0]), (6, ("a", 0)))
        _, errs, phase = check({"type": "object"}, {"k" * 161: "v"})
        self.assertEqual((phase, errs[0][0]), (6, ("k" * 161,)))

    def test_pattern_and_max_length(self):
        s = {"type": "string", "pattern": "^D-[0-9]+$", "maxLength": 4}
        self.assertEqual(check(s, "D-1")[1], [])
        self.assertEqual(check(s, "X-1")[2], 5)
        self.assertEqual(check(s, "D-12345")[2], 5)


class SelectionTable(unittest.TestCase):
    def test_every_table_entry_points_to_a_definition(self):
        for (schema_value, kind, block), (name, pointer) in sorted(docgen.BLOCKS.items()):
            root = docgen.schema(name)
            self.assertIn(pointer, root["$defs"], (schema_value, kind, block))
        for name in docgen.FRAME.values():
            docgen.schema(name)

    def test_every_kind_has_a_schema(self):
        kinds = docgen.schema("doc.schema.json")["properties"]["kind"]["enum"]
        self.assertEqual(sorted(kinds), sorted(docgen.KIND_BLOCKS))
        for kind in kinds:
            self.assertTrue(os.path.isfile(os.path.join(DOCSYS, "schemas", kind + ".schema.json")), kind)


if __name__ == "__main__":
    unittest.main()
