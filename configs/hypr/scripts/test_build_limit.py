#!/usr/bin/env python3
"""Self-test for build_limit.py: how many jobs fit, the makepkg settings, the memory cap and the second try."""
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_limit as b  # noqa: E402

GB = b.GB


def mem(total, free, swap=4):
    return {"MemTotal": int(total * GB), "MemAvailable": int(free * GB), "SwapTotal": swap * GB}


def numbers():
    b.os.cpu_count = lambda: 16
    assert b.jobs(mem(5.5, 3.6)) == 2
    assert b.jobs(mem(5.5, 3.6, swap=0)) == 1, "no swap leaves more free"
    assert b.jobs(mem(5.5, 0.5)) == 1
    assert b.jobs(mem(32, 25)) == 16
    assert b.jobs({}) == 1
    assert b.cap_kb(mem(5.5, 0.5)) == GB and b.cap_kb(mem(8, 5)) == 4 * GB and b.cap_kb({}) == 0
    assert b.small(mem(8, 5)) and not b.small(mem(16, 5))


def makepkg_settings():
    with tempfile.TemporaryDirectory() as d:
        home = Path(d)
        (home / ".makepkg.conf").write_text('MAKEFLAGS="-j99"\nOPTIONS=(strip lto)\nLTOFLAGS="-flto=auto"\nBUILDDIR=/tmp/x\nPKGEXT=mine\n')
        conf = home / "conf"

        def read(small):
            conf.write_text(b.makepkg_conf(3, small))
            return subprocess.run(["bash", "-c", f'source {conf}; echo "$MAKEFLAGS|$LTOFLAGS|${{OPTIONS[*]}}|$BUILDDIR|$PKGEXT"'],
                                  capture_output=True, text=True, check=False,
                                  env={"HOME": d, "PATH": os.environ["PATH"]}).stdout.strip()
        assert read(True) == "-j3|-flto=3|strip !lto||mine", read(True)
        assert read(False) == "-j3|-flto=3|strip lto|/tmp/x|mine", read(False)


def cap():
    """A program that takes 500 MB under a 150 MB cap is stopped, tried once more with one job, and reported."""
    hog = "x = bytearray(b'1') * (500 << 20)"
    real_wrap, real_mem, tries, said = b.wrap, b.meminfo, [], []
    b.meminfo = lambda: mem(5.5, 3.6)

    def wrap(argv, cap_):
        cmd, capped = real_wrap(argv, 150 * 1024)
        tries.append(capped)
        i = cmd.index("OOMPolicy=continue") + 1 if capped else 0
        return (cmd[:i] + ["-p", "MemorySwapMax=0"] + cmd[i:] if capped else ["sh", "-c", "exit 1"]), capped
    b.wrap = wrap
    rc = b.run([sys.executable, "-c", hog], say=said.append)
    assert len(tries) == 2 and len(said) == 1, tries
    if tries[0]:
        assert rc == b.OUT_OF_MEMORY, rc
    else:
        print("no user session here: the cap itself was not tested")
    tries.clear()
    b.wrap = lambda a, c: tries.append(1) or real_wrap(a, c)
    if real_wrap(["true"], GB)[1]:
        assert b.run(["sh", "-c", 'x=5; exit "$x"']) == 5 and len(tries) == 1, "an ordinary failure is not tried again"
    b.wrap, b.meminfo = real_wrap, real_mem


def shell():
    out = subprocess.run(["sh", "-c", b.shell_line("echo \"it's $CARGO_BUILD_JOBS\" && exit 4")],
                         capture_output=True, text=True, check=False)
    assert out.returncode == 4 and out.stdout.startswith("it's ") and out.stdout.strip()[5:].isdigit(), out


if __name__ == "__main__":
    numbers()
    if shutil.which("makepkg"):
        makepkg_settings()
    cap()
    shell()
    print("ok")
