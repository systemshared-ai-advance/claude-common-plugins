import glob
import json
import os
import unittest

import yamlsub

HERE = os.path.dirname(os.path.abspath(__file__))


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


class AcceptReject(unittest.TestCase):
    def test_accept_fixtures(self):
        files = sorted(glob.glob(os.path.join(HERE, "yaml", "accept", "*.yaml")))
        self.assertGreaterEqual(len(files), 5)
        for path in files:
            with self.subTest(os.path.basename(path)):
                value, _ = yamlsub.parse(read(path))
                self.assertEqual(value, json.loads(read(path[:-5] + ".json")))

    def test_reject_fixtures(self):
        files = sorted(glob.glob(os.path.join(HERE, "yaml", "reject", "*.yaml")))
        self.assertGreaterEqual(len(files), 10)
        for path in files:
            with self.subTest(os.path.basename(path)):
                text = read(path)
                expect = text.splitlines()[0].split("# expect: ", 1)[1]
                with self.assertRaises(yamlsub.YamlError) as cm:
                    yamlsub.parse(text)
                self.assertIn(expect, str(cm.exception))


class Behaviour(unittest.TestCase):
    def test_scalars_are_strings(self):
        value, _ = yamlsub.parse("a: 1\nb:\n  - true\n  - 2.5\n")
        self.assertEqual(value, {"a": "1", "b": ["true", "2.5"]})

    def test_line_numbers(self):
        _, lines = yamlsub.parse("a: 1\n# c\nb:\n  - x\n  - k: v\n")
        self.assertEqual(lines[("b", 1, "k")], 5)
        self.assertEqual(lines[("b", 0)], 4)

    def test_crlf_is_accepted(self):
        self.assertEqual(yamlsub.parse("a: 1\r\nb: 2\r\n")[0], {"a": "1", "b": "2"})

    def test_nesting_depth_is_limited(self):
        deep = "".join("  " * i + "- \n" for i in range(40)) + "  " * 40 + "- x\n"
        with self.assertRaisesRegex(yamlsub.YamlError, "nesting deeper than"):
            yamlsub.parse(deep)
        nested = "".join("  " * i + f"k{i}:\n" for i in range(10)) + "  " * 10 + "v: x\n"
        self.assertEqual(yamlsub.parse(nested)[1][tuple(f"k{i}" for i in range(10)) + ("v",)], 11)

    def test_input_without_content_is_an_empty_mapping(self):
        for text in ("", "\n", "# c\n  # d\n"):
            with self.subTest(text):
                self.assertEqual(yamlsub.parse(text), ({}, {}))

    def test_bom_is_rejected(self):
        with self.assertRaises(yamlsub.YamlError):
            yamlsub.parse("\ufeffa: 1\n")


if __name__ == "__main__":
    unittest.main()
