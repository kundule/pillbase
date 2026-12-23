#!/usr/bin/env python3
"""Self-test for update-guard.py: its parsers, what counts as new, and the rebuild's version numbers. Changes nothing."""
import importlib.util
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("update_guard", HERE / "update-guard.py")
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)


def main():
    assert g.parse_qt("Quickshell: 0.3.2\nQt: 6.12.1 (built against 6.12.0)\n") == ("6.12.1", "6.12.0")
    assert g.parse_qt("something else") is None
    assert g.parse_missing("\tlibc.so.6 => /usr/lib/libc.so.6 (0x1)\n\tlibfoo.so.3 => not found\n") == ["libfoo.so.3"]
    assert g.parse_missing("/usr/bin/x: /usr/lib/libQt6Core.so.6: version `Qt_6.13' not found (required by x)") \
        == ["libQt6Core.so.6"]

    rel = g.pkgs.rebuild_pkgrel
    if g.shutil.which("vercmp"):
        assert rel("0.3.2", "1.1", "0.3.2-2") == "2.1"
        assert rel("0.3.2", "1.1", "0.3.2-1.1") == "1.2"
        assert rel("0.4.0", "1", "0.3.2-2") == "1.1"

    g.STATE = Path(tempfile.mkdtemp()) / "state" / "update-guard.json"
    g.PACMAN_LOCK = Path("/nonexistent")
    g.shutil.which = lambda name: "/usr/bin/" + name
    qt = [g.problem("quickshell", "Quickshell needs a rebuild", "built for A", "quickshell")]
    now = {"found": qt}
    g.check_quickshell = lambda: now["found"]
    g.check_hyprland = g.check_own = g.check_foreign = lambda: []
    said, fixed = [], []
    answer = {"a": ""}
    g.notify = lambda title, body, *a: said.append(title) or answer["a"]
    g.fix = fixed.append

    g.after()
    g.after()
    assert len(said) == 1, "an announced problem is not repeated"
    now["found"] = []
    g.after()
    now["found"] = qt
    answer["a"] = "fix"
    g.after()
    assert len(said) == 2, "a problem that came back is announced again"
    assert fixed == ["quickshell"]
    print("ok")


if __name__ == "__main__":
    main()
