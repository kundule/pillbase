#!/usr/bin/env python3
"""Self-test for file-search.py in a made-up home folder; opens and copies nothing."""
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
TMP = Path(os.path.realpath(tempfile.mkdtemp(prefix="file-search-")))
os.environ.update(HOME=str(TMP), XDG_DATA_HOME=str(TMP / ".local/share"))
spec = importlib.util.spec_from_file_location("file_search", HERE / "file-search.py")
x = importlib.util.module_from_spec(spec)
spec.loader.exec_module(x)

SEEN = [b"Work/Report 2026.odt", b"Work/annual-report.pdf", b"Work/deep/er/report.txt", b"Work/preporting.txt", b"Report/unrelated.txt", b"-n.txt", b"a\nb.txt", b"caf\xe9.txt",
        "ÉCOLE.txt".encode(), "e\u0301cole two.txt".encode(), b"Net drive [x]/keep*.txt"]
UNSEEN = [b".ssh/id_report", b".hidden report", b"node_modules/report.js", b"Work/.git/report", b"cache/report", b"report.kdbx", b"keyrings/report", b"Net drive [1]/report.txt"]


def make(name, body=b"x"):
    path = os.fsencode(TMP) + b"/" + name
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(body)
    return path


def listed(cmd):
    out = subprocess.run(cmd, cwd=TMP, capture_output=True, check=True).stdout
    assert out.endswith(b"\0")
    return set(out[:-1].split(b"\0"))


def listing():
    table = TMP / ".mounts"
    table.write_bytes(b"1 2 0:3 / %s/Net\\040drive\\040[1] rw - nfs4 far:/x rw\n1 2 0:3 / %s/Disk rw shared:1 - ext4 /dev/x rw\n1 2 0:3 / /mnt/y rw - cifs //y rw\n" % ((os.fsencode(TMP),) * 2))
    away = x.network_drives(table)
    assert away == [os.fsencode(TMP) + b"/Net drive [1]"], away
    want = {b"./" + n for n in SEEN} | {b"./" + os.path.dirname(n) + b"/" for n in SEEN if b"/" in n} | {b"./Work/deep/"}
    which, real = x.shutil.which, shutil.which("fd") or shutil.which("fdfind")
    try:
        for tool in ([real] if real else []) + [None]:
            x.shutil.which = lambda n, tool=tool: tool
            got = listed(x.lister(away))
            assert got == want, (tool, got ^ want)
    finally:
        x.shutil.which = which


def searching():
    names = b"".join(b"./" + n + b"\0" for n in SEEN)

    def find(q, recent=()):
        return [names[a + 2:b] for a, b in x.search(names.lower(), q, recent)[0]]
    assert find("report") == [b"Work/deep/er/report.txt", b"Work/Report 2026.odt", b"Work/annual-report.pdf", b"Work/preporting.txt"], find("report")
    assert find("work annual") == [b"Work/annual-report.pdf"] and find("Work/annual") == find("work annual")
    assert find(f"{TMP}/Work/annual") == find("~/work/annual") == find("work annual")
    assert set(find("école")) == {"ÉCOLE.txt".encode(), "e\u0301cole two.txt".encode()}
    assert find("report 2026", ) == [b"Work/Report 2026.odt"] and find("nope") == [] == find("  ")
    assert find("odt", {b"./work/report 2026.odt"}) == [b"Work/Report 2026.odt"]
    same = b"./b/one.txt\0./a/one.txt\0"
    assert x.search(same, "one", {b"./a/one.txt"})[0][0][0] == 12, "a recent file goes before its equals"
    assert x.search(names.lower() * 200, "t", stale=lambda: True) is None


def answers():
    recent = "".join(f'<bookmark href="file://{TMP}/{n}" modified="2026-01-0{i}T00:00:00Z"/>' for i, n in enumerate(("-n.txt", "gone.txt", ".ssh/id_report", "caf%E9.txt", "report.kdbx")))
    make(b".local/share/recently-used.xbel", f'<xbel><bookmark href="https://x/y"/><bookmark/>{recent}</xbel>'.encode())
    p = subprocess.Popen([sys.executable, HERE / "file-search.py", "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def ask(*lines):
        p.stdin.write("".join(json.dumps(q) + "\n" for q in lines))
        p.stdin.flush()
        while True:
            got = json.loads(p.stdout.readline())
            if got["q"] == lines[-1] and not got["more"]:
                return got["rows"]
    assert [r["ref"].rpartition("/")[2] for r in ask("")] == ["caf%E9.txt", "-n.txt"]
    got = ask("r", "re", "a b", "b.txt")[0]
    assert got == {"ref": f"{TMP}/a%0Ab.txt", "name": "a\ufffdb.txt", "dir": "~", "kind": "file-text"}, got
    assert ask("deep")[0]["kind"] == "folder"
    p.stdin.close()
    assert p.wait(5) == 0, "it ends when the pill does"
    make(b".local/share/recently-used.xbel", b"<xbel><bookmark")
    assert x.recent_files([]) == []


def opening():
    did = []
    x.start = lambda cmd: did.append(cmd)
    x.show = lambda path: did.append("shown")
    apps = {"text/plain": "edit.desktop", "image/png": "look.desktop", "application/x-thing": "wine.desktop"}
    kinds = {}
    x.said = lambda *cmd: (apps.get(cmd[-1], "") if "default" in cmd else kinds.get(os.path.basename(cmd[-1]), "text/plain")) if cmd[0] == "xdg-mime" else "text/plain"
    make(b".local/share/applications/edit.desktop", b"[Desktop Entry]\nExec=edit --name %c %F\nTerminal=true\n")
    make(b".local/share/applications/look.desktop", b"[Desktop Entry]\nExec=look %U\n")
    mod = x.agent()
    mod.runs_it = lambda kind: kind == "application/x-thing"
    x.agent = lambda: mod
    os.environ["TERMINAL"] = "term"

    def opened(name, kind="text/plain", body=b"x"):
        did.clear()
        path = make(name, body)
        kinds[os.path.basename(path)] = kind
        x.open_file(path)
        assert len(did) == 1, (name, did)
        return did[0]
    assert opened(b"-n.txt") == ["term", "-e", "edit", "--name", f"{TMP}/-n.txt"], "a terminal app gets a terminal"
    assert opened(b"n.md", "text/markdown")[-1] == f"{TMP}/n.md", "Markdown goes to the text editor"
    assert opened(b"empty", "application/x-zerosize", b"")[0] == "term", "an empty file goes to the text editor"
    assert opened(b"p.png", "image/png") == ["xdg-open", os.fsencode(TMP) + b"/p.png"]
    for name, kind, body in ((b"a.desktop", "text/plain", b""), (b"a.txt", "text/plain", b"#!/bin/sh"), (b"b.txt", "text/plain", b"MZ"), (b"c", "text/plain", b"\x7fELF"),
                             (b"d.txt", "application/x-desktop", b""), (b"e.txt", "text/plain", b"\n[Desktop Entry]\n"), (b"f.EXE", "text/plain", b""), (b"g.sh", "text/plain", b""),
                             (b"h.thing", "application/x-thing", b""), (b"i.odd", "application/odd", b""), (b"j.png", "", b"")):
        assert opened(name, kind, body) == "shown", name
    did.clear()
    os.mkfifo(TMP / "pipe.txt")
    os.symlink(TMP / "g.sh", TMP / "innocent.txt")
    for name in ("pipe.txt", "innocent.txt"):
        x.open_file(os.fsencode(TMP / name))
    x.open_file(os.fsencode(TMP / "Work"))
    assert did == ["shown", "shown", ["xdg-open", os.fsencode(TMP / "Work")]], did


def main():
    try:
        for n in SEEN + UNSEEN:
            make(n)
        listing()
        searching()
        answers()
        opening()
    finally:
        shutil.rmtree(TMP)
    print("ok")


if __name__ == "__main__":
    main()
