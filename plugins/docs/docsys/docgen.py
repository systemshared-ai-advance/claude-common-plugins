"""docsys generator: <name>.doc.yaml -> <name>.html in the same directory.

usage: python -X utf8 -I -B docgen.py build [--replace-handwritten] <root>
       python -X utf8 -I -B docgen.py check <root>
Exit codes: 0 OK, 1 NG or error, 2 usage error.
"""
import errno
import os
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import argparse  # noqa: E402
import html  # noqa: E402
import posixpath  # noqa: E402
import re  # noqa: E402
import stat  # noqa: E402
import tempfile  # noqa: E402
import urllib.parse  # noqa: E402

import schemacheck  # noqa: E402
import svgembed  # noqa: E402
import yamlsub  # noqa: E402

SUFFIX = ".doc.yaml"
MARKER = "<!-- docsys:generated version={} source={} -->\n"
MARKER_RE = re.compile(rb"<!-- docsys:generated version=[0-9A-Za-z.-]+ source=([A-Za-z0-9._-]+) -->\n")
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,99}")
RESERVED_IDS = re.compile(r"(toc|toc-toggle|main|sec-[0-9]+|f[0-9]+-.*)$")
INLINE = re.compile(r"`([^`]+)`|\[\[([^\[\]]+)\]\]")

FRAME = {"docsys/1": "doc.schema.json"}
COMMON_BLOCKS = ("table", "list", "deflist", "figure", "note")
KIND_BLOCKS = {
    "generic": (),
    "requirements": ("requirements",),
    "decisions": ("decision",),
    "security": ("threats", "controls", "risks"),
    "open-issues": ("issues",),
    "procedure": ("steps",),
}
BLOCKS = {("docsys/1", kind, block): ("generic.schema.json", block)
          for kind in KIND_BLOCKS for block in COMMON_BLOCKS}
BLOCKS.update({("docsys/1", kind, block): (kind + ".schema.json", block)
               for kind, blocks in KIND_BLOCKS.items() for block in blocks})
LABELS = {
    "id": "ID", "title": "項目", "priority": "優先度", "acceptance": "受入条件", "related": "関連",
    "status": "状態", "decision": "決定内容", "reasons": "理由", "rejected": "却下した代替案",
    "impact": "影響", "controls": "統制", "measures": "対策", "threats": "対象の脅威",
    "reason": "残す理由", "response": "対応", "options": "選択肢", "next": "次の行動",
    "commands": "コマンド", "checks": "確認",
}
CODE_FIELDS = {"commands"}

_schemas = {}


def schema(name):
    if name not in _schemas:
        _schemas[name] = schemacheck.load(os.path.join(HERE, "schemas", name))
    return _schemas[name]


def version():
    with open(os.path.join(HERE, "VERSION"), encoding="utf-8") as f:
        return f.read().strip()


def rel(path, root):
    try:
        return os.path.relpath(path, root).replace(os.sep, "/")
    except ValueError:  # Windows: path and root are on different drives
        return str(path).replace(os.sep, "/")


def no_links(path, root):
    """True when path is inside root and no component below root is a link or junction.

    path must not contain '.' or '..' components."""
    inside = os.path.relpath(os.path.abspath(path), os.path.abspath(root))
    if inside == os.pardir or inside.startswith(os.pardir + os.sep) or os.path.isabs(inside):
        return False
    cur = os.path.abspath(root)
    for part in inside.split(os.sep):
        cur = os.path.join(cur, part)
        if os.path.islink(cur) or os.path.isjunction(cur):
            return False
    return True


def discover(root):
    """Return (yaml files, html files, errors) under root in walk order; skips dot-directories and docsys itself.

    Every OSError while listing a directory or inspecting an entry becomes an error. Each entry is
    lstat'ed so a directory that can be listed but not searched is an error, not an empty directory."""
    yamls, htmls, errors = [], [], []
    here = os.path.normcase(os.path.realpath(HERE))
    stack = [root]
    while stack:
        d = stack.pop()
        try:
            if d is not root:
                # Re-check at descent: a directory swapped for a link since it was listed is skipped like any link.
                st = os.lstat(d)
                if stat.S_ISLNK(st.st_mode):
                    continue
                if not stat.S_ISDIR(st.st_mode):
                    errors.append(f"{rel(d, root)}: no longer a directory")
                    continue
            if not os.access(d, os.X_OK):
                raise PermissionError(errno.EACCES, os.strerror(errno.EACCES))
            with os.scandir(d) as it:
                entries = sorted(it, key=lambda e: e.name)
        except OSError as e:
            errors.append(f"{rel(d, root)}: cannot read the directory ({e.strerror})")
            continue
        subdirs = []
        for e in entries:
            try:
                is_link = stat.S_ISLNK(e.stat(follow_symlinks=False).st_mode)
                # A link is followed only when its name is a document name, so it is reported as before.
                is_dir = e.is_dir(follow_symlinks=e.name.endswith((SUFFIX, ".html")))
            except OSError as err:
                errors.append(f"{rel(e.path, root)}: cannot read the entry ({err.strerror})")
                continue
            if is_dir:
                # Directory links are not followed; junctions are walked and rejected later by no_links.
                if not is_link and not e.name.startswith(".") \
                        and os.path.normcase(os.path.realpath(e.path)) != here:
                    subdirs.append(e.path)
            elif e.name.endswith(SUFFIX):
                yamls.append(e.path)
            elif e.name.endswith(".html"):
                htmls.append(e.path)
        stack.extend(reversed(subdirs))
    return yamls, htmls, errors


class Doc:
    def __init__(self, path, root):
        self.path, self.root = path, root
        self.rel = rel(path, root)
        self.name = os.path.basename(path)[:-len(SUFFIX)]
        self.html = path[:-len(SUFFIX)] + ".html"
        self.html_rel = rel(self.html, root)
        self.errors, self.ids, self.data, self.lines = [], [], None, {}

    def error(self, path, msg):
        p = tuple(path)
        while p and p not in self.lines:
            p = p[:-1]
        where = ".".join(str(x) for x in path)
        self.errors.append(f"{self.rel}:{self.lines.get(p, 1)}: {where + ': ' if where else ''}{msg}")

    def load(self):
        if not NAME.fullmatch(self.name):
            self.errors.append(f"{self.rel}:1: document file names must match [A-Za-z0-9][A-Za-z0-9._-]{0,99}.doc.yaml")
            return
        if not no_links(self.path, self.root) or not no_links(self.html, self.root):
            self.errors.append(f"{self.rel}:1: the document or its HTML is a link or goes through a link")
            return
        try:
            with open(self.path, "rb") as f:
                text = f.read().decode("utf-8")
        except UnicodeDecodeError as e:
            self.errors.append(f"{self.rel}:1: not UTF-8 ({e.reason})")
            return
        try:
            data, self.lines = yamlsub.parse(text)
        except yamlsub.YamlError as e:
            self.errors.append(f"{self.rel}:{e.line}: {e.msg}")
            return
        if not isinstance(data, dict) or not isinstance(data.get("schema"), str) or data["schema"] not in FRAME:
            self.error((), f"'schema' must be one of {sorted(FRAME)}")
            return
        errs = []
        frame = schema(FRAME[data["schema"]])
        data = schemacheck.validate(frame, frame, data, (), errs)
        sections = data.get("sections") if isinstance(data.get("kind"), str) and data["kind"] in KIND_BLOCKS else None
        for si, sec in enumerate(sections if isinstance(sections, list) else []):
            for bi, block in enumerate(sec.get("blocks", []) if isinstance(sec, dict) and isinstance(sec.get("blocks"), list) else []):
                at = ("sections", si, "blocks", bi)
                if not isinstance(block, dict) or len(block) != 1:
                    errs.append((3, at, "a block is a mapping with exactly one key"))
                    continue
                (btype, value), = block.items()
                entry = BLOCKS.get((data["schema"], data.get("kind"), btype))
                if not entry:
                    errs.append((3, at + (btype,), f"block '{btype}' is not allowed in kind '{data.get('kind')}'"))
                    continue
                block[btype] = schemacheck.validate(schema(entry[0]), {"$ref": "#/$defs/" + entry[1]},
                                                    value, at + (btype,), errs)
        if errs:
            first = min(e[0] for e in errs)
            for path, msg in dict.fromkeys((p, m) for ph, p, m in errs if ph == first):
                self.error(path, msg)
            return
        self.data = data
        self.collect_ids()

    def collect_ids(self):
        found = []
        for si, sec in enumerate(self.data["sections"]):
            if "id" in sec:
                found.append((sec["id"], ("sections", si, "id")))
            for bi, block in enumerate(sec["blocks"]):
                (btype, value), = block.items()
                at = ("sections", si, "blocks", bi, btype)
                if btype in ("decision",):
                    found.append((value["id"], at + ("id",)))
                elif btype in sum(KIND_BLOCKS.values(), ()):
                    found.extend((r["id"], at + (ri, "id")) for ri, r in enumerate(value))
        for ident, path in found:
            if RESERVED_IDS.match(ident):
                self.error(path, f"id '{ident}' is reserved by the generator")
            elif ident in self.ids:
                self.error(path, f"duplicate id '{ident}'")
            else:
                self.ids.append(ident)


def esc(s):
    return html.escape(s, quote=True)


def code_only(text):
    """Escape text and render `code` spans; [[ID]] stays plain text."""
    parts = re.split(r"`([^`]+)`", text)
    return "".join(f"<code>{esc(p)}</code>" if i % 2 else esc(p) for i, p in enumerate(parts))


class Renderer:
    def __init__(self, doc, docs):
        self.doc, self.docs = doc, docs
        self.figures = 0
        self.toc = []

    def ref(self, target, path):
        name, _, ident = target.rpartition("#")
        if name:
            owners = [d for d in self.docs.values() if d.name == name]
            if not owners:
                self.doc.error(path, f"[[{target}]]: no document named '{name}'")
                return esc(target)
            if ident not in owners[0].ids:
                self.doc.error(path, f"[[{target}]]: '{ident}' is not defined in '{name}'")
                return esc(target)
        else:
            owners = [d for d in self.docs.values() if ident in d.ids]
            if len(owners) != 1:
                why = "undefined" if not owners else "ambiguous; qualify it as [[doc-name#ID]]"
                self.doc.error(path, f"[[{target}]]: {why}")
                return esc(target)
        href = "#" + urllib.parse.quote(ident, safe="")
        if owners[0] is not self.doc:
            start = posixpath.dirname("/" + self.doc.html_rel)
            target_path = posixpath.relpath("/" + owners[0].html_rel, start)
            href = "/".join(urllib.parse.quote(s, safe="") for s in target_path.split("/")) + href
            href = href if href.startswith("../") else "./" + href
        return f'<a href="{esc(href)}">{esc(target)}</a>'

    def inline(self, text, path):
        out, pos = [], 0
        for m in INLINE.finditer(text):
            out.append(esc(text[pos:m.start()]))
            out.append(f"<code>{esc(m.group(1))}</code>" if m.group(1) else self.ref(m.group(2), path))
            pos = m.end()
        return "".join(out) + esc(text[pos:])

    def field(self, key, value, path):
        if key in CODE_FIELDS:
            return "".join(f"<pre><code>{esc(v)}</code></pre>" for v in value)
        if isinstance(value, list):
            return "<ul>" + "".join(f"<li>{self.inline(v, path + (i,))}</li>" for i, v in enumerate(value)) + "</ul>"
        return self.inline(value, path)

    def block(self, btype, value, path):
        if btype == "table":
            cols = value["columns"]
            head = "".join(f"<th>{self.inline(c, path + ('columns', i))}</th>" for i, c in enumerate(cols))
            body = []
            for ri, row in enumerate(value["rows"]):
                if len(row) != len(cols):
                    self.doc.error(path + ("rows", ri), f"row has {len(row)} cells; expected {len(cols)}")
                body.append("<tr>" + "".join(f"<td>{self.inline(c, path + ('rows', ri, ci))}</td>"
                                             for ci, c in enumerate(row)) + "</tr>\n")
            return f"<table>\n<thead><tr>{head}</tr></thead>\n<tbody>\n{''.join(body)}</tbody>\n</table>\n"
        if btype == "list":
            return "<ul>\n" + "".join(self.item(v, path + (i,)) for i, v in enumerate(value)) + "</ul>\n"
        if btype == "deflist":
            return "<dl>\n" + "".join(f"<dt>{self.inline(d['term'], path + (i, 'term'))}</dt>"
                                      f"<dd>{self.inline(d['desc'], path + (i, 'desc'))}</dd>\n"
                                      for i, d in enumerate(value)) + "</dl>\n"
        if btype == "note":
            return f'<p class="note">{self.inline(value, path)}</p>\n'
        if btype == "figure":
            return self.figure(value, path)
        if btype == "decision":
            self.toc.append((value["id"], f"{esc(value['id'])} {code_only(value['title'])}"))
            fields = "".join(f"<dt>{LABELS[k]}</dt><dd>{self.field(k, v, path + (k,))}</dd>\n"
                             for k, v in value.items() if k not in ("id", "title"))
            return (f'<section id="{esc(value["id"])}">\n<h3>{esc(value["id"])} {self.inline(value["title"], path + ("title",))}</h3>\n'
                    f"<dl>\n{fields}</dl>\n</section>\n")
        return self.records(btype, value, path)

    def records(self, btype, rows, path):
        root = schema(BLOCKS[(self.doc.data["schema"], self.doc.data["kind"], btype)][0])
        cols = list(root["$defs"][btype]["items"]["properties"])
        head = "".join(f"<th>{LABELS[c]}</th>" for c in cols)
        body = []
        for ri, r in enumerate(rows):
            cells = "".join(f"<td>{self.field(c, r[c], path + (ri, c)) if c in r else ''}</td>" for c in cols)
            body.append(f'<tr id="{esc(r["id"])}">{cells}</tr>\n')
        return f"<table>\n<thead><tr>{head}</tr></thead>\n<tbody>\n{''.join(body)}</tbody>\n</table>\n"

    def item(self, v, path):
        if isinstance(v, str):
            return f"<li>{self.inline(v, path)}</li>\n"
        text = self.inline(v["text"], path + ("text",))
        if "link" in v and "[[" in v["text"]:
            self.doc.error(path + ("text",), "an item with 'link' cannot contain [[ID]]")
        if "link" in v:
            text = f'<a href="{esc(v["link"])}">{text}</a>'
        sub = ""
        if "items" in v:
            sub = "<ul>" + "".join(f"<li>{self.inline(s, path + ('items', i))}</li>" for i, s in enumerate(v["items"])) + "</ul>"
        return f"<li>{text}{sub}</li>\n"

    def figure(self, value, path):
        self.figures += 1
        n = self.figures
        try:
            with open(svg_path(self.doc, value["svg"]), "rb") as f:
                svg = svgembed.embed(f.read(), f"f{n}-")
        except (ValueError, svgembed.SvgError) as e:
            self.doc.error(path + ("svg",), f"{value['svg']}: {e}")
            return ""
        return f"<figure>\n{svg}\n<figcaption>図 {n}: {self.inline(value['caption'], path + ('caption',))}</figcaption>\n</figure>\n"

    def render(self, ver):
        d = self.doc.data
        sections = []
        for si, sec in enumerate(d["sections"]):
            sid = sec.get("id", f"sec-{si + 1}")
            start = len(self.toc)
            body = "".join(self.block(t, v, ("sections", si, "blocks", bi, t))
                           for bi, b in enumerate(sec["blocks"]) for t, v in b.items())
            subs = self.toc[start:]
            del self.toc[start:]
            title = f"{si + 1}. {code_only(sec['title'])}"
            self.toc.append((sid, title, subs))
            sections.append(f'<section id="{esc(sid)}">\n<h2>{title}</h2>\n{body}</section>\n')
        toc = "".join(
            f'<li><a href="#{esc(i)}">{t}</a>'
            + ("<ul>" + "".join(f'<li><a href="#{esc(a)}">{b}</a></li>' for a, b in subs) + "</ul>" if subs else "")
            + "</li>\n" for i, t, subs in self.toc)
        with open(os.path.join(HERE, "style.css"), encoding="utf-8") as f:
            css = f.read()
        with open(os.path.join(HERE, "toc.js"), encoding="utf-8") as f:
            js = f.read()
        return (MARKER.format(ver, os.path.basename(self.doc.path))
                + '<!DOCTYPE html>\n<html lang="ja">\n<head>\n<meta charset="utf-8">\n'
                + '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
                + f'<meta name="generator" content="docsys {esc(ver)}">\n'
                + f"<title>{esc(d['title'])}</title>\n<style>\n{css}</style>\n</head>\n<body>\n"
                + '<button type="button" id="toc-toggle" aria-controls="toc" aria-expanded="true" hidden>目次</button>\n'
                + f'<nav id="toc" aria-label="目次">\n<ul>\n{toc}</ul>\n</nav>\n<main id="main">\n'
                + f"<h1>{code_only(d['title'])}</h1>\n"
                + f'<p class="meta">版 {esc(d["version"])} ／ ステータス {esc(d["status"])} ／ 日付 {esc(d["date"])}</p>\n'
                + "".join(sections) + f"</main>\n<script>\n{js}</script>\n</body>\n</html>\n")


def svg_path(doc, value):
    """Return the absolute SVG path; ValueError for a path that is not allowed."""
    if "\\" in value or value.startswith("/") or re.match(r"[A-Za-z]:", value) or os.path.isabs(value):
        raise ValueError("absolute paths and backslashes are not allowed")
    if any(part in ("", ".", "..") for part in value.split("/")):
        raise ValueError("'.', '..' and empty components are not allowed; place figures below the document")
    full = os.path.join(os.path.dirname(doc.path), *value.split("/"))
    if not no_links(full, doc.root):
        raise ValueError("symbolic links and junctions are not allowed")
    if not os.path.isfile(full):
        raise ValueError("file not found")
    return full


def render_all(root):
    """Render every document under root. Return ({html path: bytes}, [error], [html path], {html path of each YAML})."""
    root = os.path.abspath(root)
    yamls, htmls, errors = discover(root)
    docs = {p: Doc(p, root) for p in yamls}
    names = {}
    for d in docs.values():
        d.load()
        names.setdefault(d.name, []).append(d.rel)
    for name, paths in sorted(names.items()):
        if len(paths) > 1:
            errors.append(f"document name '{name}' is used more than once: {', '.join(paths)}")
    ver = version()
    outputs = {}
    for d in docs.values():
        if d.data is not None and not d.errors:
            text = Renderer(d, docs).render(ver)
            if not d.errors:
                outputs[d.html] = text.encode("utf-8")
        errors.extend(d.errors)
    return outputs, errors, htmls, {d.html for d in docs.values()}


def generated_source(path):
    with open(path, "rb") as f:
        m = MARKER_RE.match(f.readline(1024))
    return m.group(1).decode("ascii") if m else None


def owned(path):
    """True when path carries the marker naming the YAML that maps to it."""
    return generated_source(path) == os.path.basename(path)[:-len(".html")] + SUFFIX


def build(root, replace):
    outputs, errors, _, _ = render_all(root)
    for path in sorted(outputs):
        if os.path.lexists(path) and not os.path.isfile(path):
            errors.append(f"{rel(path, root)}: the output path exists and is not a file")
        elif os.path.lexists(path) and not replace and not owned(path):
            errors.append(f"{rel(path, root)}: hand-written HTML exists; rerun with --replace-handwritten to replace it")
    if errors:
        print("\n".join(["build: NG"] + errors), file=sys.stderr)
        return 1
    # shortcut: a directory swapped between the checks and this write is not detected; docsys runs on trusted local checkouts.
    for path in sorted(outputs):
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".docsys-")
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(outputs[path])
            os.replace(tmp, path)
        except BaseException:
            os.unlink(tmp)
            raise
    print(f"build: OK ({len(outputs)} document(s))")
    return 0


def check(root):
    outputs, errors, htmls, sources = render_all(root)
    for path in sorted(outputs):
        if not os.path.exists(path):
            errors.append(f"{rel(path, root)}: HTML is missing; run build")
            continue
        with open(path, "rb") as f:
            if f.read() != outputs[path]:
                hand = not owned(path)
                errors.append(f"{rel(path, root)}: " + ("hand-written HTML; build with --replace-handwritten" if hand else "HTML is stale; run build"))
    for path in htmls:
        if not no_links(path, root):
            errors.append(f"{rel(path, root)}: the HTML is a link or goes through a link")
            continue
        src = generated_source(path)
        if src is None:
            continue
        if not owned(path):
            errors.append(f"{rel(path, root)}: marker names {src}, not the YAML for this file")
        elif os.path.abspath(path) not in sources:
            errors.append(f"{rel(path, root)}: generated HTML without its source {src}")
    if errors:
        print("\n".join(["check: NG"] + errors), file=sys.stderr)
        return 1
    print(f"check: OK ({len(outputs)} document(s))")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(prog="docgen.py")
    sub = ap.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build")
    b.add_argument("--replace-handwritten", action="store_true")
    b.add_argument("root")
    c = sub.add_parser("check")
    c.add_argument("root")
    args = ap.parse_args(argv)
    try:
        is_dir = stat.S_ISDIR(os.stat(args.root).st_mode)
    except (FileNotFoundError, NotADirectoryError):
        is_dir = False
    except OSError as e:
        print(f"{args.cmd}: NG\n{args.root}: cannot read the directory ({e.strerror})", file=sys.stderr)
        return 1
    if not is_dir:
        ap.error(f"{args.root} is not a directory")
    try:
        if args.cmd == "build":
            return build(args.root, args.replace_handwritten)
        return check(args.root)
    except OSError as e:
        where = rel(e.filename, args.root) if e.filename else args.root
        print(f"{args.cmd}: NG\n{where}: {e.strerror or e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
