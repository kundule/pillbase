#!/usr/bin/env python3
"""
Pillbase config deploy layer.

Copies the rice into ~/.config, drops an ownership marker so uninstall knows
what is safe to pull, makes the deployed copies portable (neutralize), and
restores the pristine backup on the way out. Every function returns a plan of
actions and only touches the filesystem when apply=True, so a dry run is just
the plan with nothing moved.

install.sh is just the bootstrap that fetches the repo and hands off; this
module owns the real deploy, neutralize, backup and uninstall logic, cleaner and
dry-run friendly.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

MARKER = ".pillbase-managed"
OLD_MARKER = ".ricelin-managed"  # installs from before the rename

# Repo root is the parent of this installer/ dir; the deployable configs sit
# under configs/ next to it.
REPO_ROOT = Path(__file__).resolve().parent.parent
CONFIGS = REPO_ROOT / "configs"
CONFIG_ROOT = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))

# The deploy set: (name, source under configs/, dest under ~/.config). The first
# five land as whole dirs; kdeglobals and the session target are single files
# that sit at a different path than their source in the clone. The uwsm drop-in
# dir keeps a uwsm session alive when one app is killed for running out of memory.
DEPLOY_SET = [
    ("hypr",       "hypr",                                  "hypr"),
    ("quickshell", "quickshell",                            "quickshell"),
    ("ghostty",    "ghostty",                               "ghostty"),
    ("fish",       "fish",                                  "fish"),
    ("fastfetch",  "fastfetch",                             "fastfetch"),
    ("kdeglobals", "kde/kdeglobals",                        "kdeglobals"),
    ("session",    "systemd/user/hyprland-session.target",  "systemd/user/hyprland-session.target"),
    ("uwsm-oom",   "systemd/user/wayland-wm@.service.d",    "systemd/user/wayland-wm@.service.d"),
]

# Personal bootloader entries that never deploy. A generic grub-theme installer
# comes later; these three are tied to Erik's disks and machine, so the deploy
# set leaves them out on purpose.
GRUB_EXCLUDED = ["grub/install-torii.sh", "grub/probe-sda4.sh", "grub/10_pillbase"]

COPY_IGNORE = ("test_*.py", "__pycache__", "*.pyc", "hypridle.conf")

# User-owned config files a re-run must never reset: the same protected set the
# update engine three-way merges (hand-mirrored from pillbase-update.py, which
# ships standalone and cannot be imported from here). On a managed re-deploy
# these are carried across the replace instead of reverting to the repo copy,
# so a curl|sh re-run stops undoing Settings (idle timeouts, keybinds, layout).
PRESERVED = [
    "hypr/modules/decoration.lua",
    "hypr/modules/binds.lua",
    "hypr/modules/monitors.lua",
    "hypr/modules/input.lua",
    "hypr/modules/env.lua",
    "hypr/modules/autostart.lua",
    "hypr/modules/animations.lua",
    "hypr/modules/stash-apps.lua",
    "hypr/modules/spaces.lua",
    "hypr/hypridle.conf",
    "hypr/xdph.conf",
    "fish/config.fish",
]

# The shipped monitors-default.lua: one auto monitor. A machine's own layout is its untracked monitors.lua.
MON_AUTO = """hl.monitor({
    output   = "",
    mode     = "preferred",
    position = "auto",
    scale    = 1,
})
"""

# The portable env, written fresh so a stale nvidia block never rides along.
ENV_BASE = """hl.env("XCURSOR_THEME",   "Bibata-Modern-Ice")
hl.env("XCURSOR_SIZE",    "24")
hl.env("HYPRCURSOR_SIZE", "24")

hl.env("ELECTRON_OZONE_PLATFORM_HINT", "auto")

hl.env("QT_QPA_PLATFORMTHEME", "kde")
"""

# Appended only when an nvidia GPU is on the bus.
ENV_NVIDIA = """
hl.env("LIBVA_DRIVER_NAME",         "nvidia")
hl.env("__GLX_VENDOR_LIBRARY_NAME", "nvidia")
hl.env("__GL_GSYNC_ALLOWED",        "0")
hl.env("__GL_VRR_ALLOWED",          "0")
"""

# Warm fallback palette for the first fastfetch render, before any wallpaper is
# picked. Matches the baked warm ghostty default. The live wallcolors.py
# overwrites config.jsonc from the wallpaper palette on every change after.
WARM_DEFAULT = {
    "primary": "#e0563b",
    "dim": "#7a6453",
    "on_primary_container": "#f0b85e",
    "surface_container": "#2e231b",
    "surface_container_high": "#3a2c22",
    "subtle": "#b89a86",
    "outline": "#594636",
    "bright": "#fff6f0",
}


def _marker_for(dest, is_dir=None, name=MARKER):
    """
    Where the ownership marker lives for a dest. A directory carries it inside,
    a single file gets a sibling named after it (a file cannot hold a marker).
    Pass is_dir for a dest that does not exist yet, else it is read off the path.
    """
    dest = Path(dest)
    if is_dir is None:
        is_dir = dest.is_dir() and not dest.is_symlink()
    return (dest / name) if is_dir else dest.with_name(dest.name + name)


def _is_managed(dest, is_dir=None):
    """True when we deployed this dest, spotted by the marker file."""
    return any(_marker_for(dest, is_dir, name).is_file() for name in (MARKER, OLD_MARKER))


def _mark(dest, is_dir, bak):
    """Put our marker on a dest and note in it which backup holds what was there before ("" for nothing)."""
    marker, old = _marker_for(dest, is_dir), _marker_for(dest, is_dir, OLD_MARKER)
    if marker.is_file():
        return
    if old.is_file():  # placed before the rename: what it replaced isn't known
        marker.touch()
    else:
        marker.write_text(f"backup={Path(bak).name if bak else ''}\n")


def _original(dest, is_dir):
    """
    The backup of what was at dest before Pillbase, or None. The marker names it. Markers from older installs are
    empty; there the highest-numbered .bak is it, since a deploy always parks the config it replaces in the next free one.
    """
    dest = Path(dest)
    try:
        noted = re.match(r"backup=(.*)", _marker_for(dest, is_dir).read_text())
    except OSError:
        noted = None
    if noted:
        bak = dest.with_name(noted[1]) if noted[1] else None
        return bak if bak and (bak.exists() or bak.is_symlink()) else None
    found = []
    for p in dest.parent.glob(dest.name + ".bak*"):
        m = re.fullmatch(re.escape(dest.name) + r"\.bak(?:\.(\d+))?", p.name)
        if m:
            found.append((int(m[1] or 0), p))
    return max(found)[1] if found else None


def _copy(src, dest, skip=()):
    """
    Copy a file or whole tree from the clone into place, keeping modes. Dev cruft
    (the git-tracked test_*.py harnesses and any compiled __pycache__/*.pyc) is
    left behind so it never lands in ~/.config. The live hypridle.conf is skipped
    too: it is untracked (Settings owns it) and only exists in a dev work-tree,
    so deploying from one must behave like deploying from a clean clone, where
    neutralize seeds it from the example. Paths in skip are left as they are,
    and an existing dest tree is overlaid, never wiped.
    """
    src, dest = Path(src), Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    if src.is_dir():
        cruft = shutil.ignore_patterns(*COPY_IGNORE)

        def ignore(d, names):
            rel = Path(d).relative_to(src)
            return set(cruft(d, names)) | {n for n in names if dest / rel / n in skip}

        shutil.copytree(src, dest, ignore=ignore, dirs_exist_ok=True)
    else:
        shutil.copy2(src, dest)


def _save_edits(src, dest, saved, skip=()):
    """
    Copy every live file an overlay of src is about to change to the same path under
    saved, so an edit to a file outside PRESERVED can be got back. Returns how many.
    """
    src, dest, saved = Path(src), Path(dest), Path(saved)
    count = 0
    for f in (sorted(src.rglob("*")) if src.is_dir() else [src]):
        rel = f.relative_to(src)
        live = dest / rel
        if live in skip or any(Path(part).match(pat) for part in rel.parts for pat in COPY_IGNORE):
            continue
        if f.is_file() and live.is_file() and live.read_bytes() != f.read_bytes():
            (saved / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(live, saved / rel)
            count += 1
    return count


def _prune_empty(start, stop):
    """
    Walk up from a removed item's parent dropping any dir deploy created and
    left empty (e.g. systemd/user after the session target goes). Stops at stop
    (the config root, never removed) and at the first dir that still holds
    something. Best-effort: a non-empty dir ends the walk.
    """
    start, stop = Path(start), Path(stop)
    d = start
    while d != stop and stop in d.parents:
        try:
            d.rmdir()
        except OSError:
            break
        d = d.parent


def _has_nvidia(sys_root="/sys"):
    """True when the boot display GPU is nvidia, so a hybrid laptop on its iGPU keeps the dGPU asleep."""
    for dev in Path(sys_root, "bus", "pci", "devices").glob("*"):
        try:
            if ((dev / "boot_vga").read_text().strip() == "1"
                    and (dev / "vendor").read_text().strip() == "0x10de"):
                return True
        except OSError:
            continue
    return False


def _system_layout():
    """The system's X11 keyboard layout from localectl, or "us" when it reports none."""
    try:
        out = subprocess.run(["localectl", "status"], capture_output=True,
                             text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return "us"
    m = re.search(r"X11 Layout:\s*([a-z,]+)\s*$", out, re.M)
    return m[1] if m else "us"


def detect_existing(config_root=CONFIG_ROOT):
    """
    Look at each deploy-set item in ~/.config and report whether it is there
    and, if so, whether Pillbase put it there (carries our marker) or it is a
    foreign config we would back up before replacing. Returns a dict keyed by
    item name with the path, exists, managed and a plain status word.
    """
    config_root = Path(config_root)
    found = {}
    for name, _src_rel, dest_rel in DEPLOY_SET:
        dest = config_root / dest_rel
        is_dir = dest.is_dir() and not dest.is_symlink()
        exists = dest.exists() or dest.is_symlink()
        managed = _is_managed(dest, is_dir) if exists else False
        status = "absent" if not exists else ("managed" if managed else "foreign")
        found[name] = {
            "path": str(dest),
            "exists": exists,
            "managed": managed,
            "status": status,
        }
    return found


def backup(target, apply=True):
    """
    Move a foreign config aside before a deploy takes its place, and return the
    backup path it lands at. The clean <target>.bak is the true first-install
    pristine copy, so it is used only when free; an existing .bak is never
    clobbered, we step to <target>.bak.1, .bak.2 ... for the next free slot, so
    the genuine pristine backup is kept and the current foreign config is still
    saved (never blindly removed). Uninstall later restores from the pristine
    .bak. Returns None only when there is nothing at target to move.
    """
    target = Path(target)
    if not target.exists() and not target.is_symlink():
        return None
    bak = target.with_name(target.name + ".bak")
    n = 1
    while bak.exists() or bak.is_symlink():
        bak = target.with_name(target.name + ".bak.%d" % n)
        n += 1
    if apply:
        shutil.move(str(target), str(bak))
    return str(bak)


def deploy(src=CONFIGS, config_root=CONFIG_ROOT, apply=False):
    """
    Copy every deploy-set item into ~/.config and drop the ownership marker so
    uninstall knows it is ours. A foreign config in the way is always backed up
    before it goes (to .bak, or the next free .bak.N when one is taken), never
    blind-removed; one of our own older copies is overlaid in place, so files
    only the user has and the PRESERVED ones stay. Other files that differ are first
    copied to the update engine's backup folder ("saved" and "saved_to" in the action).
    Returns the action list; nothing moves unless apply is set.
    """
    src = Path(src)
    config_root = Path(config_root)
    data = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local" / "share"))
    saved = data / "pillbase-update-backup" / time.strftime("%Y%m%d-%H%M%S")
    actions = []
    for name, src_rel, dest_rel in DEPLOY_SET:
        src_path = src / src_rel
        dest = config_root / dest_rel
        if not src_path.exists():
            actions.append({"item": name, "action": "skip",
                            "reason": "missing in source", "src": str(src_path)})
            continue
        is_dir = src_path.is_dir()
        exists = dest.exists() or dest.is_symlink()
        managed = _is_managed(dest) if exists else False
        bak = backup(dest, apply=False) if (exists and not managed) else None
        keep = [rel for rel in PRESERVED
                if rel.startswith(dest_rel + "/") and (config_root / rel).is_file()] if managed else []
        actions.append({
            "item": name,
            "action": "replace" if managed else "deploy",
            "src": str(src_path),
            "dest": str(dest),
            "backup": bak,
            "managed": managed,
            "preserved": keep,
        })
        if not apply:
            continue
        moved = None
        if not managed:
            # Foreign config moves aside first, so it is never lost.
            moved = backup(dest, apply=True)
        # Overlay instead of wipe: user files the clone lacks (local.lua, private.lua) survive.
        skip = {config_root / rel for rel in keep}
        if managed:
            actions[-1].update(saved=_save_edits(src_path, dest, saved / dest_rel, skip), saved_to=str(saved))
        _copy(src_path, dest, skip=skip)
        _mark(dest, is_dir, moved)
    return actions


def _strip_fish(text):
    """
    Make config.fish portable: drop the CachyOS source line, keep everything
    else so the torii greeting stays. Returns the cleaned text and a list of what
    was removed.
    """
    out, removed = [], []
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("source /usr/share/cachyos-fish-config"):
            removed.append("cachyos source")
            continue
        out.append(line)
    cleaned = re.sub(r"\n{3,}", "\n\n", "\n".join(out).strip("\n"))
    return (cleaned + "\n" if cleaned else ""), removed


def _seq(hexcol):
    """A #rrggbb hex string as the 'r;g;b' ANSI colour sequence."""
    return "%d;%d;%d" % tuple(int(hexcol[i:i + 2], 16) for i in (1, 3, 5))


def _fastfetch_palette():
    """
    Pick the palette for the fastfetch render: the live wallpaper colours if a
    cache is already there and every value parses as hex, else the warm default
    so a fresh box (or a corrupt colors.json) still renders instead of aborting
    the whole neutralize.
    """
    cache = Path.home() / ".cache" / "pillbase" / "colors.json"
    if cache.is_file():
        try:
            data = json.loads(cache.read_text())
            if all(k in data for k in WARM_DEFAULT):
                for k in WARM_DEFAULT:
                    _seq(data[k])  # prove every hex parses before trusting it
                return data, "cache"
        except (OSError, ValueError, TypeError):
            pass
    return WARM_DEFAULT, "default"


def _render_fastfetch(ff_dir, palette, apply):
    """
    Stamp the palette into config.jsonc so a fresh terminal shows the torii
    splash before any wallpaper is picked. Same placeholder swap the live
    wallcolors.py does on every wallpaper change, so first render and the rest
    line up. Returns the config.jsonc path, or None when the template is missing.
    """
    tmpl = ff_dir / "config.jsonc.in"
    if not tmpl.is_file():
        return None
    repl = {
        "__LANTERN__": str(ff_dir / "lantern.txt"),
        "__KEYS__": _seq(palette["primary"]),
        "__SEP__": _seq(palette["dim"]),
        "__LOGO1__": _seq(palette["primary"]),
        "__LOGO2__": _seq(palette["on_primary_container"]),
        "__LOGO3__": _seq(palette["surface_container"]),
        "__LOGO4__": _seq(palette["surface_container_high"]),
        "__LOGO5__": _seq(palette["subtle"]),
        "__LOGO6__": _seq(palette["outline"]),
        "__LOGO7__": _seq(palette["bright"]),
    }
    if apply:
        out = tmpl.read_text()
        for key, val in repl.items():
            out = out.replace(key, val)
        (ff_dir / "config.jsonc").write_text(out)
    return str(ff_dir / "config.jsonc")


def _pristine(rel, config_root, src):
    """
    True when the live file is still the byte-exact repo copy, i.e. deploy just
    put it there. A preserved user file (Settings edits, own layout) differs and
    must not be neutralized back to a generic default on a re-run.
    """
    live = Path(config_root) / rel
    source = Path(src) / rel
    return live.is_file() and source.is_file() and live.read_bytes() == source.read_bytes()


def neutralize(config_root=CONFIG_ROOT, apply=False, src=CONFIGS):
    """
    Make the deployed configs portable. Operates in place on what deploy() put
    in ~/.config and returns the action list; nothing is written unless apply.
    The env rewrite only touches a file that is still the pristine
    repo copy, so a user file preserved across a re-deploy stays as it is.

      input.lua    -> kb_layout from localectl's X11 layout (us when unset)
      env.lua      -> add the nvidia vars on an nvidia machine (the shipped
                      env.lua and monitors.lua are already generic)
      hypridle     -> rewrite /home/erik in the lock_cmd / on-timeout script paths
                      (the conf does not expand env vars, so a literal home is wrong
                      for any other user and idle-lock never fires)
      fish         -> strip the cachyos source line, keep the torii greeting
      fastfetch    -> render config.jsonc from the palette so the splash shows
      grub         -> never deployed, recorded here for the record
    """
    config_root = Path(config_root)
    actions = []

    # A pristine input.lua takes the system layout, or a non-German user cannot type the lock password.
    inp = config_root / "hypr" / "modules" / "input.lua"
    if _pristine("hypr/modules/input.lua", config_root, src):
        layout = _system_layout()
        actions.append({"step": "keyboard", "path": str(inp), "layout": layout})
        if apply:
            inp.write_text(re.sub(r'(kb_layout\s*=\s*)"[^"]*"', rf'\g<1>"{layout}"',
                                  inp.read_text(), count=1))

    env = config_root / "hypr" / "modules" / "env.lua"
    if _pristine("hypr/modules/env.lua", config_root, src):
        nvidia = _has_nvidia()
        actions.append({"step": "env", "path": str(env), "nvidia": nvidia,
                        "wrote": "base env" + (" + nvidia" if nvidia else ", nvidia dropped")})
        if apply:
            env.write_text(ENV_BASE + (ENV_NVIDIA if nvidia else ""))

    # The live hypridle.conf is untracked (Settings owns it, and tracking it made
    # git pulls revert a user's auto-lock choice), so a fresh deploy seeds it from
    # the shipped example once, then the home rewrite runs on whatever is there.
    idle = config_root / "hypr" / "hypridle.conf"
    idle_example = idle.with_name(idle.name + ".example")
    if not idle.is_file() and idle_example.is_file():
        actions.append({"step": "hypridle-seed", "path": str(idle),
                        "wrote": "from hypridle.conf.example"})
        if apply:
            shutil.copy2(idle_example, idle)
    if idle.is_file():
        home = str(Path.home())
        text = idle.read_text()
        count = text.count("/home/erik")
        actions.append({"step": "hypridle", "path": str(idle),
                        "replaced": count, "home": home})
        if apply and count:
            idle.write_text(text.replace("/home/erik", home))

    # Strip the portability blockers only from a pristine shipped fish. A user's
    # own config.fish (carried across a re-deploy via PRESERVED, or three-way
    # merged by the updater) is never rewritten by this step.
    fish = config_root / "fish" / "config.fish"
    if fish.is_file() and _pristine("fish/config.fish", config_root, src):
        cleaned, removed = _strip_fish(fish.read_text())
        actions.append({"step": "fish", "path": str(fish), "stripped": removed})
        if apply and removed:
            fish.write_text(cleaned)

    ff = config_root / "fastfetch"
    if (ff / "config.jsonc.in").is_file():
        palette, source = _fastfetch_palette()
        out = _render_fastfetch(ff, palette, apply)
        actions.append({"step": "fastfetch", "path": str(ff / "config.jsonc"),
                        "palette": source, "rendered": out is not None})

    actions.append({"step": "grub-excluded", "files": GRUB_EXCLUDED,
                    "note": "personal bootloader entries, never deployed"})
    return actions


def uninstall(config_root=CONFIG_ROOT, apply=False):
    """
    Take every Pillbase-managed item out of ~/.config and put back what was there
    before. The items hold the user's own files and edits too, so they are moved to
    one ~/.config/pillbase-removed-<time> folder, never deleted. A dest without our
    marker is the user's own config, left untouched. Returns the action list;
    nothing moves unless apply is set.
    """
    config_root = Path(config_root)
    kept = config_root / ("pillbase-removed-" + time.strftime("%Y%m%d-%H%M%S"))
    actions = []
    for name, _src_rel, dest_rel in DEPLOY_SET:
        dest = config_root / dest_rel
        exists = dest.exists() or dest.is_symlink()
        if not exists:
            continue
        is_dir = dest.is_dir() and not dest.is_symlink()
        if not _is_managed(dest, is_dir):
            actions.append({"item": name, "action": "skip",
                            "reason": "not Pillbase-managed", "dest": str(dest)})
            continue
        bak = _original(dest, is_dir)
        restore = str(bak) if bak else None
        actions.append({"item": name, "action": "remove",
                        "dest": str(dest), "restored": restore, "kept": str(kept / dest_rel)})
        if apply:
            for marker in (_marker_for(dest, is_dir), _marker_for(dest, is_dir, OLD_MARKER)):
                marker.unlink(missing_ok=True)
            (kept / dest_rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.move(str(dest), str(kept / dest_rel))
            if restore:
                shutil.move(str(bak), str(dest))
            else:
                _prune_empty(dest.parent, config_root)
    return actions


def _selftest():
    """Dry-run every function against a tempdir, never touching the live config."""
    import contextlib
    import io
    import tempfile

    passed = 0

    def check(cond, msg):
        nonlocal passed
        if not cond:
            raise AssertionError(msg)
        passed += 1
        print(f"  ok   {msg}")

    print(":: deploy.py selftest (dry-run, tempdir)\n")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp) / "config"
        root.mkdir()

        # 1. deploy dry-run on an empty root: a plan, no filesystem touched
        plan = deploy(config_root=root, apply=False)
        check(len(plan) == len(DEPLOY_SET), "deploy plan covers the whole set")
        check(all("item" in a and "action" in a for a in plan),
              "every deploy action is well-formed")
        check(all(a["action"] in ("deploy", "replace", "skip") for a in plan),
              "deploy actions use known verbs")
        check(not (root / "hypr").exists() and not (root / "kdeglobals").exists(),
              "deploy dry-run left the filesystem alone")

        # 2. seed a foreign fish config so the backup path gets exercised
        (root / "fish").mkdir()
        (root / "fish" / "config.fish").write_text("# SENTINEL user fish\n")
        plan = deploy(config_root=root, apply=False)
        fish_act = next(a for a in plan if a["item"] == "fish")
        check(fish_act["backup"] == str(root / "fish.bak"),
              "foreign fish is planned for backup -> fish.bak")

        # 3. deploy for real: foreign fish backed up, fresh copies marked ours
        deploy(config_root=root, apply=True)
        check((root / "fish.bak" / "config.fish").read_text().strip().endswith("user fish"),
              "foreign fish moved aside to fish.bak intact")
        seen = detect_existing(root)
        check(all(v["status"] == "managed" for v in seen.values()),
              "detect_existing sees every item as managed after deploy")

        # deploy leaves dev cruft behind: no tracked test harness, no pycache
        scripts = root / "hypr" / "scripts"
        check(not list(scripts.glob("test_*.py"))
              and not (scripts / "__pycache__").exists(),
              "deploy excluded test_*.py and __pycache__")

        # 4. re-deploy is idempotent: managed -> replace, pristine .bak untouched
        plan = deploy(config_root=root, apply=True)
        check(next(a for a in plan if a["item"] == "fish")["action"] == "replace",
              "re-deploy replaces our own copy (no second backup)")
        check((root / "fish.bak" / "config.fish").read_text().strip().endswith("user fish"),
              "pristine fish.bak never clobbered on re-deploy")
        (root / "hypr" / "mine.lua").write_text("-- SENTINEL user-only\n")
        (root / "hypr" / "modules" / "binds.lua").write_text("-- SENTINEL binds\n")
        deploy(config_root=root, apply=True)
        check((root / "hypr" / "mine.lua").is_file(),
              "re-deploy keeps files only the user has")
        check((root / "hypr" / "modules" / "binds.lua").read_text().startswith("-- SENTINEL"),
              "re-deploy leaves PRESERVED files as they are")

        # 5. neutralize dry-run: a plan with the expected steps, nothing written.
        # hypridle.conf is untracked, so on a fresh deploy only the seed step
        # shows; the rewrite step appears once the file exists.
        plan = neutralize(config_root=root, apply=False)
        steps = {a["step"] for a in plan}
        check({"keyboard", "env", "hypridle-seed", "fish", "fastfetch", "grub-excluded"} <= steps,
              "neutralize plan has every step")
        check(not (root / "hypr" / "hypridle.conf").exists(),
              "neutralize dry-run did not seed hypridle.conf")

        # 6. neutralize for real: each config is made portable
        nvidia = _has_nvidia()
        neutralize(config_root=root, apply=True)
        mon = root / "hypr" / "modules" / "monitors-default.lua"
        check(mon.read_text() == MON_AUTO, "monitors-default.lua ships as the single auto monitor")
        check(f'kb_layout          = "{_system_layout()}"' in
              (root / "hypr" / "modules" / "input.lua").read_text(),
              "input.lua takes the system keyboard layout")
        env_txt = (root / "hypr" / "modules" / "env.lua").read_text()
        check(env_txt == ENV_BASE + (ENV_NVIDIA if nvidia else ""),
              f"env.lua matches base{' + nvidia' if nvidia else ' (nvidia dropped)'}")
        gh = (root / "ghostty" / "config").read_text()
        check("?~/.cache/pillbase/ghostty-colors" in gh,
              "ghostty config-file uses the home-relative colors include")
        idletxt = (root / "hypr" / "hypridle.conf").read_text()
        check(str(Path.home()) + "/.config/hypr/scripts/lock.sh" in idletxt,
              "hypridle lock_cmd points at the real home")
        fishtxt = (root / "fish" / "config.fish").read_text()
        check("cachyos-fish-config" not in fishtxt and "torii-greeting" in fishtxt,
              "fish stripped of cachyos, torii greeting kept")
        ffjson = (root / "fastfetch" / "config.jsonc").read_text()
        check("__" not in ffjson and "system" in ffjson,
              "fastfetch config.jsonc rendered, no placeholders left")

        # 7. uninstall: managed items removed, pristine backup restored
        plan = uninstall(config_root=root, apply=False)
        check(len(plan) >= len(DEPLOY_SET) and all(a["action"] in ("remove", "skip") for a in plan),
              "uninstall plan lists the managed removals")
        uninstall(config_root=root, apply=True)
        check((root / "fish" / "config.fish").read_text().strip().endswith("user fish"),
              "uninstall restored the pristine fish from fish.bak")
        check(not (root / "kdeglobals").exists(),
              "uninstall removed a managed item with no backup")
        kept = list(root.glob("pillbase-removed-*"))
        check(len(kept) == 1 and (kept[0] / "hypr" / "mine.lua").read_text().startswith("-- SENTINEL")
              and (kept[0] / "kdeglobals").is_file(),
              "uninstall keeps the user's own files in pillbase-removed-<time>")
        check(not (root / "systemd").exists(),
              "uninstall pruned the empty systemd/user dirs it created")

    # 8. backup() numbering, in isolation: free .bak used, taken one steps to .bak.N
    with tempfile.TemporaryDirectory() as tmp2:
        d = Path(tmp2)
        (d / "y").write_text("fresh")
        bak = backup(d / "y")
        check(bak == str(d / "y.bak") and not (d / "y").exists()
              and (d / "y.bak").read_text() == "fresh",
              "backup moves a fresh target to .bak")
        (d / "x").write_text("foreign")
        (d / "x.bak").write_text("pristine")
        bak = backup(d / "x")
        check(bak == str(d / "x.bak.1") and not (d / "x").exists()
              and (d / "x.bak").read_text() == "pristine"
              and (d / "x.bak.1").read_text() == "foreign",
              "backup keeps the pristine .bak, parks the foreign config in .bak.1")

    # 8b. nvidia probe: only the boot_vga device counts, an idle dGPU does not
    with tempfile.TemporaryDirectory() as tmp5:
        def gpu(slot, vendor, boot):
            dev = Path(tmp5, "bus", "pci", "devices", slot)
            dev.mkdir(parents=True)
            (dev / "vendor").write_text(vendor + "\n")
            (dev / "boot_vga").write_text(boot + "\n")
        check(not _has_nvidia(tmp5), "no pci devices -> no nvidia env")
        gpu("0000:00:02.0", "0x8086", "1")
        gpu("0000:01:00.0", "0x10de", "0")
        check(not _has_nvidia(tmp5), "hybrid laptop booting on the iGPU -> no nvidia env")
        shutil.rmtree(Path(tmp5, "bus"))
        gpu("0000:01:00.0", "0x10de", "1")
        check(_has_nvidia(tmp5), "nvidia boot_vga GPU -> nvidia env")

    # 9. data-loss guard (FIX): a foreign config plus a pre-existing .bak must
    # never be lost. deploy parks the foreign config in the next free .bak.N and
    # leaves the genuine pristine .bak alone.
    with tempfile.TemporaryDirectory() as tmp3:
        root = Path(tmp3) / "config"
        (root / "ghostty").mkdir(parents=True)
        (root / "ghostty" / "config").write_text("# FOREIGN ghostty\n")
        (root / "ghostty.bak").mkdir()
        (root / "ghostty.bak" / "config").write_text("# PRISTINE ghostty\n")
        gh_act = next(a for a in deploy(config_root=root, apply=False)
                      if a["item"] == "ghostty")
        check(gh_act["backup"] == str(root / "ghostty.bak.1"),
              "foreign ghostty with a taken .bak plans backup -> ghostty.bak.1")
        deploy(config_root=root, apply=True)
        check((root / "ghostty.bak.1" / "config").read_text().strip().endswith("FOREIGN ghostty"),
              "foreign ghostty preserved in ghostty.bak.1 (no data loss)")
        check((root / "ghostty.bak" / "config").read_text().strip().endswith("PRISTINE ghostty"),
              "genuine pristine ghostty.bak left untouched")
        check(_is_managed(root / "ghostty"),
              "fresh managed ghostty deployed in place")
        (root / "kdeglobals.bak").write_text("# not from this install\n")
        deploy(config_root=root, apply=True)
        plan = {a["item"]: a for a in uninstall(config_root=root, apply=False)}
        check(plan["ghostty"]["restored"] == str(root / "ghostty.bak.1"),
              "uninstall restores the config that was replaced, not an older .bak")
        check(plan["kdeglobals"]["restored"] is None,
              "a .bak this install didn't make is not restored")
        _marker_for(root / "ghostty").unlink()
        _marker_for(root / "ghostty", name=OLD_MARKER).touch()
        deploy(config_root=root, apply=True)
        uninstall(config_root=root, apply=True)
        check((root / "ghostty" / "config").read_text().strip().endswith("FOREIGN ghostty")
              and (root / "ghostty.bak" / "config").is_file(),
              "an install from before the rename gets the right backup too")

    # 10. re-run guard (FIX #17): a full second install pass (deploy + neutralize)
    # must not reset user-owned config. Settings-written hypridle.conf and a
    # hand-tuned monitors.lua have to survive byte-exact.
    with tempfile.TemporaryDirectory() as tmp4:
        root = Path(tmp4) / "config"
        root.mkdir()
        deploy(config_root=root, apply=True)
        neutralize(config_root=root, apply=True)
        idle_off = "general {\n    lock_cmd = /home/testuser/lock.sh\n}\n"
        mon_user = "hl.monitor({ output = \"HDMI-A-1\", mode = \"preferred\" })\n"
        (root / "hypr" / "hypridle.conf").write_text(idle_off)
        (root / "hypr" / "modules" / "monitors.lua").write_text(mon_user)
        plan = deploy(config_root=root, apply=True)
        hypr_act = next(a for a in plan if a["item"] == "hypr")
        check("hypr/hypridle.conf" in hypr_act["preserved"]
              and "hypr/modules/monitors.lua" in hypr_act["preserved"],
              "re-deploy plans to carry the user files across the replace")
        check((root / "hypr" / "hypridle.conf").read_text() == idle_off,
              "user hypridle.conf survived the re-deploy (lock stays off)")
        neutralize(config_root=root, apply=True)
        check((root / "hypr" / "hypridle.conf").read_text() == idle_off,
              "second neutralize left the user hypridle.conf alone")
        check((root / "hypr" / "modules" / "monitors.lua").read_text() == mon_user,
              "user monitors.lua survived re-deploy + neutralize")
        fish_user = "source /usr/share/cachyos-fish-config\nalias ll 'ls -la'\n"
        (root / "fish" / "config.fish").write_text(fish_user)
        plan3 = deploy(config_root=root, apply=True)
        fish_act = next(a for a in plan3 if a["item"] == "fish")
        check("fish/config.fish" in fish_act["preserved"],
              "re-deploy plans to carry the user fish across the replace")
        neutralize(config_root=root, apply=True)
        check((root / "fish" / "config.fish").read_text() == fish_user,
              "user config.fish survived re-deploy + neutralize, cachyos line kept")
        check((root / "hypr" / "scripts" / "lock.sh").exists(),
              "non-protected code files still refreshed on re-deploy")
        (root / "ghostty" / "config").write_text("font-size = 20\n")
        (root / "kdeglobals").write_text("[General]\nfont=mine\n")
        old_data = os.environ.get("XDG_DATA_HOME")
        os.environ["XDG_DATA_HOME"] = str(Path(tmp4) / "data")
        acts = {a["item"]: a for a in deploy(config_root=root, apply=True)}
        if old_data is None:
            del os.environ["XDG_DATA_HOME"]
        else:
            os.environ["XDG_DATA_HOME"] = old_data
        kept = Path(acts["ghostty"]["saved_to"])
        check((kept / "ghostty" / "config").read_text() == "font-size = 20\n"
              and (kept / "kdeglobals").read_text() == "[General]\nfont=mine\n",
              "re-deploy copies edited files to the backup folder first")
        check(acts["quickshell"]["saved"] == 0 and not (kept / "hypr").exists(),
              "files that aren't edited, or are kept in place, get no copy")

    # 11. the installer around deploy(), with HOME and the state dir in the tempdir
    with tempfile.TemporaryDirectory() as tmp6:
        home = Path(tmp6)
        old_env = dict(os.environ)
        os.environ.update(HOME=tmp6, XDG_STATE_HOME=str(home / "state"), XDG_DATA_HOME=str(home / "data"),
                          XDG_CONFIG_HOME=str(home / ".config"), XDG_CACHE_HOME=str(home / ".cache"),
                          XDG_RUNTIME_DIR=tmp6)
        try:
            import pillbase_install  # only now, it reads the config folder on import
            check(pillbase_install._config_home_problem() == "", "the default ~/.config is accepted")
            os.environ["XDG_CONFIG_HOME"] = str(home / "elsewhere")
            check("elsewhere" in pillbase_install._config_home_problem(), "another XDG_CONFIG_HOME is refused")
            os.environ["XDG_CONFIG_HOME"] = str(home / ".config")

            flags = home / "state" / "pillbase" / "flags.json"
            pillbase_install.seed_app_theme(False)
            check(json.loads(flags.read_text())["appTheme"] is True, "a fresh install turns the app theme on")
            flags.write_text('{"appTheme": false}')
            pillbase_install.seed_app_theme(False)
            check(json.loads(flags.read_text())["appTheme"] is False, "a restored app theme choice stays off")

            # An install stopped halfway: nothing that needs root or the network runs.
            def stop(*args, **kw):
                raise KeyboardInterrupt

            def install():
                with contextlib.redirect_stdout(io.StringIO()):
                    return pi.main()

            pi, argv = pillbase_install, sys.argv
            pi._run = pi._shell = lambda *args, **kw: (True, "")
            pi.sudo_keepalive = lambda: None
            pi.extras.low_spec = lambda: True
            pi.extras.default_keys = lambda *args: {"dictation"}
            manifest_file = home / "state" / "pillbase" / "update.json"
            sys.argv = ["pillbase_install.py", "--quickstart", "--no-deps"]
            flags.unlink()
            manifest_file.write_text('{"syncedSha": "from an install that was removed"}')
            neutralize_step, pi.deploy.neutralize = pi.deploy.neutralize, stop
            check(install() == 130 and not manifest_file.exists() and not flags.exists(),
                  "stopped while deploying: the version isn't recorded")
            check(pi.detect()["existing"]["hypr"]["managed"] and not pi._is_update(pi.detect()),
                  "running it again still counts as the first install")
            pi.deploy.neutralize, pi.extras.dictation_setup = neutralize_step, stop
            check(install() == 130 and json.loads(flags.read_text())["askAi"] is False,
                  "stopped during the big downloads: the first-install choices are in")
            if (REPO_ROOT / ".git").exists():
                check(len(json.loads(manifest_file.read_text())["syncedSha"]) == 40,
                      "stopped during the big downloads: the version is recorded")
            check(pi._is_update(pi.detect()), "from there on a re-install is an update")
            sys.argv = argv

            fork, repo = home / "fork.git", home / "repo"

            def git(*args):
                subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args], check=True, capture_output=True)
            git("init", "-q", "--bare", "-b", "main", str(fork))
            git("clone", "-q", str(fork), str(repo))
            git("-C", str(repo), "commit", "-q", "--allow-empty", "-m", "one")
            git("-C", str(repo), "push", "-q", "origin", "HEAD:main")
            os.environ.pop("PILLBASE_REPO", None)
            check(pillbase_install._update_remote(repo) == "", "a local or ssh origin isn't recorded for the updater")
            os.environ["PILLBASE_REPO"] = str(fork)
            check(pillbase_install._update_remote(repo) == str(fork), "the fork PILLBASE_REPO names is")
            git("-C", str(repo), "remote", "set-url", "origin", "https://example.com/me/pillbase.git")
            check(pillbase_install._update_remote(repo) == "https://example.com/me/pillbase.git", "an https fork is")
            git("-C", str(repo), "commit", "-q", "--allow-empty", "-m", "unpushed")
            check(pillbase_install._update_remote(repo) == "", "an origin without the installed commit isn't")
        finally:
            os.environ.clear()
            os.environ.update(old_env)

    # 12. drift guard: PRESERVED is a hand mirror of the update engine's PROTECTED
    # (the engine ships standalone and can't be imported at runtime). Adding a
    # protected file to one list but not the other silently splits the two update
    # paths, so the selftest holds them byte-equal.
    import importlib.util
    spec = importlib.util.spec_from_file_location(
        "_pillbase_update", REPO_ROOT / "configs" / "hypr" / "scripts" / "pillbase-update.py")
    engine = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(engine)
    check(PRESERVED == engine.PROTECTED,
          "PRESERVED matches the update engine's PROTECTED list")
    check([(s, d) for _, s, d in DEPLOY_SET] == engine.DEPLOY_SET
          and COPY_IGNORE == engine.COPY_IGNORE,
          "DEPLOY_SET and COPY_IGNORE match the update engine's mirror")

    print(f"\n:: all {passed} checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(_selftest())
