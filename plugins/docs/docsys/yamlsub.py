"""YAML subset parser: block mappings and sequences, plain and quoted scalars, [], comments.

parse(text) returns (value, lines). Every scalar is a str. lines maps a path tuple
(keys and indexes from the root) to the 1-based line number where that node starts.
"""
import re

KEY = re.compile(r"([A-Za-z0-9_-]+):(?: +(.*))?$")
INDICATORS = {"&": "anchor", "*": "alias", "!": "tag", "|": "block scalar '|'",
              ">": "block scalar '>'", "{": "flow mapping", "[": "flow sequence",
              "%": "directive", "@": "reserved indicator", "`": "reserved indicator",
              "?": "complex key"}
MAX_DEPTH = 32
ESCAPES = {"\\": "\\", '"': '"', "/": "/", "n": "\n", "t": "\t"}


class YamlError(Exception):
    def __init__(self, msg, line):
        super().__init__(f"line {line}: {msg}")
        self.msg, self.line = msg, line


def parse(text):
    if text.startswith("﻿"):
        raise YamlError("BOM is not allowed", 1)
    rows = []
    for no, raw in enumerate(text.replace("\r\n", "\n").split("\n"), 1):
        body = raw.lstrip(" \t")
        if not body or body.startswith("#"):
            continue
        if "\t" in raw[:len(raw) - len(body)]:
            raise YamlError("tab indentation is not allowed", no)
        if re.match(r"(---|\.\.\.)( |$)", raw):
            raise YamlError("multiple documents or document markers are not allowed", no)
        rows.append([no, len(raw) - len(body), body.rstrip()])
    lines = {}
    if not rows:
        return {}, lines
    if rows[0][1] != 0:
        raise YamlError("the root node must start at column 1", rows[0][0])
    p = _Parser(rows, lines)
    value, i = p.block(0, 0, ())
    if i < len(rows):
        raise YamlError("inconsistent indentation", rows[i][0])
    return value, lines


def _is_item(s):
    return s == "-" or s.startswith("- ")


class _Parser:
    def __init__(self, rows, lines):
        self.rows, self.lines = rows, lines

    def block(self, i, ind, path):
        if len(path) > MAX_DEPTH:
            raise YamlError(f"nesting deeper than {MAX_DEPTH} levels", self.rows[i][0])
        self.lines.setdefault(path, self.rows[i][0])
        if _is_item(self.rows[i][2]):
            return self.seq(i, ind, path)
        return self.map(i, ind, path)

    def _child(self, i, ind, path, allow_same_indent_seq):
        """Value of an entry whose text ends after ':' or '-': nested block or ''."""
        rows = self.rows
        if i < len(rows) and rows[i][1] > ind:
            return self.block(i, rows[i][1], path)
        if allow_same_indent_seq and i < len(rows) and rows[i][1] == ind and _is_item(rows[i][2]):
            return self.block(i, ind, path)
        return "", i

    def _end(self, i, ind):
        """True when the block at indent ind ends at row i; error on deeper indentation."""
        if i >= len(self.rows) or self.rows[i][1] < ind:
            return True
        if self.rows[i][1] > ind:
            raise YamlError("inconsistent indentation", self.rows[i][0])
        return False

    def seq(self, i, ind, path):
        out = []
        while not self._end(i, ind):
            no, _, s = self.rows[i]
            if not _is_item(s):
                break
            sub = path + (len(out),)
            rest = s[1:].lstrip(" ")
            if not rest or rest.startswith("#"):
                self.lines[sub] = no
                value, i = self._child(i + 1, ind, sub, False)
            elif _is_item(rest) or KEY.match(rest):
                col = ind + len(s) - len(rest)
                self.rows[i] = [no, col, rest]
                value, i = self.block(i, col, sub)
            else:
                self.lines[sub] = no
                value, i = scalar(rest, no), i + 1
            out.append(value)
        return out, i

    def map(self, i, ind, path):
        out = {}
        while not self._end(i, ind):
            no, _, s = self.rows[i]
            m = KEY.match(s)
            if not m:
                if s[:1] in INDICATORS or s[:1] in "\"'":
                    raise YamlError(f"unsupported key form: {s[:20]!r}", no)
                raise YamlError("expected 'key: value' (keys use A-Z a-z 0-9 _ -)", no)
            key, rest = m.group(1), (m.group(2) or "").strip()
            if key in out:
                raise YamlError(f"duplicate key '{key}'", no)
            sub = path + (key,)
            self.lines[sub] = no
            if not rest or rest.startswith("#"):
                out[key], i = self._child(i + 1, ind, sub, True)
            else:
                out[key], i = scalar(rest, no), i + 1
        return out, i


def scalar(s, no):
    """Parse one scalar that fills the rest of a line; return str or [] for '[]'."""
    if s[0] == '"':
        value, end = _double(s, no)
    elif s[0] == "'":
        value, end = _single(s, no)
    elif s == "[]" or re.match(r"\[\] +#", s):
        return []
    elif s[0] in INDICATORS:
        raise YamlError(f"{INDICATORS[s[0]]} is not allowed", no)
    elif _is_item(s):
        raise YamlError("a sequence cannot start on the line of a mapping value", no)
    else:
        cut = s.find(" #")
        value = (s if cut < 0 else s[:cut]).rstrip()
        if ": " in value or value.endswith(":"):
            raise YamlError("plain scalar contains ': ' or ends with ':'; quote it", no)
        return value
    tail = s[end:].strip()
    if tail and not tail.startswith("#"):
        raise YamlError("unexpected text after quoted scalar", no)
    return value


def _double(s, no):
    out, i = [], 1
    while i < len(s):
        c = s[i]
        if c == '"':
            return "".join(out), i + 1
        if c == "\\":
            e = s[i + 1:i + 2]
            if e in ESCAPES:
                out.append(ESCAPES[e])
                i += 2
                continue
            if e == "u" and re.fullmatch(r"[0-9A-Fa-f]{4}", s[i + 2:i + 6]):
                if 0xD800 <= int(s[i + 2:i + 6], 16) <= 0xDFFF:
                    raise YamlError("surrogate code points are not allowed in \\u escapes", no)
                out.append(chr(int(s[i + 2:i + 6], 16)))
                i += 6
                continue
            raise YamlError(f"unsupported escape '\\{e}'", no)
        out.append(c)
        i += 1
    raise YamlError("unterminated double-quoted scalar", no)


def _single(s, no):
    out, i = [], 1
    while i < len(s):
        if s[i] == "'":
            if s[i + 1:i + 2] == "'":
                out.append("'")
                i += 2
                continue
            return "".join(out), i + 1
        out.append(s[i])
        i += 1
    raise YamlError("unterminated single-quoted scalar", no)
