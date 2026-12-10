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
    "linearGradient", "radialGradient", "stop", "clipPath", "mask", "pattern",
}
PRESENTATION = {
    "fill", "fill-opacity", "fill-rule", "stroke", "stroke-width", "stroke-linecap",
    "stroke-linejoin", "stroke-dasharray", "stroke-dashoffset", "stroke-opacity",
    "stroke-miterlimit", "opacity", "clip-path", "clip-rule", "mask", "filter", "marker-start",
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
    "spreadMethod", "clipPathUnits", "maskUnits", "maskContentUnits", "patternUnits",
    "patternContentUnits", "patternTransform",
}
ID_LISTS = ("aria-labelledby", "aria-describedby")
URL = re.compile(r"url\(\s*([^)]*?)\s*\)", re.I)
RULE = re.compile(r"\s*([A-Za-z][A-Za-z, ]*?)\s*\{([^{}]*)\}\s*")
BAD_STYLE_VALUE = re.compile(r"url\(|\\|@|<|>|expression|/\*", re.I)


class SvgError(Exception):
    pass


def embed(data, prefix):
    """data: SVG file bytes. Return the <svg> element as a str with ids prefixed."""
    text = data.decode("utf-8")
    if re.search(r"<!DOCTYPE|<!ENTITY", text, re.I):
        raise SvgError("DOCTYPE and ENTITY declarations are not allowed")
    try:
        root = ET.fromstring(data)
    except ET.ParseError as e:
        raise SvgError(f"not well-formed XML: {e}") from None
    parents = {c: p for p in root.iter() for c in p}
    styles = []
    for el in root.iter():
        name = _local(el)
        if name == "style":
            styles.append(el)
            continue
        for key, value in el.attrib.items():
            _check_attr(name, _attr_name(key), value)
    for el in styles:
        _apply_style(root, el.text or "")
        parents[el].remove(el)
    ids = {el.get("id") for el in root.iter() if el.get("id")}
    for el in root.iter():
        for key, value in list(el.attrib.items()):
            el.set(key, _rewrite(_attr_name(key), value, prefix, ids))
    return _serialize(root)


def _local(el):
    if not el.tag.startswith(SVG):
        raise SvgError(f"element {el.tag!r} is not in the SVG namespace")
    name = el.tag[len(SVG):]
    if name not in ELEMENTS and name != "style":
        raise SvgError(f"element <{name}> is not allowed")
    return name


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
    for target in URL.findall(value):
        if not target.startswith("#"):
            raise SvgError(f"url({target}): only local references url(#id) are allowed")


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
        decls = [d.split(":", 1) for d in body.split(";") if d.strip()]
        for name in names:
            if name not in ELEMENTS:
                raise SvgError(f"<style> selector {name!r} is not an allowed element name")
        for decl in decls:
            if len(decl) != 2 or decl[0].strip() not in PRESENTATION or BAD_STYLE_VALUE.search(decl[1]):
                raise SvgError(f"<style> declaration {':'.join(decl).strip()!r} is not allowed")
        for el in root.iter():
            if el.tag[len(SVG):] in names:
                for prop, value in decls:
                    el.set(prop.strip(), value.strip())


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
    return URL.sub(lambda m: f"url(#{ref(m.group(1)[1:])})", value)


def _esc(s, attr=False):
    s = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
    return s.replace('"', "&quot;") if attr else s


def _serialize(el):
    name = el.tag[len(SVG):]
    attrs = "".join(f' {_attr_name(k)}="{_esc(v, True)}"' for k, v in el.attrib.items())
    inner = _esc(el.text or "") + "".join(_serialize(c) + _esc(c.tail or "") for c in el)
    return f"<{name}{attrs}>{inner}</{name}>"
