"""Error messages of svgembed.embed and the order of its checks; test_svg.py covers the accepted output."""
import unittest

import svgembed
import test_svg

CR = "carriage returns (&#13;) are not allowed"
RESOURCE = ": only a keyword, a color or a single url(#id) is allowed"
STYLE_FORM = "<style> must contain only 'element{property:value;...}' rules"
STYLE_EMPTY = "<style> must have no attributes and no child elements"


class Messages(unittest.TestCase):
    MESSAGES = {  # name of a case in test_svg.Rejects.CASES: the whole message
        "script": "element <script> is not allowed",
        "foreignObject": "element <foreignObject> is not allowed",
        "image": "element <image> is not allowed",
        "a": "element <a> is not allowed",
        "onload": "event attribute 'onload' on <rect> is not allowed",
        "onclick upper": "event attribute 'onClick' on <rect> is not allowed",
        "http href": "href='http://example.com/s.svg#a': only local references '#id' are allowed",
        "xlink file": "xlink:href='file:///etc/passwd#a': only local references '#id' are allowed",
        "data href": "href='data:image/svg+xml;base64,AAAA': only local references '#id' are allowed",
        "url http": "filter='url(http://example.com/f.svg#s)'" + RESOURCE,
        "url data": "fill='url(data:image/png;base64,AA)'" + RESOURCE,
        "style attribute": "attribute 'style' on <rect> is not allowed",
        "class": "attribute 'class' on <rect> is not allowed",
        "style class selector": STYLE_FORM,
        "style url": "<style> declaration 'fill:url(http://x/y)' is not allowed",
        "style import": STYLE_FORM,
        "style unknown property": "<style> declaration 'behavior:x' is not allowed",
        "style comment": STYLE_FORM,
        "undefined ref": "reference to undefined id 'nope'",
        "foreign namespace": "element '{urn:x}y' is not in the SVG namespace",
        "mask property": "attribute 'mask' on <rect> is not allowed",
        "mask element": "element <mask> is not allowed",
        "fill image": "fill=\"image('#a')\"" + RESOURCE,
        "fill keyword then url": "fill='red url(#a)'" + RESOURCE,
        "style image": "fill='image-set(\"x.png\" 1x)'" + RESOURCE,
        "font url text": "font-family='url(x)': url, image and '(' are not allowed in this attribute",
        "transform url": "transform='url(#a)' is not allowed",
        "empty ids": "empty id is not allowed",
        "unterminated url": "fill='url(http://example.com/x.svg#p'" + RESOURCE,
        "unterminated local url": "fill='url(#p'" + RESOURCE,
        "url with fallback": "fill='url(#p) url(http://x/y)'" + RESOURCE,
        "duplicate id": "duplicate id 'a'",
        "style media": STYLE_EMPTY,
        "style child": STYLE_EMPTY,
        "url upper case": "fill='URL(http://example.com/x.svg#p)'" + RESOURCE,
        "css escape": "fill: backslashes are not allowed in attribute values",
        "cr in id": CR,
        "ids differing in cr and lf": CR,
        "cr in text": CR,
        "cr in tail": CR,
        "style important": "<style> declaration 'opacity:0.5 !important' is not allowed",
        "style important no space": "<style> declaration 'opacity:0.5!important' is not allowed",
        "style empty value": "<style> declaration 'opacity:' is not allowed",
        "style unterminated string": "<style> has an unterminated string",
    }

    def assert_error(self, data, message):
        with self.assertRaises(svgembed.SvgError) as caught:
            svgembed.embed(data, "f1-")
        self.assertEqual(str(caught.exception), message)

    def test_each_rejected_case_fails_for_its_own_reason(self):
        self.assertEqual(sorted(self.MESSAGES), sorted(test_svg.Rejects.CASES))
        for name, message in self.MESSAGES.items():
            with self.subTest(name):
                self.assert_error(test_svg.svg(test_svg.Rejects.CASES[name]), message)

    def test_more_messages(self):
        self.assert_error(b"\xff", "the file is not UTF-8")
        self.assert_error(b"<svg>\x00</svg>", "the file must be UTF-8 without NUL characters")
        self.assert_error(b"<svg><g></svg>", "not well-formed XML: mismatched tag: line 1, column 10")
        self.assert_error(b"<svg/>", "the root element must be <svg>")
        self.assert_error(test_svg.svg('<rect xml:space="preserve"/>'),
                          "attribute '{http://www.w3.org/XML/1998/namespace}space' is not allowed")
        self.assert_error(test_svg.svg("<style>rect,script{fill:red}</style>"),
                          "<style> selector 'script' is not an allowed element name")


class Order(unittest.TestCase):
    """Each input breaks two rules; the earlier check decides the message."""

    CASES = (
        ("carriage return before elements", "<script/><text>&#13;</text>", CR),
        ("elements before <style>", "<style>.c{fill:red}</style><script/>", "element <script> is not allowed"),
        ("elements before attributes", '<rect onload="x"/><script/>', "element <script> is not allowed"),
        ("<style> before attributes", '<rect onload="x"/><style>.c{fill:red}</style>', STYLE_FORM),
        ("first <style> before the second", "<style>.c{fill:red}</style><style media='x'/>", STYLE_FORM),
        ("attributes before ids", '<rect id="a"/><rect id="a"/><rect onload="x"/>',
         "event attribute 'onload' on <rect> is not allowed"),
        ("empty id before duplicate id", '<rect id="a"/><rect id="a"/><rect id=""/>', "empty id is not allowed"),
        ("ids before references", '<use href="#nope"/><rect id="a"/><rect id="a"/>', "duplicate id 'a'"),
    )

    def test_order(self):
        for name, body, message in self.CASES:
            with self.subTest(name), self.assertRaises(svgembed.SvgError) as caught:
                svgembed.embed(test_svg.svg(body), "f1-")
            self.assertEqual(str(caught.exception), message, name)

    def test_a_disallowed_element_without_any_style_element_is_rejected(self):
        for body in ("<script/>", "<g><g><script/></g></g>", "<defs><foreignObject/></defs>"):
            with self.subTest(body), self.assertRaisesRegex(svgembed.SvgError, "is not allowed"):
                svgembed.embed(test_svg.svg(body), "f1-")

    def test_values_from_style_are_checked_like_attributes(self):
        with self.assertRaisesRegex(svgembed.SvgError, "only a keyword, a color or a single url"):
            svgembed.embed(test_svg.svg('<rect/><style>rect{filter:image-set("x" 1x)}</style>'), "f1-")


if __name__ == "__main__":
    unittest.main()
