"""Compatibility entry: the implementation lives in plugins/docs/docsys/diagrams/pkgplan.py."""
import importlib.util
import os
import sys

_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "docsys", "diagrams")
sys.path.insert(0, os.path.normpath(_dir))
if not os.path.isfile(os.path.join(_dir, "pkgplan.py")):
    raise ImportError("this file is only a forwarding stub; copy ${CLAUDE_PLUGIN_ROOT}/docsys/diagrams/pkgplan.py "
                      "(and diagsvg.py) instead, or add ${CLAUDE_PLUGIN_ROOT}/docsys/diagrams to sys.path")
_spec = importlib.util.spec_from_file_location(__name__, os.path.join(_dir, "pkgplan.py"))
_mod = importlib.util.module_from_spec(_spec)
sys.modules[__name__] = _mod
_spec.loader.exec_module(_mod)
