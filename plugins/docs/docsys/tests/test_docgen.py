import contextlib
import io
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import docgen

HERE = os.path.dirname(os.path.abspath(__file__))
DOCSYS = os.path.dirname(HERE)
FIXTURES = os.path.join(HERE, "docs")
HEAD = "schema: docsys/1\nkind: {kind}\ntitle: T\nversion: \"0.1\"\nstatus: ドラフト\ndate: 2026-12-10\nsections:\n"


def doc(body, kind="generic"):
    return HEAD.format(kind=kind) + body


def section(*blocks, sid=None):
    out = "  - title: S\n" + (f"    id: {sid}\n" if sid else "") + "    blocks:\n"
    return out + "".join(f"      - {b}\n" for b in blocks)


class Base(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root)

    def write(self, files):
        for name, text in files.items():
            path = os.path.join(self.root, *name.split("/"))
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "wb") as f:
                f.write(text.encode("utf-8") if isinstance(text, str) else text)

    def read(self, name):
        with open(os.path.join(self.root, *name.split("/")), "rb") as f:
            return f.read()

    def run_cmd(self, *args):
        err = io.StringIO()
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
            try:
                code = docgen.main(list(args))
            except SystemExit as e:
                code = e.code
        return code, err.getvalue()

    def copy_fixtures(self):
        shutil.rmtree(self.root)
        shutil.copytree(FIXTURES, self.root)


class Golden(Base):
    def test_committed_html_is_up_to_date(self):
        code, err = self.run_cmd("check", FIXTURES)
        self.assertEqual(code, 0, err)

    def test_output_is_deterministic_and_portable(self):
        first, errors, _, _ = docgen.render_all(FIXTURES)
        second, _, _, _ = docgen.render_all(os.path.relpath(FIXTURES))
        self.assertEqual(errors, [])
        self.assertEqual(sorted(first), sorted(second))
        version = docgen.version()
        for path, data in first.items():
            self.assertEqual(data, second[path])
            text = data.decode("utf-8")
            self.assertNotIn("\r", text)
            self.assertFalse(data.startswith(b"\xef\xbb\xbf"))
            self.assertTrue(text.startswith(f"<!-- docsys:generated version={version} source="
                                            f"{os.path.basename(path)[:-5]}.doc.yaml -->\n<!DOCTYPE html>"))
            for absolute in (FIXTURES, FIXTURES.replace(os.sep, "/"), os.path.expanduser("~")):
                self.assertNotIn(absolute, text)
            self.assertEqual(text.count("<script>"), 1)

    def test_same_figure_twice_in_one_document(self):
        import re
        data = docgen.render_all(FIXTURES)[0][os.path.join(os.path.abspath(FIXTURES), "overview.html")]
        text = data.decode("utf-8")
        ids = re.findall(r' id="([^"]*)"', text)
        self.assertEqual(len(ids), len(set(ids)))
        self.assertEqual(text.count("<figure>"), 2)
        self.assertIn("url(#f1-shadow)", text)
        self.assertIn("url(#f2-shadow)", text)
        self.assertIn('marker-end="url(#f2-arrow)"', text)


class Cli(Base):
    def cli(self, *args, cwd, bytecode_flag=True):
        flags = ["-X", "utf8", "-I"] + (["-B"] if bytecode_flag else [])
        return subprocess.run([sys.executable] + flags + list(args), cwd=cwd,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def test_build_and_check_from_another_directory(self):
        self.copy_fixtures()
        os.remove(os.path.join(self.root, "overview.html"))
        other = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, other)
        docgen_py = os.path.join(DOCSYS, "docgen.py")
        self.assertEqual(self.cli(docgen_py, "check", self.root, cwd=other).returncode, 1)
        self.assertEqual(self.cli(docgen_py, "build", self.root, cwd=other).returncode, 0)
        self.assertEqual(self.cli(docgen_py, "check", self.root, cwd=other).returncode, 0)
        self.assertEqual(self.read("overview.html"), docgen.render_all(FIXTURES)[0][
            os.path.join(os.path.abspath(FIXTURES), "overview.html")])

    def test_vendored_copy_writes_no_bytecode(self):
        repo = self.root
        vendor = os.path.join(repo, ".claude", "vendor", "docsys")
        shutil.copytree(DOCSYS, vendor, ignore=shutil.ignore_patterns("__pycache__"))
        self.write({"docs/a.doc.yaml": doc(section("note: こんにちは"))})
        other = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, other)
        docgen_py = os.path.join(vendor, "docgen.py")
        self.assertEqual(self.cli(docgen_py, "build", ".", cwd=repo).returncode, 0)
        r = self.cli(docgen_py, "check", repo, cwd=other, bytecode_flag=False)
        self.assertEqual(r.returncode, 0, r.stderr)
        r = self.cli(docgen_py, "check", ".", cwd=repo)
        self.assertEqual(r.returncode, 0, r.stderr)
        caches = [d for d, _, _ in os.walk(repo) if os.path.basename(d) == "__pycache__"]
        self.assertEqual(caches, [])

    def test_usage_errors_exit_2(self):
        docgen_py = os.path.join(DOCSYS, "docgen.py")
        for args in ([], ["check"], ["lint", "."], ["check", os.path.join(self.root, "missing")]):
            with self.subTest(args):
                self.assertEqual(self.cli(docgen_py, *args, cwd=self.root).returncode, 2)


class Check(Base):
    def test_check_and_build_use_the_same_render_function(self):
        self.write({"a.doc.yaml": doc(section("note: x"))})
        calls = []
        real = docgen.render_all

        def spy(root):
            calls.append(root)
            return real(root)
        with mock.patch.object(docgen, "render_all", spy):
            self.assertEqual(self.run_cmd("build", self.root)[0], 0)
            before = self.read("a.html")
            mtime = os.stat(os.path.join(self.root, "a.html")).st_mtime_ns
            self.assertEqual(self.run_cmd("check", self.root)[0], 0)
        self.assertEqual(calls, [self.root, self.root])
        self.assertEqual(self.read("a.html"), before)
        self.assertEqual(os.stat(os.path.join(self.root, "a.html")).st_mtime_ns, mtime)

    def test_stale_html(self):
        self.write({"a.doc.yaml": doc(section("note: x"))})
        self.run_cmd("build", self.root)
        self.write({"a.doc.yaml": doc(section("note: y"))})
        code, err = self.run_cmd("check", self.root)
        self.assertEqual(code, 1)
        self.assertIn("a.html: HTML is stale", err)

    def test_yaml_without_html(self):
        self.write({"a.doc.yaml": doc(section("note: x"))})
        code, err = self.run_cmd("check", self.root)
        self.assertEqual((code, "a.html: HTML is missing" in err), (1, True))

    def test_generated_html_without_yaml(self):
        self.write({"d/a.doc.yaml": doc(section("note: x"))})
        self.run_cmd("build", self.root)
        os.remove(os.path.join(self.root, "d", "a.doc.yaml"))
        code, err = self.run_cmd("check", self.root)
        self.assertEqual(code, 1)
        self.assertIn("d/a.html: generated HTML without its source a.doc.yaml", err)

    def test_undefined_reference(self):
        self.write({"a.doc.yaml": doc(section("note: \"see [[X-01]]\""))})
        code, err = self.run_cmd("check", self.root)
        self.assertEqual(code, 1)
        self.assertIn("a.doc.yaml:10: sections.0.blocks.0.note: [[X-01]]: undefined", err)

    def test_marker_must_name_the_matching_yaml(self):
        self.write({"a.doc.yaml": doc(section("note: x"))})
        self.run_cmd("build", self.root)
        shutil.copy(os.path.join(self.root, "a.html"), os.path.join(self.root, "c.html"))
        code, err = self.run_cmd("check", self.root)
        self.assertEqual(code, 1)
        self.assertIn("c.html: marker names a.doc.yaml, not the YAML for this file", err)

    def test_dot_directories_and_docsys_are_skipped(self):
        self.write({".claude/x.doc.yaml": "broken: [", ".git/y.html": "<!-- docsys:generated version=0 source=y.doc.yaml -->\n"})
        self.assertEqual(self.run_cmd("check", self.root)[0], 0)

    @unittest.skipUnless(os.name == "posix" and os.geteuid() != 0, "SKIP: needs POSIX permissions and a non-root user")
    def test_unreadable_directory_is_ng(self):
        self.write({"d/x.html": "<!-- docsys:generated version=0.1.0 source=x.doc.yaml -->\n"})
        d = os.path.join(self.root, "d")
        os.chmod(d, 0)
        self.addCleanup(os.chmod, d, 0o755)
        for cmd in ("check", "build"):
            with self.subTest(cmd):
                code, err = self.run_cmd(cmd, self.root)
                self.assertEqual(code, 1)
                self.assertIn(f"{cmd}: NG", err)
                self.assertIn("d: cannot read the directory", err)

    @unittest.skipUnless(os.name == "posix" and os.geteuid() != 0, "SKIP: needs POSIX permissions and a non-root user")
    def test_directory_that_can_be_listed_but_not_searched_is_ng(self):
        self.write({"d/x.html": "<!-- docsys:generated version=0.1.0 source=x.doc.yaml -->\n"})
        d = os.path.join(self.root, "d")
        os.chmod(d, 0o444)
        self.addCleanup(os.chmod, d, 0o755)
        for cmd in ("check", "build"):
            with self.subTest(cmd):
                code, err = self.run_cmd(cmd, self.root)
                self.assertEqual(code, 1)
                self.assertIn(f"{cmd}: NG", err)
                self.assertIn("d/x.html: cannot read the entry", err)

    @unittest.skipUnless(os.name == "posix" and os.geteuid() != 0, "SKIP: needs POSIX permissions and a non-root user")
    def test_empty_directory_that_can_be_listed_but_not_searched_is_ng(self):
        d = os.path.join(self.root, "d")
        os.mkdir(d)
        os.chmod(d, 0o444)
        self.addCleanup(os.chmod, d, 0o755)
        for cmd in ("check", "build"):
            with self.subTest(cmd):
                code, err = self.run_cmd(cmd, self.root)
                self.assertEqual(code, 1)
                self.assertIn(f"{cmd}: NG\nd: cannot read the directory", err)

    def test_directory_without_search_permission_is_ng_on_any_os(self):
        os.mkdir(os.path.join(self.root, "d"))
        real = os.access
        denied = os.path.join(self.root, "d")
        with mock.patch.object(os, "access", side_effect=lambda p, m, *a, **k: p != denied and real(p, m, *a, **k)):
            code, err = self.run_cmd("check", self.root)
        self.assertEqual(code, 1)
        self.assertIn("d: cannot read the directory", err)

    @unittest.skipUnless(os.name == "posix" and os.geteuid() != 0, "SKIP: needs POSIX permissions and a non-root user")
    def test_unfollowable_link_without_document_extension_is_ignored(self):
        outside = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, outside)
        os.mkdir(os.path.join(outside, "locked"))
        os.chmod(os.path.join(outside, "locked"), 0)
        self.addCleanup(os.chmod, os.path.join(outside, "locked"), 0o755)
        os.symlink(os.path.join(outside, "locked", "x"), os.path.join(self.root, "link"))
        self.assertEqual(self.run_cmd("check", self.root)[0], 0)

    def test_file_on_another_drive_is_ng_not_a_value_error(self):
        self.write({"a.doc.yaml": doc(section("note: x"))})
        self.run_cmd("build", self.root)
        boom = PermissionError(13, "Permission denied", os.path.join(self.root, "a.html"))
        armed, real = [], os.path.relpath

        def fail(*a):
            armed.append(1)
            raise boom

        def relpath(path, start):
            if armed:
                raise ValueError("path is on mount 'C:', start on mount 'D:'")
            return real(path, start)

        with mock.patch.object(docgen, "generated_source", side_effect=fail), \
                mock.patch.object(os.path, "relpath", side_effect=relpath):
            code, err = self.run_cmd("check", self.root)
        self.assertEqual(code, 1)
        self.assertIn("check: NG\n", err)
        self.assertIn("a.html: Permission denied", err)

    def test_read_error_after_discovery_is_ng_not_an_exception(self):
        self.write({"a.doc.yaml": doc(section("note: x"))})
        self.run_cmd("build", self.root)
        boom = PermissionError(13, "Permission denied", os.path.join(self.root, "a.html"))
        with mock.patch.object(docgen, "generated_source", side_effect=boom):
            for cmd in ("check", "build"):
                with self.subTest(cmd):
                    code, err = self.run_cmd(cmd, self.root)
                    self.assertEqual(code, 1)
                    self.assertIn(f"{cmd}: NG\na.html: Permission denied", err)

    def test_directory_swapped_for_a_link_after_listing_is_skipped(self):
        outside = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, outside)
        with open(os.path.join(outside, "x.html"), "w", encoding="utf-8") as f:
            f.write("<!-- docsys:generated version=0.1.0 source=x.doc.yaml -->\n")
        os.mkdir(os.path.join(self.root, "d"))
        d, root, real = os.path.join(self.root, "d"), os.path.abspath(self.root), os.scandir
        try:
            os.symlink(outside, os.path.join(outside, "probe"), target_is_directory=True)
        except OSError as e:
            raise unittest.SkipTest(f"SKIP: cannot create a symbolic link on this machine ({e})")

        @contextlib.contextmanager
        def scandir(path):
            with real(path) as it:
                entries = list(it)
            for e in entries:
                e.stat(follow_symlinks=False)  # DirEntry caches this, so the swap below happens after inspection
                e.is_dir()
            if path == root and os.path.isdir(d) and not os.path.islink(d):
                os.rmdir(d)
                os.symlink(outside, d, target_is_directory=True)
            yield iter(entries)
        with mock.patch.object(docgen.os, "scandir", scandir):
            code, err = self.run_cmd("check", self.root)
        self.assertEqual((code, err), (0, ""))

    def test_entry_that_cannot_be_inspected_is_ng(self):
        self.write({"d/x.html": "<!-- docsys:generated version=0.1.0 source=x.doc.yaml -->\n"})
        real = os.scandir

        class Broken:
            def __init__(self, entry):
                self.name, self.path = entry.name, entry.path

            def is_dir(self, **kwargs):
                raise PermissionError(13, "Permission denied", self.path)

            is_symlink = is_file = stat = is_dir

        class Listing:
            def __init__(self, path):
                self.it = real(path)

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                self.it.close()

            def __iter__(self):
                return self

            def __next__(self):
                e = next(self.it)
                return Broken(e) if e.name == "d" else e

            def close(self):
                self.it.close()
        with mock.patch.object(docgen.os, "scandir", Listing):
            for cmd in ("check", "build"):
                with self.subTest(cmd):
                    code, err = self.run_cmd(cmd, self.root)
                    self.assertEqual(code, 1)
                    self.assertIn("d: cannot read the entry", err)

    def test_check_walks_the_tree_once(self):
        self.write({"a.doc.yaml": doc(section("note: x"))})
        self.run_cmd("build", self.root)
        with mock.patch.object(docgen, "discover", wraps=docgen.discover) as spy:
            self.assertEqual(self.run_cmd("check", self.root)[0], 0)
        self.assertEqual(spy.call_count, 1)

    def test_root_that_cannot_be_read_is_ng_not_a_usage_error(self):
        real = os.stat

        def fake_stat(path, *args, **kwargs):
            if path == self.root:
                raise PermissionError(13, "Permission denied", path)
            return real(path, *args, **kwargs)
        with mock.patch.object(docgen.os, "stat", fake_stat):
            for cmd in ("check", "build"):
                with self.subTest(cmd):
                    code, err = self.run_cmd(cmd, self.root)
                    self.assertEqual(code, 1)
                    self.assertIn(f"{cmd}: NG", err)
                    self.assertIn(f"{self.root}: cannot read the directory", err)


def link_dir(target, link):
    """Create a directory symlink, or a junction on Windows without the symlink privilege; return which."""
    try:
        os.symlink(target, link, target_is_directory=True)
        return "symlink"
    except OSError:
        if os.name != "nt":
            raise unittest.SkipTest("SKIP: cannot create a directory link")
        subprocess.run(["cmd", "/c", "mklink", "/J", link, target], check=True, stdout=subprocess.DEVNULL)
        return "junction"


class Links(Base):
    def test_document_through_a_linked_directory(self):
        outside = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, outside)
        with open(os.path.join(outside, "a.doc.yaml"), "w", encoding="utf-8") as f:
            f.write(doc(section("note: x")))
        link_dir(outside, os.path.join(self.root, "j"))
        code, err = self.run_cmd("build", self.root)
        if code == 0:
            self.assertFalse(os.path.exists(os.path.join(outside, "a.html")))
        else:
            self.assertIn("goes through a link", err)
            self.assertFalse(os.path.exists(os.path.join(outside, "a.html")))

    def test_svg_through_a_linked_directory(self):
        outside = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, outside)
        shutil.copy(os.path.join(FIXTURES, "figures", "activity.svg"), outside)
        link_dir(outside, os.path.join(self.root, "j"))
        for path in ("j/activity.svg",):
            with self.subTest(path):
                self.write({"a.doc.yaml": doc(section(f"figure:\n          svg: {path}\n          caption: c"))})
                code, err = self.run_cmd("build", self.root)
                self.assertEqual(code, 1)
                self.assertIn("symbolic links and junctions are not allowed", err)

    def test_orphan_html_through_a_link_is_ng_not_a_crash(self):
        outside = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, outside)
        with open(os.path.join(outside, "x.html"), "w", encoding="utf-8") as f:
            f.write("<!-- docsys:generated version=0.1.0 source=x.doc.yaml -->\n")
        kind = link_dir(outside, os.path.join(self.root, "j"))
        code, err = self.run_cmd("check", self.root)
        if kind == "junction":
            self.assertEqual(code, 1)
            self.assertIn("j/x.html: the HTML is a link or goes through a link", err)
        else:
            # os.walk does not descend into a directory symlink, so the HTML behind it is not seen.
            self.assertEqual((code, err), (0, ""))
        try:
            os.symlink(os.path.join(outside, "missing.html"), os.path.join(self.root, "dangling.html"))
        except OSError as e:
            self.skipTest(f"SKIP: cannot create a symbolic link on this machine ({e})")
        code, err = self.run_cmd("check", self.root)
        self.assertEqual(code, 1)
        self.assertIn("dangling.html: the HTML is a link or goes through a link", err)

    def test_output_symlink_is_not_followed(self):
        outside = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, outside)
        self.write({"a.doc.yaml": doc(section("note: x"))})
        target = os.path.join(outside, "victim.html")
        try:
            os.symlink(target, os.path.join(self.root, "a.html"))
        except OSError as e:
            self.skipTest(f"SKIP: cannot create a symbolic link on this machine ({e})")
        for replace in ([], ["--replace-handwritten"]):
            code, err = self.run_cmd("build", *replace, self.root)
            self.assertEqual(code, 1)
            self.assertIn("goes through a link", err)
            self.assertFalse(os.path.lexists(target))


class Handwritten(Base):
    FILES = {
        "docs/architecture.md": "# アーキテクチャ\n",
        "docs/architecture.html": "<!DOCTYPE html>\n<title>手書き</title>\n",
        "docs/architecture.doc.yaml": doc(section("note: 新しい正本")),
    }

    def test_build_refuses_to_overwrite_handwritten_html(self):
        self.write(self.FILES)
        code, err = self.run_cmd("build", self.root)
        self.assertEqual(code, 1)
        self.assertIn("docs/architecture.html: hand-written HTML exists; rerun with --replace-handwritten", err)
        self.assertEqual(self.read("docs/architecture.html"), self.FILES["docs/architecture.html"].encode())
        code, err = self.run_cmd("check", self.root)
        self.assertEqual(code, 1)
        self.assertIn("hand-written HTML", err)

    def test_output_that_is_a_directory_stops_before_any_write(self):
        self.write({"a.doc.yaml": doc(section("note: x")), "b.doc.yaml": doc(section("note: y"))})
        os.mkdir(os.path.join(self.root, "b.html"))
        for replace in ([], ["--replace-handwritten"]):
            with self.subTest(replace):
                code, err = self.run_cmd("build", *replace, self.root)
                self.assertEqual(code, 1)
                self.assertIn("b.html: the output path exists and is not a file", err)
                self.assertEqual(sorted(os.listdir(self.root)), ["a.doc.yaml", "b.doc.yaml", "b.html"])

    def test_failed_write_removes_the_temporary_file(self):
        self.write({"a.doc.yaml": doc(section("note: x"))})
        with mock.patch("docgen.os.replace", side_effect=OSError("boom")):
            code, err = self.run_cmd("build", self.root)
        self.assertEqual(code, 1)
        self.assertIn("build: NG", err)
        self.assertEqual(os.listdir(self.root), ["a.doc.yaml"])

    def test_replace_flag(self):
        self.write(self.FILES)
        self.assertEqual(self.run_cmd("build", "--replace-handwritten", self.root)[0], 0)
        self.assertTrue(self.read("docs/architecture.html").startswith(b"<!-- docsys:generated"))
        self.assertEqual(self.read("docs/architecture.md"), b"# \xe3\x82\xa2\xe3\x83\xbc\xe3\x82\xad\xe3\x83\x86\xe3\x82\xaf\xe3\x83\x81\xe3\x83\xa3\n")
        self.assertEqual(self.run_cmd("check", self.root)[0], 0)


class Ids(Base):
    def errors(self, files):
        self.write(files)
        code, err = self.run_cmd("build", self.root)
        self.assertEqual(code, 1)
        return err

    def test_duplicate_id(self):
        err = self.errors({"a.doc.yaml": doc(section("note: x", sid="intro") + section("note: y", sid="intro"))})
        self.assertIn("duplicate id 'intro'", err)

    def test_ambiguous_id(self):
        err = self.errors({"a.doc.yaml": doc(section("note: x", sid="intro")),
                           "b.doc.yaml": doc(section("note: x", sid="intro")),
                           "c.doc.yaml": doc(section("note: \"[[intro]]\""))})
        self.assertIn("[[intro]]: ambiguous; qualify it as [[doc-name#ID]]", err)

    def test_qualified_and_local_references_resolve(self):
        self.write({"a.doc.yaml": doc(section("note: x", sid="intro")),
                    "sub/b.doc.yaml": doc(section("note: \"[[intro]] [[a#intro]] [[here]]\"", sid="here"))})
        self.assertEqual(self.run_cmd("build", self.root)[0], 0)
        html = self.read("sub/b.html").decode("utf-8")
        self.assertIn('<a href="../a.html#intro">intro</a> <a href="../a.html#intro">a#intro</a> <a href="#here">here</a>', html)

    def test_local_id_also_in_another_document_is_ambiguous(self):
        err = self.errors({"a.doc.yaml": doc(section("note: x", sid="intro")),
                           "b.doc.yaml": doc(section("note: \"[[intro]] [[b#intro]]\"", sid="intro"))})
        self.assertIn("[[intro]]: ambiguous", err)
        self.assertNotIn("[[b#intro]]", err)

    def test_long_and_newline_file_names(self):
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root)
        self.write({"a" * 100 + ".doc.yaml": doc(section("note: x"))})
        self.assertEqual(self.run_cmd("build", self.root)[0], 0)
        self.assertEqual(self.run_cmd("build", self.root)[0], 0)
        self.assertEqual(self.run_cmd("check", self.root)[0], 0)
        names = ["b" * 101] + ([] if os.name == "nt" else ["c\n"])
        for name in names:
            with self.subTest(name):
                self.root = tempfile.mkdtemp()
                self.addCleanup(shutil.rmtree, self.root)
                self.assertIn("document file names must match", self.errors({name + ".doc.yaml": doc(section("note: x"))}))

    def test_code_in_headings(self):
        self.write({"a.doc.yaml": doc(section("note: x")).replace("title: T", "title: \"`x` doc\"").replace("  - title: S", "  - title: \"`y` sec\"")})
        self.assertEqual(self.run_cmd("build", self.root)[0], 0)
        html = self.read("a.html").decode("utf-8")
        self.assertIn("<h1><code>x</code> doc</h1>", html)
        self.assertIn("<h2>1. <code>y</code> sec</h2>", html)
        self.assertIn("<title>`x` doc</title>", html)

    def test_cross_document_href_is_encoded_and_relative(self):
        self.write({"d #%/a.doc.yaml": doc(section("note: x", sid="intro")),
                    "b.doc.yaml": doc(section("note: \"[[a#intro]]\""))})
        self.assertEqual(self.run_cmd("build", self.root)[0], 0)
        self.assertIn('<a href="./d%20%23%25/a.html#intro">a#intro</a>', self.read("b.html").decode("utf-8"))

    def test_file_names_are_restricted(self):
        names = ["a b", "-x"] + ([] if os.name == "nt" else ["x--><script>alert(1)</script>"])
        for name in names:
            with self.subTest(name):
                self.root = tempfile.mkdtemp()
                self.addCleanup(shutil.rmtree, self.root)
                err = self.errors({name + ".doc.yaml": doc(section("note: x"))})
                self.assertIn("document file names must match", err)
                self.assertFalse(os.path.exists(os.path.join(self.root, name + ".html")))

    def test_titles_cannot_hold_references(self):
        err = self.errors({"a.doc.yaml": doc(section("note: x")).replace("title: T", "title: \"T [[x]]\"")})
        self.assertIn("title", err)
        err = self.errors({"a.doc.yaml": doc(section("note: x")).replace("  - title: S", "  - title: \"[[x]]\"")})
        self.assertIn("sections.0.title", err)

    def test_linked_item_cannot_hold_a_reference(self):
        err = self.errors({"a.doc.yaml": doc(section("list:\n          - text: \"[[intro]]\"\n            link: https://example.com/", sid="intro"))})
        self.assertIn("an item with 'link' cannot contain [[ID]]", err)

    def test_reserved_ids(self):
        for sid in ("toc", "toc-toggle", "main", "sec-1", "f1-x"):
            with self.subTest(sid):
                self.assertIn(f"id '{sid}' is reserved", self.errors({"a.doc.yaml": doc(section("note: x", sid=sid))}))

    def test_unknown_document_in_reference(self):
        self.assertIn("no document named 'zz'", self.errors({"a.doc.yaml": doc(section("note: \"[[zz#A]]\""))}))

    def test_duplicate_document_names(self):
        err = self.errors({"a/x.doc.yaml": doc(section("note: x")), "b/x.doc.yaml": doc(section("note: y"))})
        self.assertIn("document name 'x' is used more than once: a/x.doc.yaml, b/x.doc.yaml", err)


class Validation(Base):
    def errors(self, text, kind="generic"):
        self.write({"a.doc.yaml": text})
        code, err = self.run_cmd("build", self.root)
        self.assertEqual(code, 1)
        return err

    def test_block_not_in_table(self):
        err = self.errors(doc(section("decision:\n          id: D-01\n          title: x")))
        self.assertIn("block 'decision' is not allowed in kind 'generic'", err)
        err = self.errors(doc(section("unknown: x"), kind="decisions"))
        self.assertIn("block 'unknown' is not allowed in kind 'decisions'", err)

    def test_non_string_schema_kind_and_encoding(self):
        self.assertIn("'schema' must be one of", self.errors(doc(section("note: x")).replace("schema: docsys/1", "schema: []")))
        self.assertIn("kind", self.errors(doc(section("note: x")).replace("kind: generic", "kind: []")))
        self.assertIn("not UTF-8", self.errors(doc(section("note: x")).encode("utf-8") + b"\xff"))

    def test_unknown_schema_value(self):
        self.assertIn("'schema' must be one of ['docsys/1']", self.errors(doc(section("note: x")).replace("docsys/1", "docsys/9")))

    def test_uniform_constraint_reports_the_line(self):
        err = self.errors(doc(section("note: " + "あ" * 161)))
        self.assertIn("a.doc.yaml:10: sections.0.blocks.0.note: longer than 160 characters (161)", err)

    def test_table_cells_must_match_columns(self):
        err = self.errors(doc(section("table:\n          columns:\n            - A\n            - B\n          rows:\n            - - a")))
        self.assertIn("row has 1 cells; expected 2", err)

    def test_yaml_error_is_reported_with_line(self):
        self.assertIn("a.doc.yaml:8: flow mapping is not allowed", self.errors(doc("  - {}\n")))


class FigurePaths(Base):
    def setUp(self):
        super().setUp()
        with open(os.path.join(FIXTURES, "figures", "activity.svg"), "rb") as f:
            self.svg = f.read()

    def build_with(self, path):
        self.write({"docs/a.doc.yaml": doc(section(f"figure:\n          svg: \"{path}\"\n          caption: c"))})
        return self.run_cmd("build", os.path.join(self.root, "docs"))

    def test_relative_path_inside_root(self):
        self.write({"docs/img/x.svg": self.svg})
        self.assertEqual(self.build_with("img/x.svg")[0], 0)

    def test_outside_root(self):
        self.write({"x.svg": self.svg})
        for path in ("../x.svg", "img/../../x.svg", "./img/x.svg", "img//x.svg"):
            with self.subTest(path):
                code, err = self.build_with(path)
                self.assertEqual(code, 1)
                self.assertIn("'.', '..' and empty components are not allowed", err)

    def test_absolute_paths(self):
        for p in ("/etc/x.svg", "C:/x.svg", "c:\\\\x.svg", "img\\\\x.svg"):
            with self.subTest(p):
                code, err = self.build_with(p)
                self.assertEqual(code, 1)
                self.assertIn("absolute paths and backslashes are not allowed", err)

    def test_symbolic_link(self):
        self.write({"real/x.svg": self.svg})
        os.makedirs(os.path.join(self.root, "docs"), exist_ok=True)
        try:
            os.symlink(os.path.join(self.root, "real", "x.svg"), os.path.join(self.root, "docs", "link.svg"))
        except (OSError, NotImplementedError) as e:
            self.skipTest(f"SKIP: cannot create a symbolic link on this machine ({e})")
        code, err = self.build_with("link.svg")
        self.assertEqual(code, 1)
        self.assertIn("symbolic links and junctions are not allowed", err)


if __name__ == "__main__":
    unittest.main()
