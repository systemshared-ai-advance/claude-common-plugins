"""JSON Schema subset: type, required, properties, additionalProperties:false, items,
enum, pattern, maxLength, minItems, and local $ref ("#/$defs/<name>").

validate() tags each error with its phase; callers report the errors of the first phase
that has any: 1 syntax (the YAML parser), 2 type conversion, 3 type, 4 required,
additionalProperties and minItems, 5 enum, pattern and maxLength, 6 uniform constraints.
"""
import json
import re

KEYWORDS = {"type", "required", "properties", "additionalProperties", "items", "enum",
            "pattern", "maxLength", "minItems", "$ref"}
TYPES = {"string", "object", "array", "integer", "boolean"}
REF = re.compile(r"#/\$defs/([A-Za-z0-9_-]+)")

# Phases 2 to 6 of the module docstring. A caller reports phase 1 itself, from yamlsub.YamlError.
CONVERSION, TYPE, STRUCTURE, VALUE, UNIFORM = 2, 3, 4, 5, 6

MAX_CHARS = 160
MAX_PERIODS = 1


class SchemaError(Exception):
    pass


def load(path):
    """Load a schema file and reject unknown keywords, non-local or circular $ref."""
    with open(path, encoding="utf-8") as f:
        root = json.load(f)
    if not isinstance(root, dict) or set(root) - KEYWORDS - {"$defs"}:
        raise SchemaError(f"{path}: unknown keyword at the root")
    defs = root.get("$defs", {})
    refs = {}
    for name, sub in [("", {k: v for k, v in root.items() if k != "$defs"})] + sorted(defs.items()):
        refs[name] = []
        _check(sub, defs, refs[name], f"{path}: {name or '(root)'}")
    for name in sorted(refs):
        _no_cycle(name, refs, [], path)
    return root


def _check(s, defs, refs, where):
    if not isinstance(s, dict):
        raise SchemaError(f"{where}: a schema must be an object")
    unknown = sorted(set(s) - KEYWORDS)
    if unknown:
        raise SchemaError(f"{where}: unknown schema keyword {unknown[0]!r}")
    if "$ref" in s:
        m = REF.fullmatch(s["$ref"]) if isinstance(s["$ref"], str) else None
        if not m or len(s) != 1:
            raise SchemaError(f"{where}: $ref must be the only keyword and of the form '#/$defs/<name>'")
        if m.group(1) not in defs:
            raise SchemaError(f"{where}: $ref target {s['$ref']!r} is not defined")
        refs.append(m.group(1))
    types = _types(s)
    for t in types:
        if t not in TYPES:
            raise SchemaError(f"{where}: unsupported type {t!r}")
    if "enum" in s and (not types or set(types) - {"string", "integer", "boolean"}):
        raise SchemaError(f"{where}: enum needs an explicit scalar type")
    if "additionalProperties" in s and s["additionalProperties"] is not False:
        raise SchemaError(f"{where}: additionalProperties must be false")
    for key, sub in s.get("properties", {}).items():
        _check(sub, defs, refs, f"{where}.{key}")
    if "items" in s:
        _check(s["items"], defs, refs, f"{where}[]")
    if "pattern" in s:
        re.compile(s["pattern"])


def _no_cycle(name, refs, stack, path):
    if name in stack:
        raise SchemaError(f"{path}: circular $ref: {' -> '.join(stack + [name])}")
    for nxt in refs[name]:
        _no_cycle(nxt, refs, stack + [name], path)


def _types(s):
    """Return the value of 'type' as a list; empty when the schema has no 'type'."""
    t = s.get("type", [])
    return t if isinstance(t, list) else [t]


def validate(root, s, v, path, errs):
    """Return v with schema type conversions applied; append (phase, path, message) to errs."""
    while "$ref" in s:
        s = root["$defs"][REF.fullmatch(s["$ref"]).group(1)]
    types = _types(s)
    if isinstance(v, str) and types and "string" not in types:
        if "integer" in types and re.fullmatch(r"-?[0-9]{1,18}", v):
            v = int(v)
        elif "boolean" in types and v in ("true", "false"):
            v = v == "true"
        elif types[0] in ("integer", "boolean"):
            errs.append((CONVERSION, path, f"cannot convert {v!r} to {types[0]}"))
            return v
    kind = {str: "string", dict: "object", list: "array", int: "integer", bool: "boolean"}[type(v)]
    if types and kind not in types:
        errs.append((TYPE, path, f"expected {' or '.join(types)}, got {kind}"))
        return v
    if kind == "object":
        for key in s.get("required", []):
            if key not in v:
                errs.append((STRUCTURE, path, f"missing required key '{key}'"))
        for key in v:
            errs.extend((UNIFORM, path + (key,), m) for m in uniform(key))
        props = s.get("properties", {})
        if s.get("additionalProperties") is False:
            for key in v:
                if key not in props:
                    errs.append((STRUCTURE, path + (key,), f"unknown key '{key}'"))
        return {k: validate(root, props.get(k, {}), x, path + (k,), errs) for k, x in v.items()}
    if kind == "array":
        if len(v) < s.get("minItems", 0):
            errs.append((STRUCTURE, path, f"needs at least {s['minItems']} item(s)"))
        return [validate(root, s.get("items", {}), x, path + (i,), errs) for i, x in enumerate(v)]
    if kind == "string":
        if "enum" in s and v not in s["enum"]:
            errs.append((VALUE, path, f"{v!r} is not one of {s['enum']}"))
        if "pattern" in s and not re.search(s["pattern"], v):
            errs.append((VALUE, path, f"{v!r} does not match {s['pattern']}"))
        if "maxLength" in s and len(v) > s["maxLength"]:
            errs.append((VALUE, path, f"longer than {s['maxLength']} characters"))
        errs.extend((UNIFORM, path, m) for m in uniform(v))
    elif "enum" in s and not any(type(x) is type(v) and x == v for x in s["enum"]):
        errs.append((VALUE, path, f"{v!r} is not one of {s['enum']}"))
    return v


def uniform(text):
    """Uniform constraints on every string: length, sentence count, no line break."""
    out = []
    if len(text) > MAX_CHARS:
        out.append(f"longer than {MAX_CHARS} characters ({len(text)})")
    if text.count("。") > MAX_PERIODS:
        out.append(f"more than {MAX_PERIODS} '。' (one sentence per item)")
    if any(c in text for c in "\n\r\x85\u2028\u2029"):
        out.append("line breaks are not allowed")
    return out
