#!/usr/bin/env python3
"""
Self-test for pillbase-pkgs.py's ready-built engine: a small stand-in release on a local web server, a stand-in for
the root command that only writes down what it was asked, and no real build. Installs nothing.
"""
import functools
import hashlib
import http.server
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
NAME, VERSION = "linux-wallpaperengine-ricelin", "r1.abc-7"
FILE = f"{NAME}-{VERSION}-{os.uname().machine}.pkg.tar.zst"


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass


def make_package(web, program, version=VERSION, depend="glibc"):
    """A package holding program as the engine, on the web server with its prebuilt.json and PKGBUILD."""
    repo = web / "pillbase-wallpaperengine"
    shutil.rmtree(repo, ignore_errors=True)
    with tempfile.TemporaryDirectory() as d:
        exe = Path(d) / "opt" / "linux-wallpaperengine" / "linux-wallpaperengine"
        exe.parent.mkdir(parents=True)
        exe.write_bytes(program)
        exe.chmod(0o755)
        (Path(d) / ".PKGINFO").write_text(f"pkgname = {NAME}\npkgver = {VERSION}\ndepend = {depend}\n")
        release = repo / "releases" / "download" / version
        release.mkdir(parents=True)
        subprocess.run(["bsdtar", "--zstd", "-cf", str(release / FILE), "-C", d, ".PKGINFO", "opt"], check=True)
    data = (release / FILE).read_bytes()
    main = repo / "main"
    main.mkdir()
    ver, rel = VERSION.split("-")
    (main / "PKGBUILD").write_text(f"pkgver={ver}\npkgrel={rel}\n")
    info = {"version": version, "arch": os.uname().machine, "file": FILE,
            "sha256": hashlib.sha256(data).hexdigest(), "size": len(data)}
    (main / "prebuilt.json").write_text(json.dumps(info))
    return main / "prebuilt.json", info


def main():
    if not all(map(shutil.which, ("pacman", "bsdtar", "ldd", "curl"))):
        print("skipped, this needs pacman, bsdtar, ldd and curl")
        return
    tmp = Path(tempfile.mkdtemp())
    web = tmp / "web"
    web.mkdir()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=str(web)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_port}"
    asked = tmp / "asked"
    root = tmp / "root"
    root.write_text(f'#!/bin/sh\necho "$*" >> {asked}\n')
    root.chmod(0o755)
    os.environ.update(XDG_DATA_HOME=str(tmp / "data"), XDG_STATE_HOME=str(tmp / "state"), PILLBASE_PKG_BASE=base,
                      PILLBASE_RAW_BASE=base, PILLBASE_ROOT=str(root))
    spec = importlib.util.spec_from_file_location("pillbase_pkgs", HERE / "pillbase-pkgs.py")
    p = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(p)
    have = {"v": ""}
    p.installed_version = lambda pkg: have["v"]
    restart, p.restart_wallpapers = p.restart_wallpapers, lambda: None
    built = []
    p.build = lambda key, _: (built.append(key) or [], "built here")

    def attempt(how="install"):
        built.clear()
        asked.write_text("")
        code = p.main(["x", how, "engine"])
        return code, asked.read_text(), list(built)

    true = Path(os.path.realpath(shutil.which("true"))).read_bytes()
    good = f"pacman -U --noconfirm {p.PKG_DIR / FILE}\n"

    make_package(web, true)
    code, said, here = attempt()
    assert (code, said, here) == (0, good, []), (code, said, here)
    assert not (p.PKG_DIR / FILE).exists() and not list(p.PKG_DIR.glob(".check-*")), "it cleans up"

    have["v"] = VERSION
    assert attempt() == (0, "", []), "nothing to do when it is up to date"
    have["v"] = "r1.abc-6"
    assert attempt()[1] == good, "an older one is updated"
    have["v"] = ""

    make_package(web, true, depend="pillbase-no-such-package")
    code, said, here = attempt()
    assert said.splitlines()[0] == "pacman -S --needed --noconfirm pillbase-no-such-package", said

    path, info = make_package(web, true)
    for change in ({"sha256": "0" * 64}, {"version": "r1.abc-6"}, {"arch": "riscv64"}, {"file": "../" + FILE}, {"size": "x"}):
        path.write_text(json.dumps({**info, **change}))
        code, said, here = attempt()
        assert code == 1 and not said and here == ["engine"], (change, code, said, here)
        assert not (p.PKG_DIR / FILE).exists(), change
    path.write_text("not json")
    assert attempt()[2] == ["engine"]
    path.write_text(json.dumps(info))
    os.environ["PILLBASE_BUILD"] = "source"
    assert attempt()[2] == ["engine"]
    del os.environ["PILLBASE_BUILD"]

    assert b"libc.so.6\0" in true
    make_package(web, true.replace(b"libc.so.6\0", b"libq.so.6\0"))
    code, said, here = attempt()
    assert not said and here == ["engine"], "a package this system has no libraries for is not installed"

    # the background job of Settings > Updates: progress in the status file, output in the log
    p.TERMINAL, p.ROOT = False, str(root)
    make_package(web, true)
    p.STATE_DIR.mkdir(parents=True, exist_ok=True)
    code, said, here = attempt("run")
    status = json.loads(p.STATUS.read_text())
    assert (code, said, here, status["phase"]) == (0, good, [], "done"), (code, said, here, status)
    assert "Downloading" in p.LOG.read_text()
    server.shutdown()

    # an engine that ignores the first request is gone before wallpaper.sh is asked to start the new one. Only this
    # stand-in is ever looked at: the real wallpaper keeps running
    stuck = subprocess.Popen([sys.executable, "-c", "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); "
                              "print(1, flush=True); time.sleep(60)"], stdout=subprocess.PIPE)
    stuck.stdout.readline()
    p.engine_pids = lambda: [stuck.pid] if stuck.poll() is None else []
    steps = []
    p.step = lambda argv: steps.append((argv[-1], stuck.poll()))
    real, p.time.monotonic = time.monotonic, lambda: real() * 10
    restart()
    p.time.monotonic = real
    assert steps == [("init", -9)], steps
    restart()
    assert len(steps) == 1, "nothing to start again when no live wallpaper was running"
    shutil.rmtree(tmp)
    print("ok")


if __name__ == "__main__":
    sys.exit(main())
