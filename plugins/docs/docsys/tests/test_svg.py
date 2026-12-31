import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

import svgembed

HERE = os.path.dirname(os.path.abspath(__file__))
NS = 'xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"'


def svg(body, root_attrs=""):
    return f'<svg {NS} viewBox="0 0 10 10"{root_attrs}>{body}</svg>'.encode("utf-8")


def ids(markup):
    return re.findall(r' id="([^"]*)"', markup)


def targets(markup):
    found = re.findall(r'href="#([^"]*)"', markup) + re.findall(r"url\(#([^)]*)\)", markup)
    for v in re.findall(r'aria-(?:labelledby|describedby)="([^"]*)"', markup):
        found.extend(v.split())
    return found


class Rejects(unittest.TestCase):
    CASES = {
        "script": '<script>alert(1)</script>',
        "foreignObject": '<foreignObject width="1" height="1"></foreignObject>',
        "image": '<image href="a.png" width="1" height="1"/>',
        "a": '<a href="#x"><rect id="x"/></a>',
        "onload": '<rect onload="alert(1)"/>',
        "onclick upper": '<rect onClick="alert(1)"/>',
        "http href": '<use href="http://example.com/s.svg#a"/>',
        "xlink file": '<use xlink:href="file:///etc/passwd#a"/>',
        "data href": '<use href="data:image/svg+xml;base64,AAAA"/>',
        "url http": '<rect filter="url(http://example.com/f.svg#s)"/>',
        "url data": '<rect fill="url(data:image/png;base64,AA)"/>',
        "style attribute": '<rect style="fill:red"/>',
        "class": '<rect class="c"/>',
        "style class selector": '<style>.c{fill:red}</style>',
        "style url": '<style>rect{fill:url(http://x/y)}</style>',
        "style import": '<style>@import "x.css";</style>',
        "style unknown property": '<style>rect{behavior:x}</style>',
        "style comment": '<style>/* x */rect{fill:red}</style>',
        "undefined ref": '<use href="#nope"/>',
        "foreign namespace": '<x:y xmlns:x="urn:x"/>',
        "mask property": '<rect mask="image-set(\'#a\' 1x)"/>',
        "mask element": '<mask id="m"><rect/></mask>',
        "fill image": '<rect fill="image(\'#a\')"/>',
        "fill keyword then url": '<rect id="a" fill="red url(#a)"/>',
        "style image": '<style>rect{fill:image-set("x.png" 1x)}</style><rect/>',
        "font url text": '<text font-family="url(x)">t</text>',
        "transform url": '<rect transform="url(#a)"/>',
        "empty ids": '<rect id=""/><circle id=""/>',
        "unterminated url": '<rect fill="url(http://example.com/x.svg#p"/>',
        "unterminated local url": '<rect id="p" fill="url(#p"/>',
        "url with fallback": '<rect id="p" fill="url(#p) url(http://x/y)"/>',
        "duplicate id": '<rect id="a"/><circle id="a"/>',
        "style media": '<style media="print">rect{fill:red}</style>',
        "style child": '<style><rect/></style>',
        "url upper case": '<rect fill="URL(http://example.com/x.svg#p)"/>',
        "css escape": '<rect fill="u\\72l(http://example.com/x.svg#p)"/>',
        "cr in id": '<rect id="a&#13;"/>',
        "ids differing in cr and lf": '<rect id="a&#xD;"/><circle id="a&#10;"/>',
        "cr in text": '<text>a&#13;b</text>',
        "cr in tail": '<g><rect/>a&#xd;</g>',
        "style important": '<style>rect{opacity:0.5 !important}</style><rect/>',
        "style important no space": '<style>rect{opacity:0.5!important}</style><rect/>',
        "style empty value": '<style>rect{opacity:}</style><rect/>',
        "style unterminated string": '<style>text{font-family:"A;opacity:0.5}</style><text>t</text>',
    }

    def test_rejects(self):
        for name, body in sorted(self.CASES.items()):
            with self.subTest(name), self.assertRaises(svgembed.SvgError):
                svgembed.embed(svg(body), "f1-")

    def test_root_must_be_svg(self):
        with self.assertRaisesRegex(svgembed.SvgError, "root element"):
            svgembed.embed(b'<g xmlns="http://www.w3.org/2000/svg"><rect/></g>', "f1-")
        with self.assertRaisesRegex(svgembed.SvgError, "root element"):
            svgembed.embed(b'<style xmlns="http://www.w3.org/2000/svg">svg{fill:red}</style>', "f1-")

    def test_utf16_without_bom_and_other_encodings_are_rejected(self):
        body = svg("<rect/>").decode("utf-8")
        for data in (body.encode("utf-16-le"), body.encode("utf-16-be"),
                     ('<?xml version="1.0" encoding="ISO-8859-1"?>' + body).encode("utf-8")):
            with self.assertRaises(svgembed.SvgError):
                svgembed.embed(data, "f1-")
        svgembed.embed(('<?xml version="1.0" encoding="UTF-8"?>' + body).encode("utf-8"), "f1-")

    def test_skill_documents_the_new_import_route(self):
        skill = os.path.join(os.path.dirname(os.path.dirname(HERE)), "skills", "uml-svg", "SKILL.md")
        if not os.path.isfile(skill):
            self.skipTest("SKIP: the uml-svg skill is not next to this copy of docsys")
        with open(skill, encoding="utf-8") as f:
            text = f.read()
        self.assertIn("`${CLAUDE_PLUGIN_ROOT}/docsys/diagrams` を `sys.path` に追加", text)
        scripts = os.path.join(os.path.dirname(skill), "scripts")
        self.assertFalse(os.path.exists(os.path.join(scripts, "diagsvg.py")))
        self.assertFalse(os.path.exists(os.path.join(scripts, "pkgplan.py")))

    def test_skill_examples_pass_the_allowlist(self):
        examples = os.path.join(os.path.dirname(os.path.dirname(HERE)), "skills", "uml-svg", "examples")
        if not os.path.isdir(examples):
            self.skipTest("SKIP: the uml-svg skill is not next to this copy of docsys")
        paths = sorted(os.path.join(d, n) for d, _, ns in os.walk(examples) for n in ns if n.endswith(".svg"))
        self.assertTrue(paths)
        for path in paths:
            with self.subTest(path), open(path, "rb") as f:
                svgembed.embed(f.read(), "f1-")

    def test_utf16_is_rejected(self):
        data = '<?xml version="1.0" encoding="UTF-16"?>'.encode("utf-16") + svg("<rect/>").decode().encode("utf-16")
        with self.assertRaises(svgembed.SvgError):
            svgembed.embed(data, "f1-")

    def test_doctype_and_entity(self):
        data = b'<!DOCTYPE svg [<!ENTITY a "x">]>' + svg("<text>&a;</text>")
        with self.assertRaisesRegex(svgembed.SvgError, "DOCTYPE"):
            svgembed.embed(data, "f1-")


class Rewrites(unittest.TestCase):
    def test_style_becomes_presentation_attributes(self):
        out = svgembed.embed(svg('<style>text{font-family:"A B",sans-serif;} rect, circle {fill:#fff}</style>'
                                 '<text x="1">t</text><rect fill="red"/><circle r="1"/>'), "f1-")
        self.assertNotIn("<style", out)
        self.assertIn('<text x="1" font-family="&quot;A B&quot;,sans-serif">t</text>', out)
        self.assertIn('<rect fill="#fff">', out)
        self.assertIn('<circle r="1" fill="#fff">', out)

    def test_style_semicolon_inside_a_string_does_not_split(self):
        out = svgembed.embed(svg("<style>text{font-family:'X\"Y',\"A;opacity:0.5;font-family:B\",'C\"D'}</style>"
                                 "<text>t</text>"), "f1-")
        self.assertNotIn(' opacity="', out)
        self.assertIn('font-family="\'X&quot;Y\',&quot;A;opacity:0.5;font-family:B&quot;,\'C&quot;D\'"', out)

    def test_style_other_quote_inside_a_string(self):
        out = svgembed.embed(svg('<style>text{font-family:"O\'Brien",sans-serif}</style><text>t</text>'), "f1-")
        self.assertIn('font-family="&quot;O\'Brien&quot;,sans-serif"', out)

    def test_prefix_applies_to_ids_and_every_reference(self):
        out = svgembed.embed(svg(
            '<title id="t">T</title><desc id="d">D</desc>'
            '<defs><marker id="m"><path d="M0,0"/></marker><filter id="s"><feDropShadow dx="1"/></filter>'
            '<symbol id="i"><rect/></symbol></defs>'
            '<use href="#i"/><use xlink:href="#i"/><path marker-end="url(#m)" filter="url( #s )"/>',
            ' role="img" aria-labelledby="t d" aria-describedby="d"'), "f7-")
        self.assertEqual(sorted(ids(out)), ["f7-d", "f7-i", "f7-m", "f7-s", "f7-t"])
        self.assertIn('aria-labelledby="f7-t f7-d"', out)
        self.assertIn('aria-describedby="f7-d"', out)
        self.assertIn('<use href="#f7-i">', out)
        self.assertIn('<use xlink:href="#f7-i">', out)
        self.assertIn('marker-end="url(#f7-m)" filter="url(#f7-s)"', out)

    def test_quoted_local_url_is_accepted(self):
        out = svgembed.embed(svg('<filter id="s"/><rect filter="url(\'#s\')"/><rect filter=\'url("#s")\'/>'), "f1-")
        self.assertEqual(out.count('filter="url(#f1-s)"'), 2)

    def test_upper_case_url_gets_the_prefix(self):
        out = svgembed.embed(svg('<filter id="s"/><rect filter="URL(#s)"/>'), "f1-")
        self.assertIn('filter="url(#f1-s)"', out)

    def test_crlf_input_gives_the_same_output(self):
        with open(os.path.join(HERE, "docs", "figures", "activity.svg"), "rb") as f:
            data = f.read().replace(b"\r\n", b"\n")
        self.assertEqual(svgembed.embed(data, "f1-"), svgembed.embed(data.replace(b"\n", b"\r\n"), "f1-"))

    def test_same_figure_twice_has_unique_ids(self):
        with open(os.path.join(HERE, "docs", "figures", "activity.svg"), "rb") as f:
            data = f.read()
        first, second = svgembed.embed(data, "f1-"), svgembed.embed(data, "f2-")
        all_ids = ids(first) + ids(second)
        self.assertEqual(len(all_ids), len(set(all_ids)))
        for markup, prefix in ((first, "f1-"), (second, "f2-")):
            self.assertTrue(set(targets(markup)) <= set(ids(markup)))
            self.assertTrue(all(t.startswith(prefix) for t in targets(markup)))
            for kind in ("marker-end=", "url(#" + prefix + "shadow)", '<use href="#' + prefix + 'i-'):
                self.assertIn(kind, markup)

    def test_diagsvg_output_passes_the_allowlist(self):
        sys.path.insert(0, os.path.join(os.path.dirname(HERE), "diagrams"))
        import diagsvg
        import pkgplan  # noqa: F401
        d = diagsvg.Doc("UML テスト")
        d.box(10, 200, 200, 100, "箱")
        d.edge([(10, 400), (300, 400)])
        d.icon("gear", 500, 500)
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        path = os.path.join(tmp, "x.svg")
        d.save(path)
        with open(path, "rb") as f:
            out = svgembed.embed(f.read(), "f1-")
        self.assertIn('url(#f1-arrow)', out)


class Diagrams(unittest.TestCase):
    """Output of diagrams/diagsvg.py and diagrams/pkgplan.py."""

    PLAN = {
        "title": "T1 plan", "package": "P",
        "groups": [("G1", [("n1", "one", "reuse", "note"), ("n2", "two", "out", "")]), ("G2", [])],
        "boxes": [("b1", "B1", ["line"], "pkg"), ("b2", "B2", [], "ref")],
        "arrows": [("n1", "b1", "out"), ("n2", "b2", "in")],
    }
    MIGRATION = {
        "title": "T2 migration", "left": [("L", ["a", "b"], "pkg")], "right": ["r1", "r2"],
        "moves": [(0, 0, 1, "label"), (0, 1, 0)], "footer": "F",
    }

    @classmethod
    def setUpClass(cls):
        sys.path.insert(0, os.path.join(os.path.dirname(HERE), "diagrams"))
        import pkgplan
        cls.pkgplan = pkgplan

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)

    def read(self, path):
        # The files are written in text mode, so Windows writes CRLF.
        with open(path, "rb") as f:
            return f.read().replace(b"\r\n", b"\n")

    def draw(self, function, spec):
        path = os.path.join(self.tmp, "x.svg")
        self.assertEqual(function(spec, path), path)
        return self.read(path).decode("utf-8")

    def test_example_scripts_reproduce_the_committed_figures(self):
        docsys = os.path.dirname(HERE)
        relative = os.path.join("skills", "uml-svg", "examples")
        examples = os.path.join(os.path.dirname(docsys), relative)
        if not os.path.isdir(examples):
            self.skipTest("SKIP: the uml-svg skill is not next to this copy of docsys")
        # The scripts write to out/ next to themselves and find docsys by a relative path. Without the
        # committed out/ in the copy, a figure that a script no longer writes is reported as missing.
        shutil.copytree(os.path.join(docsys, "diagrams"), os.path.join(self.tmp, "docsys", "diagrams"),
                        ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copytree(examples, os.path.join(self.tmp, relative), ignore=shutil.ignore_patterns("out"))
        for example, count in (("uml", 8), ("package-plan", 2)):
            script = os.path.join(self.tmp, relative, example, "diagrams.py")
            run = subprocess.run([sys.executable, "-X", "utf8", "-I", "-B", script], capture_output=True, timeout=120)
            self.assertEqual(run.returncode, 0, run.stderr.decode("utf-8", "replace"))
            committed = os.path.join(examples, example, "out")
            names = sorted(n for n in os.listdir(committed) if n.endswith(".svg"))
            self.assertEqual(len(names), count)
            generated = os.path.join(os.path.dirname(script), "out")
            self.assertEqual(sorted(os.listdir(generated)), names)
            for name in names:
                with self.subTest(example=example, name=name):
                    same = self.read(os.path.join(generated, name)) == self.read(os.path.join(committed, name))
                    self.assertTrue(same, "the generated figure differs from the committed one")

    def test_package_diagram_height_follows_the_content(self):
        pattern = re.compile(r'viewBox="0 0 1448 (\d+)" width="1448" height="(\d+)">.*'
                             r'\n<rect width="1448" height="(\d+)" fill="#fff"/>\n', re.S)
        taller_plan = dict(self.PLAN, groups=[("G1", self.PLAN["groups"][0][1] * 2), ("G2", [])])
        taller_migration = dict(self.MIGRATION, right=["r1", "r2", "r3", "r4"])
        for function, spec, taller in ((self.pkgplan.plan_diagram, self.PLAN, taller_plan),
                                       (self.pkgplan.migration_diagram, self.MIGRATION, taller_migration)):
            with self.subTest(function.__name__):
                heights = []
                for s in (spec, taller):
                    found = pattern.search(self.draw(function, s))
                    self.assertIsNotNone(found)
                    self.assertEqual(len(set(found.groups())), 1)
                    heights.append(int(found.group(1)))
                self.assertGreater(heights[1], heights[0])

    def test_package_diagram_writes_a_carriage_return_in_a_label_as_lf(self):
        self.assertEqual(self.draw(self.pkgplan.plan_diagram, dict(self.PLAN, notes=["a\rb", "c\r\nd"])),
                         self.draw(self.pkgplan.plan_diagram, dict(self.PLAN, notes=["a\nb", "c\nd"])))

    def test_plan_arrow_accepts_the_box_id_first(self):
        swapped = dict(self.PLAN, arrows=[("b1", "n1", "out"), ("b2", "n2", "in")])
        self.assertEqual(self.draw(self.pkgplan.plan_diagram, swapped),
                         self.draw(self.pkgplan.plan_diagram, self.PLAN))

    def test_plan_arrow_with_an_unknown_id(self):
        for arrow in (("n1", "nope", "out"), ("nope", "b1", "in"), ("nope", "n1", "out")):
            with self.subTest(arrow), self.assertRaises(KeyError) as caught:
                self.draw(self.pkgplan.plan_diagram, dict(self.PLAN, arrows=[arrow]))
            self.assertEqual(caught.exception.args, (f"arrow {arrow[:2]}: 節 id か箱 id が見つからない",))


if __name__ == "__main__":
    unittest.main()
