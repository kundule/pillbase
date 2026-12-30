#!/usr/bin/env python3
"""
What the installer says and skips when packages fail. Every command is a stand-in and HOME is a
throwaway folder, so nothing gets installed. Run: python3 installer/test_failures.py
"""
import contextlib
import io
import os
import sys
import tempfile
from pathlib import Path

HOME = tempfile.TemporaryDirectory()
Path(HOME.name, "hypr", "scripts").mkdir(parents=True)
Path(HOME.name, "hypr", "scripts", "migrate-names.sh").touch()
os.environ.update(HOME=HOME.name, XDG_CONFIG_HOME=HOME.name + "/.config", XDG_STATE_HOME=HOME.name + "/state",
                  XDG_DATA_HOME=HOME.name + "/data", XDG_CACHE_HOME=HOME.name + "/.cache", XDG_RUNTIME_DIR=HOME.name)
sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import distro  # noqa: E402  (these read the folders above)
import pillbase_install as pi  # noqa: E402


def install(family, bad=(), helper="yay", skipped_quietly=(), deploy_fails=False, init="systemd"):
    """One --quickstart run where every command naming something in bad fails. Returns (commands, report)."""
    ran, report = [], {}

    def command(cmd, dry=False, env=None):
        words = cmd if isinstance(cmd, list) else cmd.split()
        ran.append(" ".join(words))
        failed = [b for b in bad if any(b == w or b + ".git" in w or w.endswith("/" + b) for w in words)]
        return not failed, "exit 1" if failed else ""

    def deploy(**kw):
        if deploy_fails:
            raise OSError("disk full")
        return []

    def closing(title, tally, steps, attention, notes=None):
        report.update(title=title, tally=tally, steps=steps, attention=dict(attention), notes=notes or [])

    info = {"family": family, "root_cmd": "sudo", "pretty": family, "compositor": "x", "pm": "x",
            "aur_helper": helper, "existing": {}, "bootloader": "other", "init": init, "immutable": False}
    real_build = pi._build_plan
    pi.detect = lambda: info
    pi._run = pi._shell = pi._limited = command
    pi.sudo_keepalive = lambda: None
    pi._active = lambda unit: False
    pi.pkg.is_installed = lambda name, fam: False
    pi.pkg.rpm_provided = lambda name: name not in skipped_quietly
    pi.pkg.aur_helper = lambda: helper
    pi.fallbacks.present = lambda fid, p: False
    pi.deploy.deploy, pi.deploy.neutralize = deploy, lambda **kw: []
    pi._seed_update_baseline = lambda *a: (True, "")
    pi.bridge_wallpaper_binary = lambda dry: (True, "", False)
    pi.extras.default_keys = lambda *a: set()
    pi.tui.closing = closing
    pi._update_engine = lambda: type("E", (), {
        "manifest_path": staticmethod(lambda: Path(HOME.name, "none"))})
    pi.link_settings_entry = lambda dry: (True, "")
    pi._build_plan = lambda *a: report.setdefault("plan", real_build(*a))
    sys.argv = ["pillbase_install.py", "--quickstart", "--no-extras", "--source", HOME.name]
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            assert pi.main() == 0
    finally:
        pi._build_plan = real_build
    return ran, report


def count(report, word):
    """The number in front of word in the tally, 0 when it is not there."""
    return next((int(p.split()[0]) for p in (report["tally"] or "").split(" · ") if p.endswith(word)), 0)


# all well: the title and the count are what they always were
for fam in distro.FAMILIES:
    ran, r = install(fam)
    assert r["title"] == "Pillbase is in" and count(r, "missing") == 0, (fam, r)
    assert count(r, "new") == len(r["plan"]["native"]) + len(r["plan"]["aur"]), fam
    assert count(r, "built") == len(r["plan"]["fallbacks"]), fam
    assert any("NetworkManager.service" in c for c in ran)

# required packages fail: the title says so, the count is what landed, and it can be run again
ran, r = install("debian", bad=("hyprland", "network-manager", "bluez", "dotool"))
planned = len(r["plan"]["native"])
assert r["title"] == "Pillbase is not complete, 4 required parts missing", r["title"]
assert count(r, "new") == planned - 3 and count(r, "built") == len(r["plan"]["fallbacks"]) - 1, r["tally"]
assert count(r, "missing") == 4
assert r["steps"][0][0] == "run this again" and "safe" in r["steps"][0][1]
assert r["attention"]["Run this again"].endswith("install.sh --reinstall")
assert r["attention"]["Still missing"] == "bluez, dotool, hyprland, networkmanager"
# and what only makes sense with those packages is left out, with a note
assert not any("NetworkManager.service" in c or "bluetooth.service" in c for c in ran)
assert not any("99-uinput" in c for c in ran)
assert sum("service was not enabled" in n for n in r["notes"]) == 2
ran, r = install("gentoo", bad=("net-misc/networkmanager",), init="openrc")
assert not any("s=NetworkManager" in c for c in ran) and any("s=bluetooth" in c for c in ran)

# an optional one is counted, but doesn't make the install incomplete
ran, r = install("debian", bad=("ripgrep",))
assert r["title"] == "Pillbase is in" and count(r, "missing") == 1, r
assert count(r, "new") == len(r["plan"]["native"]) - 1

# dnf --skip-broken leaves a package out and still succeeds: it is tried alone, then reported
ran, r = install("fedora", skipped_quietly=("quickshell",))
assert "sudo dnf install -y quickshell" in ran and r["title"] == "Pillbase is in"

# no AUR helper could be set up: nothing is tried with one
ran, r = install("arch", bad=("yay-bin",), helper=None)
assert not any(c.startswith("yay ") for c in ran) and "Bootstrap yay" in r["attention"], ran
assert r["title"].startswith("Pillbase is not complete") and count(r, "new") == len(r["plan"]["native"])
assert any("AUR packages skipped" in n for n in r["notes"])
assert not any("99-uinput" in c for c in ran), "dotool comes from the AUR here"

# the configs didn't go in
ran, r = install("debian", deploy_fails=True)
assert r["title"] == "Pillbase is not complete, 1 required part missing"
assert r["attention"]["Still missing"] == "the configs"

print("test_failures.py: all checks passed")
