#!/usr/bin/env python3
"""
Update guard: finds what a system update broke before it bites. Quickshell only runs safely on the Qt
it was built for, and packages built on this computer stop starting when a library they link to moves on;
neither shows until the program is next started, often at the next login.

  update-guard.py check        JSON: the problems found now, also saved to update-guard.json
  update-guard.py after        the same once pacman is done, with a notification for anything new
  update-guard.py fix <key>    run the rebuild for a problem, then say how it went
  update-guard.py rescue       the pill can't stay up: say why through Hyprland, which draws without it

Looks at: Quickshell's Qt version, missing libraries in Quickshell, Hyprland, the wallpaper engine, the
Workshop helper and AUR programs, and the config as the installed Hyprland reads it. Arch only; without
pacman it finds nothing. Rebuilds are pillbase-pkgs.py jobs.
"""

import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("pillbase_pkgs", HERE / "pillbase-pkgs.py")
pkgs = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(pkgs)

STATE = pkgs.STATE_DIR / "update-guard.json"
PACMAN_LOCK = Path("/var/lib/pacman/db.lck")
OWN = {
    "engine": "/opt/linux-wallpaperengine/linux-wallpaperengine",
    "steam": "/usr/lib/ricelin-steam/ricelin-steam",
}


def out(*argv, timeout=30):
    """(exit code, stdout + stderr) of a command, in English; 127 when it can't run."""
    try:
        r = subprocess.run(argv, capture_output=True, text=True, errors="replace", check=False,
                           timeout=timeout, stdin=subprocess.DEVNULL, env=dict(os.environ, LC_ALL="C"))
    except (OSError, subprocess.TimeoutExpired):
        return 127, ""
    return r.returncode, r.stdout + r.stderr


def parse_missing(text):
    """Library names ldd couldn't resolve, a too-old library (version `X' not found) included."""
    found = []
    for line in text.splitlines():
        m = re.match(r"\s*(\S+) => not found", line) or re.search(r"([^/\s]+): version `[^']+' not found", line)
        if m and m.group(1) not in found:
            found.append(m.group(1))
    return found


def missing_libs(path):
    return parse_missing(out("ldd", str(path))[1]) if Path(path).exists() else []


def parse_qt(text):
    """(running Qt, Qt it was built for) from `quickshell --version --verbose`, or None."""
    m = re.search(r"^Qt: (\S+) \(built against ([^)\s]+)\)", text, re.M)
    return m.groups() if m else None


def is_elf(path):
    try:
        with open(path, "rb") as f:
            return f.read(4) == b"\x7fELF"
    except OSError:
        return False


def problem(pid, title, detail, fix=""):
    return {"id": pid, "title": title, "detail": detail, "fix": fix}


def check_quickshell():
    exe = shutil.which("quickshell")
    if not exe:
        return []
    libs = missing_libs(exe)
    if libs:
        return [problem("quickshell", "Quickshell needs a rebuild",
                        f"It can't find {', '.join(libs)}, so the pill and lock screen won't start next time", "quickshell")]
    qt = parse_qt(out(exe, "--version", "--verbose")[1])
    if qt and qt[0] != qt[1]:
        return [problem("quickshell", "Quickshell needs a rebuild",
                        f"It was built for Qt {qt[1]} but Qt {qt[0]} is installed, which can crash the pill", "quickshell")]
    return []


def check_hyprland():
    exe = shutil.which("Hyprland")
    if not exe:
        return []
    libs = missing_libs(exe)
    if libs:
        return [problem("hyprland", "Hyprland won't start next time",
                        f"It can't find {', '.join(libs)}. Finish a full system update before you log out")]
    code, text = out(exe, "--verify-config")
    # any other exit code is the check itself failing, not a verdict on the config
    if code != 1 or "Config parsing result" not in text:
        return []
    lines = [l.strip() for l in text.split("Config parsing result:", 1)[1].splitlines() if l.strip()]
    return [problem("config", "Hyprland doesn't accept your config", lines[0][:200] if lines else "It reported an error")]


def check_own():
    found = []
    for key, exe in OWN.items():
        libs = missing_libs(exe)
        if libs:
            found.append(problem(key, pkgs.PACKAGES[key]["label"] + " needs a rebuild",
                                 "It can't find " + ", ".join(libs), key))
    return found


def check_foreign():
    """Programs from the AUR: nothing here knows how to rebuild them, so they are only named."""
    own = {p["pkg"] for p in pkgs.JOBS.values()}
    names = [n for n in out("pacman", "-Qmq")[1].split() if n not in own]
    if not names:
        return []
    broken = {}
    for line in out("pacman", "-Ql", *names)[1].splitlines():
        pkg, _, path = line.partition(" ")
        if re.fullmatch(r"/usr/bin/[^/]+", path) and is_elf(path):
            for lib in missing_libs(path):
                broken.setdefault(pkg, [])
                if lib not in broken[pkg]:
                    broken[pkg].append(lib)
    return [problem("aur:" + pkg, f"{pkg} needs a rebuild",
                    f"It can't find {', '.join(libs)}. Rebuild it with your AUR helper") for pkg, libs in broken.items()]


def load():
    try:
        return json.loads(STATE.read_text())
    except (OSError, ValueError):
        return {}


def save(data):
    STATE.parent.mkdir(parents=True, exist_ok=True)
    tmp = STATE.with_suffix(f".{os.getpid()}.tmp")
    tmp.write_text(json.dumps(data))
    tmp.replace(STATE)


def check():
    """Runs every check and saves the result, keeping which problems were already announced."""
    found = []
    if shutil.which("pacman"):
        found = check_quickshell() + check_hyprland() + check_own() + check_foreign()
    live = {p["id"] + "|" + p["detail"] for p in found}
    data = {"problems": found, "at": time.time(),
            # a problem that went away is forgotten, so it is announced again if it comes back
            "told": [t for t in load().get("told", []) if t in live]}
    save(data)
    return data


def wait_for_pacman(limit=1800):
    end = time.time() + limit
    while PACMAN_LOCK.exists() and time.time() < end:
        time.sleep(1)


def notify(title, body, *args):
    """notify-send, returning the clicked action's name."""
    return out("notify-send", "-a", "Pillbase", *args, title, body, timeout=3600)[1].strip()


def after():
    wait_for_pacman()
    data = check()
    fresh = [p for p in data["problems"] if p["id"] + "|" + p["detail"] not in data["told"]]
    if not fresh:
        return
    data["told"] += [p["id"] + "|" + p["detail"] for p in fresh]
    save(data)
    first = next((p for p in fresh if p["fix"]), fresh[0])
    more = f"\n(+{len(fresh) - 1} more in Settings > Updates)" if len(fresh) > 1 else ""
    acts = ["-A", "fix=Rebuild now"] if first["fix"] else []
    if notify(first["title"], first["detail"] + more, "-u", "critical", "-i", "dialog-warning", *acts) == "fix":
        fix(first["fix"])


def wait_for_pill(limit=20):
    end = time.time() + limit
    while time.time() < end:
        if out("qs", "-c", "pill", "ipc", "show", timeout=5)[0] == 0:
            time.sleep(1)
            return
        time.sleep(0.5)


def fix(key):
    """Exit code 0 when the rebuild installed and the problem is gone."""
    label = pkgs.JOBS[key]["label"]
    r = pkgs.start(key)
    if not r["ok"]:
        notify(f"Couldn't rebuild {label}", r["error"])
        return 1
    while pkgs.running():
        time.sleep(1)
    st = pkgs.read_status()
    still = any(p["fix"] == key for p in check()["problems"])
    if key == "quickshell":
        wait_for_pill()
    if st.get("phase") == "done" and not still:
        notify(f"{label} rebuilt", "It matches your system again")
        return 0
    why = "It was rebuilt, but the problem is still there" if st.get("phase") == "done" \
        else st.get("error") or "The rebuild stopped early"
    notify(f"Couldn't fix {label}", why, "-u", "critical", "-i", "dialog-error")
    return 1


def rescue():
    found = [p for p in check()["problems"] if p["id"] == "quickshell"]
    why = found[0]["title"] if found else "The pill keeps closing right after it starts"
    how = "pillbase doctor" if found else "pillbase log pill"
    out("hyprctl", "notify", "3", "60000", "0", f"{why}. Open a terminal and run: {how}")


def main(argv):
    cmd = argv[1] if len(argv) > 1 else ""
    if cmd == "check":
        print(json.dumps(check()))
        return 0
    if cmd == "after":
        after()
        return 0
    if cmd == "fix" and len(argv) > 2 and argv[2] in pkgs.JOBS:
        return fix(argv[2])
    if cmd == "rescue":
        rescue()
        return 0
    print("usage: update-guard.py check | after | fix <engine|steam|quickshell> | rescue", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
