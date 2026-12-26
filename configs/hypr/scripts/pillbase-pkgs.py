#!/usr/bin/env python3
"""
Updates for the packages Pillbase builds itself, which the config updater (pillbase-update.py) never
touches: the patched wallpaper engine and the Steam Workshop helper. Settings > Updates drives it.

  pillbase-pkgs.py check          JSON: installed vs. latest version of each package
  pillbase-pkgs.py start <key>    start a background update of one package, returns at once
  pillbase-pkgs.py run <key>      the update itself (what start detaches): pull, build, install

An update pulls the package repo into ~/.local/share/pillbase-pkgs/<repo>, builds it as the user
with makepkg, installs it through pkexec (one password prompt, plus one if build tools are missing),
and for the engine restarts the live wallpapers so they run the new build. "quickshell" can be started
too: that rebuilds the distro's own version against the Qt installed now, for update-guard.py, and
restarts the pill. Progress is written to
~/.local/state/pillbase/pkg-update.json, which the page watches, so closing Settings never stops it.
"""

import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

PKG_BASE = os.environ.get("PILLBASE_PKG_BASE", "https://github.com/kundule")
RAW_BASE = os.environ.get("PILLBASE_RAW_BASE", "https://raw.githubusercontent.com/kundule")
HOME = Path.home()
DATA = Path(os.environ.get("XDG_DATA_HOME") or (HOME / ".local" / "share"))
STATE_DIR = Path(os.environ.get("XDG_STATE_HOME") or (HOME / ".local" / "state")) / "pillbase"
PKG_DIR = DATA / "pillbase-pkgs"
STATUS = STATE_DIR / "pkg-update.json"
LOG = STATE_DIR / "pkg-update.log"

PACKAGES = {
    "engine": {"repo": "pillbase-wallpaperengine", "pkg": "linux-wallpaperengine-ricelin",
               "label": "Wallpaper engine"},
    "steam": {"repo": "pillbase-steam", "pkg": "ricelin-steam", "label": "Workshop helper"},
}

# Distro packages that only ever get rebuilt as they are, from Arch's own recipe.
REBUILDS = {
    "quickshell": {"pkg": "quickshell", "label": "Quickshell"},
}
JOBS = {**PACKAGES, **REBUILDS}
ARCH_RECIPES = "https://gitlab.archlinux.org/archlinux/packaging/packages"

ACTIVE = ("pulling", "building", "installing", "restarting")


def build_jobs():
    """
    Parallel compile jobs for a package build: one per CPU thread, but no more than one per
    1.5 GB of RAM. The engine's C++ files take about that much each, and on a 16-thread laptop
    with 5.5 GB a -j16 build runs out of memory and the OOM killer takes the terminal with it.
    """
    try:
        with open("/proc/meminfo") as f:
            kb = next(int(l.split()[1]) for l in f if l.startswith("MemTotal:"))
    except (OSError, StopIteration, ValueError):
        kb = 0
    by_ram = max(1, kb // (1536 * 1024)) if kb else 2
    return max(1, min(os.cpu_count() or 1, by_ram))


def installed_version(pkg):
    try:
        r = subprocess.run(["pacman", "-Q", pkg], capture_output=True, text=True, check=False)
    except OSError:
        return ""
    return r.stdout.split()[1] if r.returncode == 0 and len(r.stdout.split()) > 1 else ""


def latest_version(repo):
    """pkgver-pkgrel from the PKGBUILD on GitHub's main branch (the static values, as makepkg --printsrcinfo)."""
    url = f"{RAW_BASE}/{repo}/main/PKGBUILD"
    with urllib.request.urlopen(url, timeout=10) as resp:
        text = resp.read().decode("utf-8", "replace")
    ver = rel = ""
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("pkgver=") and not ver:
            ver = s.split("=", 1)[1].strip("'\"")
        elif s.startswith("pkgrel=") and not rel:
            rel = s.split("=", 1)[1].strip("'\"")
    if not ver or not rel:
        raise ValueError("no pkgver/pkgrel in the PKGBUILD")
    return f"{ver}-{rel}"


def newer(latest, installed):
    """True when latest is newer than installed, by pacman's own vercmp."""
    try:
        r = subprocess.run(["vercmp", latest, installed], capture_output=True, text=True, check=False)
        return int(r.stdout.strip() or "0") > 0
    except (OSError, ValueError):
        return latest != installed


def read_status():
    try:
        return json.loads(STATUS.read_text())
    except (OSError, ValueError):
        return {}


def write_status(**fields):
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    data = read_status()
    data.update(fields)
    data["at"] = time.time()
    tmp = STATUS.with_suffix(".tmp")
    tmp.write_text(json.dumps(data))
    tmp.replace(STATUS)


def running():
    """The update in progress, if its process is still alive."""
    st = read_status()
    pid = st.get("pid")
    if st.get("phase") in ACTIVE and pid and Path(f"/proc/{pid}").exists():
        return st
    return None


def check():
    rows = []
    for key, p in PACKAGES.items():
        row = {"key": key, "label": p["label"], "pkg": p["pkg"], "installed": installed_version(p["pkg"]),
               "latest": "", "update": False, "error": ""}
        if row["installed"]:
            try:
                row["latest"] = latest_version(p["repo"])
                row["update"] = newer(row["latest"], row["installed"])
            except Exception as exc:  # offline, GitHub down, odd PKGBUILD: report, never crash the page
                row["error"] = f"couldn't read the latest version ({exc.__class__.__name__})"
        rows.append(row)
    return {"packages": rows, "job": running() or read_status()}


def start(key):
    if key not in JOBS:
        return {"ok": False, "error": f"unknown package {key}"}
    if running():
        return {"ok": False, "error": "an update is already running"}
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    LOG.write_text("")
    write_status(key=key, label=JOBS[key]["label"], phase="pulling", error="", pid=0,
                 started=time.time(), finished=0, log=str(LOG))
    proc = subprocess.Popen([sys.executable, os.path.abspath(__file__), "run", key],
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            start_new_session=True)
    write_status(pid=proc.pid)
    return {"ok": True}


def step(argv, cwd=None, env=None):
    """Run one step with its output appended to the log; returns the exit code."""
    with LOG.open("a") as log:
        log.write("$ " + " ".join(argv) + "\n")
        log.flush()
        try:
            return subprocess.run(argv, cwd=cwd, env=env, stdout=log, stderr=subprocess.STDOUT,
                                  stdin=subprocess.DEVNULL, check=False).returncode
        except OSError as exc:
            log.write(f"{exc}\n")
            return 127


def last_log_line():
    try:
        lines = [l for l in LOG.read_text(errors="replace").splitlines() if l.strip()]
        return lines[-1][:200] if lines else ""
    except OSError:
        return ""


def fail(msg):
    write_status(phase="failed", error=msg)
    return 1


def missing_deps(d):
    """
    Repo packages the PKGBUILD in d needs that are not installed, build tools included. They can
    vanish after the installer pulled them: an orphan cleanup removes cmake, since only builds use it.
    A dependency whose command is already on PATH (cargo from rustup) counts as installed.
    """
    r = subprocess.run(["makepkg", "--printsrcinfo"], cwd=d, capture_output=True, text=True, check=False)
    deps = [l.split(" = ", 1)[1].strip() for l in r.stdout.splitlines()
            if l.strip().startswith(("depends = ", "makedepends = "))]
    if not deps:
        return []
    r = subprocess.run(["pacman", "-T", *deps], capture_output=True, text=True, check=False)
    names = [re.split(r"[<>=]", x, maxsplit=1)[0] for x in r.stdout.split()]
    return [n for n in names if not shutil.which(n)]


def rebuild_pkgrel(ver, repo_rel, installed):
    """
    The pkgrel for a local rebuild of ver: one minor step above both the repo's and the installed build
    (2 -> 2.1), so a system update doesn't put the broken build back, while the distro's own next
    rebuild (3) still replaces it.
    """
    rel = repo_rel
    iver, _, irel = installed.rpartition("-")
    if iver == ver and irel and newer(irel, rel):
        rel = irel
    major, _, minor = rel.partition(".")
    return f"{major}.{int(minor or 0) + 1}"


def fetch_recipe(pkg, d):
    """Arch's PKGBUILD for the version in the repos, saved in d with the pkgrel raised. Raises when it can't."""
    env = dict(os.environ, LC_ALL="C")
    r = subprocess.run(["pacman", "-Si", pkg], capture_output=True, text=True, check=False, env=env)
    m = re.search(r"^Version\s*:\s*(?:\d+:)?(\S+)-([\d.]+)$", r.stdout, re.M)
    if not m:
        raise ValueError(f"{pkg} is not in the package repos")
    ver, rel = m.groups()
    url = f"{ARCH_RECIPES}/{pkg}/-/raw/{ver}-{rel.split('.')[0]}/PKGBUILD"
    with urllib.request.urlopen(url, timeout=20) as resp:
        text = resp.read().decode("utf-8")
    text, n = re.subn(r"^pkgrel=.*$", "pkgrel=" + rebuild_pkgrel(ver, rel, installed_version(pkg)), text, flags=re.M)
    if n != 1 or f"pkgver={ver}\n" not in text:
        raise ValueError(f"Arch's recipe for {pkg} looks different than expected")
    d.mkdir(parents=True, exist_ok=True)
    (d / "PKGBUILD").write_text(text)


def restart_wallpapers():
    """Stop the running engines by pid, then let wallpaper.sh start them again with the new binary."""
    pids = subprocess.run(["pgrep", "-f", r"^\./linux-wallpaperengine"], capture_output=True, text=True,
                          check=False).stdout.split()
    for pid in pids:
        try:
            os.kill(int(pid), signal.SIGTERM)
        except (ValueError, OSError):
            pass
    for _ in range(30):
        if not any(Path(f"/proc/{p}").exists() for p in pids):
            break
        time.sleep(0.1)
    if pids:
        step([str(HOME / ".config" / "hypr" / "scripts" / "wallpaper.sh"), "init"])


def run(key):
    p = JOBS[key]
    write_status(pid=os.getpid())
    d = PKG_DIR / p.get("repo", key)
    PKG_DIR.mkdir(parents=True, exist_ok=True)
    if key in REBUILDS:
        try:
            fetch_recipe(p["pkg"], d)
        except (OSError, ValueError) as exc:
            return fail(f"couldn't get the build recipe: {exc}")
    else:
        if (d / ".git").is_dir():
            rc = step(["git", "-C", str(d), "pull", "--ff-only"])
        else:
            rc = step(["git", "clone", f"{PKG_BASE}/{p['repo']}.git", str(d)])
        if rc != 0:
            return fail("couldn't download the package repo: " + last_log_line())

    write_status(phase="building")
    missing = missing_deps(d)
    if missing:
        # installed as explicit packages, so the next orphan cleanup leaves them alone
        rc = step(["pkexec", "pacman", "-S", "--needed", "--noconfirm", *missing])
        if rc in (126, 127):
            return fail("the password prompt was cancelled; the build needs " + ", ".join(missing))
        if rc != 0:
            return fail(f"couldn't install {', '.join(missing)}, which the build needs: " + last_log_line())
    # --nodeps: makepkg would install dependencies with sudo, which a background job has no terminal
    # for, and pacman cannot see tools from outside it (cargo from rustup). Handled just above.
    jobs = str(build_jobs())
    env = dict(os.environ, MAKEFLAGS=f"-j{jobs}", CMAKE_BUILD_PARALLEL_LEVEL=jobs)
    # a rebuild must not reuse objects compiled against the old Qt
    clean = ["--cleanbuild"] if key in REBUILDS else []
    rc = step(["makepkg", "-f", "--noconfirm", "--nodeps", *clean], cwd=d, env=env)
    if rc != 0:
        return fail("the build failed: " + last_log_line())
    files = subprocess.run(["makepkg", "--packagelist"], cwd=d, capture_output=True, text=True,
                           check=False).stdout.split()
    files = [f for f in files if Path(f).exists()]
    if not files:
        return fail("the build finished but left no package file")

    write_status(phase="installing")
    rc = step(["pkexec", "pacman", "-U", "--noconfirm", *files])
    if rc in (126, 127):
        return fail("the password prompt was cancelled; the build is kept, try again to install it")
    if rc != 0:
        return fail("pacman couldn't install it: " + last_log_line())

    if key == "engine":
        write_status(phase="restarting")
        restart_wallpapers()
    elif key == "quickshell":
        # only the pill: the lock may be holding the screen, and it moves over at the next login
        write_status(phase="restarting")
        step(["sh", str(HOME / ".config" / "hypr" / "scripts" / "pillbase"), "restart", "pill"])
    write_status(phase="done", error="", version=installed_version(p["pkg"]), finished=time.time())
    return 0


def main(argv):
    if len(argv) >= 2 and argv[1] == "check":
        print(json.dumps(check()))
        return 0
    if len(argv) >= 3 and argv[1] == "start":
        print(json.dumps(start(argv[2])))
        return 0
    if len(argv) >= 3 and argv[1] == "run" and argv[2] in JOBS:
        try:
            return run(argv[2])
        except Exception as exc:
            return fail(f"unexpected error: {exc}")
    print("usage: pillbase-pkgs.py check | start <engine|steam|quickshell> | run <engine|steam|quickshell>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
