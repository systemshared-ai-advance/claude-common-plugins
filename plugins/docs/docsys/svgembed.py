"""Check an SVG file against the allowlist and return markup safe to inline in HTML.

Each embedding gets a prefix; id, href="#...", xlink:href, url(#...), aria-labelledby and
aria-describedby are rewritten together so two copies of one figure do not share ids.
"""
import re
import xml.etree.ElementTree as ET

SVG = "{http://www.w3.org/2000/svg}"
XLINK_HREF = "{http://www.w3.org/1999/xlink}href"

ELEMENTS = {
    "svg", "g", "defs", "symbol", "use", "title", "desc", "path", "rect", "circle", "ellipse",
    "line", "polyline", "polygon", "text", "tspan", "marker", "filter", "feDropShadow",
    "feGaussianBlur", "feOffset", "feFlood", "feBlend", "feComposite", "feMerge", "feMergeNode",
    "linearGradient", "radialGradient", "stop", "clipPath", "pattern",
}
PRESENTATION = {
    "fill", "fill-opacity", "fill-rule", "stroke", "stroke-width", "stroke-linecap",
    "stroke-linejoin", "stroke-dasharray", "stroke-dashoffset", "stroke-opacity",
    "stroke-miterlimit", "opacity", "clip-path", "clip-rule", "filter", "marker-start",
    "marker-mid", "marker-end", "font-family", "font-size", "font-weight", "font-style",
    "text-anchor", "dominant-baseline", "alignment-baseline", "baseline-shift", "letter-spacing",
    "word-spacing", "text-decoration", "visibility", "display", "paint-order", "vector-effect",
    "color", "flood-color", "flood-opacity", "stop-color", "stop-opacity",
}
ATTRIBUTES = PRESENTATION | {
    "id", "role", "aria-label", "aria-labelledby", "aria-describedby", "aria-hidden",
    "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry", "fx", "fy", "width", "height",
    "d", "points", "pathLength", "transform", "viewBox", "preserveAspectRatio", "dx", "dy",
    "rotate", "textLength", "lengthAdjust", "href", "xlink:href", "refX", "refY", "markerWidth",
    "markerHeight", "markerUnits", "orient", "filterUnits", "primitiveUnits", "stdDeviation", "in",
    "in2", "result", "mode", "operator", "offset", "gradientUnits", "gradientTransform",
    "spreadMethod", "clipPathUnits", "patternUnits",
    "patternContentUnits", "patternTransform",
}
ID_LISTS = ("aria-labelledby", "aria-describedby")
RESOURCE = {"fill", "stroke", "filter", "clip-path", "marker-start", "marker-mid", "marker-end"}
SAFE_RESOURCE = re.compile(r"[A-Za-z]+|#[0-9A-Fa-f]{3,8}|rgba?\([0-9., %]+\)")
TRANSFORM = re.compile(r"[A-Za-z0-9(),.\s+-]*")
LOCAL_URL = re.compile(r"\s*url\(\s*([\"']?)#([^\s\"'()\\]+)\1\s*\)\s*", re.I)
RULE = re.compile(r"\s*([A-Za-z][A-Za-z, ]*?)\s*\{([^{}]*)\}\s*")
BAD_STYLE_VALUE = re.compile(r"url\(|\\|@|<|>|!|expression|/\*", re.I)


class SvgError(Exception):
    pass


def embed(data, prefix):
    """data: SVG file bytes. Return the <svg> element as a str with ids prefixed."""
    root = _parse(data)
    # The steps below rely on this check: every element is in the allowlist or is <style>.
    for el in root.iter():
        _check_element(el)
    _inline_styles(root)
    for el in root.iter():
        for key, value in el.attrib.items():
            _check_attr(_local(el), _attr_name(key), value)
    ids = _ids(root)
    for el in root.iter():
        for key, value in list(el.attrib.items()):
            el.set(key, _rewrite(_attr_name(key), value, prefix, ids))
    return _serialize(root)


def _parse(data):
    """Return the root element; reject encodings, declarations and characters that are not allowed."""
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        raise SvgError("the file is not UTF-8") from None
    if "\x00" in text or re.search(r"encoding\s*=\s*[\"'](?!utf-8[\"'])", text[:200], re.I):
        raise SvgError("the file must be UTF-8 without NUL characters")
    if re.search(r"<!DOCTYPE|<!ENTITY", text, re.I):
        raise SvgError("DOCTYPE and ENTITY declarations are not allowed")
    text = re.sub(r"^\s*<\?xml[^>]*\?>", "", text)
    try:
        root = ET.fromstring(text)
    except ET.ParseError as e:
        raise SvgError(f"not well-formed XML: {e}") from None
    if root.tag != SVG + "svg":
        raise SvgError("the root element must be <svg>")
    for el in root.iter():
        if any("\r" in t for t in (el.text or "", el.tail or "", *el.attrib.values())):
            raise SvgError("carriage returns (&#13;) are not allowed")
    return root


def _check_element(el):
    """Reject an element outside the allowlist. <style> passes here; _inline_styles checks and removes it."""
    if not el.tag.startswith(SVG):
        raise SvgError(f"element {el.tag!r} is not in the SVG namespace")
    name = _local(el)
    if name not in ELEMENTS and name != "style":
        raise SvgError(f"element <{name}> is not allowed")


def _local(el):
    """Name of an element in the SVG namespace, without the namespace."""
    return el.tag[len(SVG):]


def _inline_styles(root):
    """Apply the rules of every <style> element to root and remove the element."""
    parents = {c: p for p in root.iter() for c in p}
    styles = [el for el in root.iter() if _local(el) == "style"]
    for el in styles:
        if el.attrib or len(el):
            raise SvgError("<style> must have no attributes and no child elements")
        _apply_style(root, el.text or "")
        parents[el].remove(el)


def _ids(root):
    """Return the set of ids in root; reject empty and duplicate ids."""
    ids = [el.get("id") for el in root.iter() if el.get("id") is not None]
    if "" in ids:
        raise SvgError("empty id is not allowed")
    if len(ids) != len(set(ids)):
        raise SvgError(f"duplicate id {sorted(i for i in ids if ids.count(i) > 1)[0]!r}")
    return set(ids)


def _attr_name(key):
    if key == XLINK_HREF:
        return "xlink:href"
    if key.startswith("{"):
        raise SvgError(f"attribute {key!r} is not allowed")
    return key


def _check_attr(el, key, value):
    if key.lower().startswith("on"):
        raise SvgError(f"event attribute {key!r} on <{el}> is not allowed")
    if key not in ATTRIBUTES:
        raise SvgError(f"attribute {key!r} on <{el}> is not allowed")
    if "\\" in value:
        raise SvgError(f"{key}: backslashes are not allowed in attribute values")
    if key in ("href", "xlink:href") and not value.startswith("#"):
        raise SvgError(f"{key}={value!r}: only local references '#id' are allowed")
    if key in RESOURCE:
        if not (SAFE_RESOURCE.fullmatch(value.strip()) or LOCAL_URL.fullmatch(value)):
            raise SvgError(f"{key}={value!r}: only a keyword, a color or a single url(#id) is allowed")
    elif key == "transform":
        if not TRANSFORM.fullmatch(value) or "url" in value.lower():
            raise SvgError(f"transform={value!r} is not allowed")
    elif key in PRESENTATION and re.search(r"url|image|\(", value, re.I):
        raise SvgError(f"{key}={value!r}: url, image and '(' are not allowed in this attribute")


def _apply_style(root, css):
    """Turn 'element{property:value;...}' rules into presentation attributes."""
    pos, rules = 0, []
    for m in RULE.finditer(css):
        if m.start() != pos:
            break
        rules.append(m.groups())
        pos = m.end()
    if pos != len(css):
        raise SvgError("<style> must contain only 'element{property:value;...}' rules")
    for selectors, body in rules:
        names = [s.strip() for s in selectors.split(",")]
        decls = [d.split(":", 1) for d in _split_decls(body) if d.strip()]
        for name in names:
            if name not in ELEMENTS:
                raise SvgError(f"<style> selector {name!r} is not an allowed element name")
        for decl in decls:
            if (len(decl) != 2 or decl[0].strip() not in PRESENTATION or not decl[1].strip()
                    or BAD_STYLE_VALUE.search(decl[1])):
                raise SvgError(f"<style> declaration {':'.join(decl).strip()!r} is not allowed")
        for el in root.iter():
            if _local(el) in names:
                for prop, value in decls:
                    el.set(prop.strip(), value.strip())


def _split_decls(body):
    """Split a rule body on ';' outside "..." and '...' strings."""
    decls, cur, quote = [], "", None
    for c in body:
        if quote:
            quote = None if c == quote else quote
        elif c in "\"'":
            quote = c
        elif c == ";":
            decls, cur = decls + [cur], ""
            continue
        cur += c
    if quote:
        raise SvgError("<style> has an unterminated string")
    return decls + [cur]


def _rewrite(key, value, prefix, ids):
    def ref(target):
        if target not in ids:
            raise SvgError(f"reference to undefined id {target!r}")
        return prefix + target
    if key == "id":
        return prefix + value
    if key in ("href", "xlink:href"):
        return "#" + ref(value[1:])
    if key in ID_LISTS:
        return " ".join(ref(t) for t in value.split())
    m = LOCAL_URL.fullmatch(value)
    return f"url(#{ref(m.group(2))})" if m else value


def _esc(s, attr=False):
    s = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
    return s.replace('"', "&quot;") if attr else s


def _serialize(el):
    name = _local(el)
    attrs = "".join(f' {_attr_name(k)}="{_esc(v, True)}"' for k, v in el.attrib.items())
    inner = _esc(el.text or "") + "".join(_serialize(c) + _esc(c.tail or "") for c in el)
    return f"<{name}{attrs}>{inner}</{name}>"
