#!/usr/bin/env python3
"""
Updates for the packages Pillbase builds itself, which the config updater (pillbase-update.py) never
touches: the patched wallpaper engine and the Steam Workshop helper. Settings > Updates drives it.

  pillbase-pkgs.py check          JSON: installed vs. latest version of each package
  pillbase-pkgs.py start <key>    start a background update of one package, returns at once
  pillbase-pkgs.py run <key>      the update itself (what start detaches): download or build, install
  pillbase-pkgs.py install <key>  the same in this terminal, for the installer; does nothing when it is up to date

The wallpaper engine comes ready-built from its GitHub release when that has the latest version and works
with the libraries on this computer; its sha256 has to match prebuilt.json in the package repo. Otherwise,
or with PILLBASE_BUILD=source, it is built here like the rest: the package repo is pulled into
~/.local/share/pillbase-pkgs/<repo>, built as the user with makepkg under build_limit.py's memory limits, and
the build folder removed once it is installed. Installing goes through pkexec (one password prompt, plus one
if other packages are missing), or $PILLBASE_ROOT for the installer. For the engine the live wallpapers are
restarted so they run the new version. "quickshell" can be started
too: that rebuilds the distro's own version against the Qt installed now, for update-guard.py, and
restarts the pill. Progress is written to
~/.local/state/pillbase/pkg-update.json, which the page watches, so closing Settings never stops it.
"""

import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_limit  # noqa: E402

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
               "label": "Wallpaper engine", "prebuilt": True, "disk": 6},
    "steam": {"repo": "pillbase-steam", "pkg": "ricelin-steam", "label": "Workshop helper", "disk": 1},
}

# Distro packages that only ever get rebuilt as they are, from Arch's own recipe.
REBUILDS = {
    "quickshell": {"pkg": "quickshell", "label": "Quickshell", "disk": 4},
}
JOBS = {**PACKAGES, **REBUILDS}
ARCH_RECIPES = "https://gitlab.archlinux.org/archlinux/packaging/packages"

ACTIVE = ("downloading", "pulling", "building", "installing", "restarting")

# The command that installs as root, and whether this runs in the installer's terminal: then programs talk to the
# person directly, and the page's progress file is left alone.
ROOT = "pkexec"
TERMINAL = False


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
    if TERMINAL:
        return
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


def note(line):
    if TERMINAL:
        print("  " + line, flush=True)
        return
    with LOG.open("a") as log:
        log.write(line + "\n")


def step(argv, cwd=None, limited=False):
    """
    Run one step with its output appended to the log, or shown in the installer's terminal; returns the exit
    code. limited runs a compile under build_limit.py's memory limits.
    """
    def go(**where):
        if limited:
            return build_limit.run(argv, cwd=cwd, say=note, **where)
        return subprocess.run(argv, cwd=cwd, check=False, **where).returncode

    note("$ " + " ".join(argv))
    try:
        if TERMINAL:
            return go()
        with LOG.open("a") as log:
            return go(stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    except OSError as exc:
        note(str(exc))
        return 127


def as_root(*argv):
    return step([ROOT, *argv])


def last_log_line():
    if TERMINAL:
        return "see the messages above"
    try:
        lines = [l for l in LOG.read_text(errors="replace").splitlines() if l.strip()]
        return lines[-1][:200] if lines else ""
    except OSError:
        return ""


def fail(msg):
    if TERMINAL:
        print("  " + msg, file=sys.stderr)
    write_status(phase="failed", error=msg)
    return 1


def missing_deps(d):
    """
    Repo packages the PKGBUILD in d needs that are not installed, build tools included. They can
    vanish after the installer pulled them: an orphan cleanup removes cmake, since only builds use it.
    """
    r = subprocess.run(["makepkg", "--printsrcinfo"], cwd=d, capture_output=True, text=True, check=False)
    deps = [l.split(" = ", 1)[1].strip() for l in r.stdout.splitlines()
            if l.strip().startswith(("depends = ", "makedepends = "))]
    return not_installed(deps)


def not_installed(deps):
    """
    The names among deps pacman doesn't have. One whose command is already on PATH (cargo from rustup)
    counts as installed.
    """
    if not deps:
        return []
    r = subprocess.run(["pacman", "-T", *deps], capture_output=True, text=True, check=False)
    names = [re.split(r"[<>=]", x, maxsplit=1)[0] for x in r.stdout.split()]
    return [n for n in names if not shutil.which(n)]


def add_missing(missing):
    """
    Install missing repo packages; an error message, or "". They become explicit packages, so the next
    orphan cleanup leaves them alone.
    """
    if not missing:
        return ""
    rc = as_root("pacman", "-S", "--needed", "--noconfirm", *missing)
    if ROOT == "pkexec" and rc in (126, 127):
        return "the password prompt was cancelled; this needs " + ", ".join(missing)
    if rc != 0:
        return f"couldn't install {', '.join(missing)}: " + last_log_line()
    return ""


def prebuilt_info(p):
    """prebuilt.json of a package whose release is the latest version and runs on this processor, else None."""
    if not p.get("prebuilt") or os.environ.get("PILLBASE_BUILD") == "source":
        return None
    try:
        with urllib.request.urlopen(f"{RAW_BASE}/{p['repo']}/main/prebuilt.json", timeout=15) as resp:
            info = json.loads(resp.read(65536))
        want = latest_version(p["repo"])
        good = (info["version"] == want and info["arch"] == os.uname().machine
                and re.fullmatch(re.escape(f"{p['pkg']}-{want}-{info['arch']}") + r"\.pkg\.tar\.zst", info["file"])
                and re.fullmatch(r"[0-9a-f]{64}", info["sha256"]) and 0 < int(info["size"]) < 1 << 30)
    except (OSError, ValueError, KeyError, TypeError):
        return None
    return info if good else None


def missing_libs(package):
    """
    Libraries the programs in a downloaded engine package can't find on this computer, once its dependencies are
    installed: it was linked against one version of ffmpeg, mpv and the rest, and these move on.
    """
    with tempfile.TemporaryDirectory(dir=PKG_DIR, prefix=".check-") as d:
        r = subprocess.run(["bsdtar", "-xf", str(package), "-C", d, "opt"], capture_output=True, text=True, check=False)
        exe = Path(d) / "opt" / "linux-wallpaperengine" / "linux-wallpaperengine"
        if r.returncode != 0 or not exe.exists():
            return ["the package itself"]
        env = dict(os.environ, LC_ALL="C", LD_LIBRARY_PATH=f"{exe.parent}:{exe.parent}/lib")
        r = subprocess.run(["ldd", str(exe)], capture_output=True, text=True, check=False, env=env)
    found = re.findall(r"^\s*(\S+) => not found", r.stdout, re.M)
    found += re.findall(r"([^/\s]+): version `[^']+' not found", r.stdout + r.stderr)
    return sorted(set(found)) or ([] if r.returncode == 0 else ["the package itself"])


def fetch_prebuilt(p, info):
    """The ready-built package, checked, or None with the reason in the log: then it is built here instead."""
    dest = PKG_DIR / info["file"]
    part = dest.with_suffix(".part")
    url = f"{PKG_BASE}/{p['repo']}/releases/download/{info['version']}/{info['file']}"
    try:
        if not dest.exists():
            note(f"Downloading {url} ({int(info['size']) >> 20} MB)")
            if step(["curl", "-fL", "--retry", "3", "-C", "-", "--progress-bar", "-o", str(part), url]) != 0:
                part.unlink(missing_ok=True)
                note("The ready-built package didn't download")
                return None
            part.replace(dest)
        digest = hashlib.sha256()
        with dest.open("rb") as f:
            while block := f.read(1 << 20):
                digest.update(block)
        if digest.hexdigest() != info["sha256"]:
            dest.unlink()
            note("The ready-built package has the wrong checksum, not using it")
            return None
        text = subprocess.run(["bsdtar", "-xOf", str(dest), ".PKGINFO"], capture_output=True, text=True, check=False).stdout
        problem = add_missing(not_installed(re.findall(r"^depend = (\S+)", text, re.M)))
        if problem:
            note(problem)
            return None
        libs = missing_libs(dest)
        if libs:
            dest.unlink()
            note("The ready-built package doesn't match this system's libraries: " + ", ".join(libs))
            return None
        return dest
    except OSError as exc:
        note(f"Couldn't use the ready-built package: {exc}")
        return None


def install_files(files):
    """pacman -U; an error message, or ""."""
    write_status(phase="installing")
    rc = as_root("pacman", "-U", "--noconfirm", *map(str, files))
    if ROOT == "pkexec" and rc in (126, 127):
        return "the password prompt was cancelled; the package is kept, try again to install it"
    if rc != 0:
        return "pacman couldn't install it: " + last_log_line()
    return ""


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


def engine_pids():
    """The running engines and the browser processes of web wallpapers: what wallpaper.sh takes for a running engine."""
    found = []
    for how in (["-f", r"^\./linux-wallpaperengine"], ["-x", "linux-wallpaper"]):
        found += subprocess.run(["pgrep", *how], capture_output=True, text=True, check=False).stdout.split()
    return sorted({int(p) for p in found})


def restart_wallpapers():
    """
    Stop the running engines, then let wallpaper.sh start them again with the new binary. It starts nothing while an
    old one is still there, and one can take a while: a web wallpaper closes its browser first, and a crash on the way
    out stays until its core dump is written.
    """
    if not engine_pids():
        return
    for sig, wait in ((signal.SIGTERM, 8), (signal.SIGKILL, 15)):
        for pid in engine_pids():
            try:
                os.kill(pid, sig)
            except OSError:
                pass
        end = time.monotonic() + wait
        while engine_pids() and time.monotonic() < end:
            time.sleep(0.1)
        if not engine_pids():
            break
    step([str(HOME / ".config" / "hypr" / "scripts" / "wallpaper.sh"), "init"])


def build(key, p):
    """Get the recipe and build the package here. (package files, error message)"""
    d = PKG_DIR / p.get("repo", key)
    write_status(phase="pulling")
    if key in REBUILDS:
        try:
            fetch_recipe(p["pkg"], d)
        except (OSError, ValueError) as exc:
            return [], f"couldn't get the build recipe: {exc}"
    else:
        if (d / ".git").is_dir():
            rc = step(["git", "-C", str(d), "pull", "--ff-only"])
        else:
            rc = step(["git", "clone", f"{PKG_BASE}/{p['repo']}.git", str(d)])
        if rc != 0:
            return [], "couldn't download the package repo: " + last_log_line()

    write_status(phase="building")
    free = shutil.disk_usage(d).free >> 30
    if free < p["disk"] and not (d / "src").is_dir():
        return [], f"building it needs about {p['disk']} GB of disk space and only {free} GB is free"
    problem = add_missing(missing_deps(d))
    if problem:
        return [], problem
    # --nodeps: makepkg would install dependencies with sudo, which a background job has no terminal
    # for, and pacman cannot see tools from outside it (cargo from rustup). Handled just above.
    # a rebuild must not reuse objects compiled against the old Qt
    clean = ["--cleanbuild"] if key in REBUILDS else []
    rc = step(["makepkg", "-f", "--noconfirm", "--nodeps", *clean], cwd=d, limited=True)
    if rc == build_limit.OUT_OF_MEMORY:
        return [], "the build ran out of memory; close some programs and try again"
    if rc != 0:
        return [], "the build failed: " + last_log_line()
    files = subprocess.run(["makepkg", "--packagelist"], cwd=d, capture_output=True, text=True,
                           check=False).stdout.split()
    files = [f for f in files if Path(f).exists()]
    return files, "" if files else "the build finished but left no package file"


def clean_up(key, p, files):
    """After an install: the build folders (4 GB for the engine) and the installed package files."""
    d = PKG_DIR / p.get("repo", key)
    for sub in ("src", "pkg"):
        shutil.rmtree(d / sub, ignore_errors=True)
    for f in map(Path, files):
        if PKG_DIR in f.parents:
            f.unlink(missing_ok=True)


def run(key):
    p = JOBS[key]
    write_status(pid=os.getpid())
    PKG_DIR.mkdir(parents=True, exist_ok=True)
    files = []
    info = prebuilt_info(p)
    if info:
        write_status(phase="downloading")
        ready = fetch_prebuilt(p, info)
        files = [ready] if ready else []
    if not files:
        files, problem = build(key, p)
        if problem:
            return fail(problem)
    problem = install_files(files)
    if problem:
        return fail(problem)
    clean_up(key, p, files)

    if key == "engine":
        write_status(phase="restarting")
        restart_wallpapers()
    elif key == "quickshell":
        # only the pill: the lock may be holding the screen, and it moves over at the next login
        write_status(phase="restarting")
        step(["sh", str(HOME / ".config" / "hypr" / "scripts" / "pillbase"), "restart", "pill"])
    write_status(phase="done", error="", version=installed_version(p["pkg"]), finished=time.time())
    return 0


def install(key):
    """Install or update one package in this terminal."""
    global ROOT, TERMINAL
    ROOT, TERMINAL = os.environ.get("PILLBASE_ROOT") or "sudo", True
    p = PACKAGES[key]
    have = installed_version(p["pkg"])
    try:
        if have and not newer(latest_version(p["repo"]), have):
            print(f"  {p['pkg']} {have} is already installed")
            return 0
    except (OSError, ValueError):
        pass  # run() gives the reason when GitHub can't be reached
    return run(key)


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
    if len(argv) >= 3 and argv[1] == "install" and argv[2] in PACKAGES:
        return install(argv[2])
    print("usage: pillbase-pkgs.py check | start <engine|steam|quickshell> | run <engine|steam|quickshell>"
          " | install <engine|steam>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
