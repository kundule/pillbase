"""
The parts Pillbase adds on top of upstream Ricelin, run by pillbase_install.py:

- engine:   the patched linux-wallpaperengine package, built with makepkg from its own repo
- steam:    the Workshop helper (ricelin-steam), built the same way
- spotify:  Spicetify with the pinned Comfy theme, whose colours wallcolors.py drives live
- settings: your own settings from a private <you>/pillbase-personal repo, if you have one

Every step is fail-soft: it returns (ok, detail) through the caller's runners, and the
installer reports failures at the end instead of stopping.
"""

import getpass
import json
import os
import shlex
import shutil
import socket
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
EXTRAS = REPO_ROOT / "extras"

# Where the package repos live on GitHub, and where they are cloned to build.
PKG_BASE = os.environ.get("PILLBASE_PKG_BASE", "https://github.com/kundule")
DATA = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local" / "share"))
PKG_DIR = DATA / "pillbase-pkgs"

# (key, repo name, pacman package name)
PACKAGES = [
    ("engine", "pillbase-wallpaperengine", "linux-wallpaperengine-ricelin"),
    ("steam", "pillbase-steam", "ricelin-steam"),
]

# (key, label, description, recommended) in wizard order.
OPTIONS = [
    ("engine", "Live wallpaper engine",
     "Builds the patched linux-wallpaperengine for Wallpaper Engine scenes. Takes 10+ minutes", True),
    ("steam", "Steam Workshop helper",
     "Browse and subscribe to Wallpaper Engine items from the Wallpaper page (needs Steam)", True),
    ("spotify", "Spotify theming",
     "Spicetify with the pinned Comfy theme, colours follow the wallpaper live", False),
    ("dictation", "Dictation",
     "Hold Right Alt and talk: offline speech-to-text (about 2 GB of models; processor-only under 8 GB of RAM)", False),
    ("settings", "Restore my settings",
     "From your private pillbase-personal repo, never over existing files (skipped if you have none)", False),
]

ARCH_ONLY = {"engine", "steam", "spotify"}


def available(family):
    """The option keys this distro family can run: the package builds are PKGBUILDs."""
    return [k for k, *_ in OPTIONS if family == "arch" or k not in ARCH_ONLY]


def default_keys(family, full, lite=False):
    """
    Quickstart picks: everything recommended, plus Spotify theming on a Full install. Lite
    picks none of the builds or downloads, only your own settings when you have them.
    """
    keys = set() if lite else {k for k, _, _, rec in OPTIONS if rec}
    if full:
        keys.add("spotify")
    if personal_url():
        keys.add("settings")
    return keys & set(available(family))


def summary_lines(keys):
    labels = {k: label for k, label, _, _ in OPTIONS}
    out = []
    for k in ("engine", "steam"):
        if k in keys:
            out.append(f"Build and install the {labels[k].lower()} (makepkg).")
    if "spotify" in keys:
        out.append("Set up Spotify theming with Spicetify.")
    if "dictation" in keys:
        out.append("Set up offline dictation (downloads about 2 GB of speech models).")
    if "settings" in keys:
        out.append("Restore your saved shell settings where none exist yet.")
    return out


def build_jobs():
    """
    Parallel compile jobs for a package build: one per CPU thread, but no more than one per
    1.5 GB of RAM. The engine's C++ files take about that much each, and on a 16-thread laptop
    with 5.5 GB a -j16 build runs out of memory and the OOM killer takes the terminal with it.
    """
    kb = ram_kb()
    by_ram = max(1, kb // (1536 * 1024)) if kb else 2
    return max(1, min(os.cpu_count() or 1, by_ram))


def package_script(repo, pkgname):
    """
    Clone or update the package repo, then build and install it unless pacman already has
    that exact version. makepkg -s pulls the build dependencies and -i installs, both
    through sudo, so this runs as the user.
    """
    d = PKG_DIR / repo
    url = f"{PKG_BASE}/{repo}.git"
    q = shlex.quote
    return "\n".join([
        "set -e",
        f"mkdir -p {q(str(PKG_DIR))}",
        f"if [ -d {q(str(d))}/.git ]; then git -C {q(str(d))} pull --ff-only || true; "
        f"else git clone {q(url)} {q(str(d))}; fi",
        f"cd {q(str(d))}",
        "want=$(makepkg --printsrcinfo | awk -F' = ' '"
        "/^\\tpkgver = /{v=$2} /^\\tpkgrel = /{r=$2} END{print v\"-\"r}')",
        f"have=$(pacman -Q {q(pkgname)} 2>/dev/null | awk '{{print $2}}')",
        f"if [ -n \"$want\" ] && [ \"$want\" = \"$have\" ]; then "
        f"echo '  {pkgname} '\"$have\"' is already installed'; exit 0; fi",
        f"export MAKEFLAGS=-j{build_jobs()} CMAKE_BUILD_PARALLEL_LEVEL={build_jobs()}",
        "makepkg -si --noconfirm --needed",
    ])


def ram_kb():
    """This machine's memory, 0 when it can't be read."""
    try:
        with open("/proc/meminfo") as f:
            return next(int(l.split()[1]) for l in f if l.startswith("MemTotal:"))
    except (OSError, StopIteration, ValueError):
        return 0


def low_spec():
    """Under 8 GB of usable memory, which includes PCs sold with 8 GB: too little for the AI models beside everything else."""
    return 0 < ram_kb() < 8 * 1024 * 1024


def dictation_setup(config_root, shell, record, notes, dry):
    """
    Fetch the dictation models and build Whisper (no root): the deployed setup.sh, processor-only on a
    machine under 8 GB of RAM, where Whisper large would not fit beside everything else.
    """
    script = Path(config_root) / "hypr" / "scripts" / "dictate" / "setup.sh"
    cpu_only = low_spec()
    ok, detail = shell(f"sh {shlex.quote(str(script))}" + (" --cpu-only" if cpu_only else ""))
    record(ok, detail, "Set up dictation", f"Run sh {script} yourself, or Settings > Dictation > Set up.")
    if ok and not dry:
        notes.append("Dictation is set up" + (" (Parakeet on the processor, for this machine's RAM)" if cpu_only else "")
                     + ": turn it on in Settings > Dictation, then hold Right Alt and talk.")


def install_packages(keys, shell, record):
    for key, repo, pkgname in PACKAGES:
        if key not in keys:
            continue
        ok, detail = shell(package_script(repo, pkgname))
        record(ok, detail, f"Build {pkgname}",
               f"cd {PKG_DIR / repo} && makepkg -si (clone {PKG_BASE}/{repo} first if it is missing).")


_personal_cache = []


def personal_url():
    """
    The private settings repo: $PILLBASE_PERSONAL, else <your GitHub user>/pillbase-personal when gh is
    signed in and the repo answers. "" when there is none, so other people's installs skip it quietly.
    """
    if _personal_cache:
        return _personal_cache[0]
    url = os.environ.get("PILLBASE_PERSONAL", "")
    if not url and shutil.which("gh"):
        try:
            user = subprocess.run(["gh", "api", "user", "--jq", ".login"], capture_output=True,
                                  text=True, timeout=10).stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            user = ""
        if user:
            url = f"https://github.com/{user}/pillbase-personal.git"
    if url:
        try:
            env = dict(os.environ, GIT_TERMINAL_PROMPT="0")
            ok = subprocess.run(["git", "ls-remote", "-q", url], capture_output=True, env=env,
                                timeout=20).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            ok = False
        url = url if ok else ""
    _personal_cache.append(url)
    return url


def _host():
    try:
        return Path("/etc/hostname").read_text().strip() or socket.gethostname()
    except OSError:
        return socket.gethostname()


def _copy_missing(src, dest_root, dry, copied, skip=None):
    """Copy every file under src into dest_root at the same relative path, skipping existing ones."""
    if not src.is_dir():
        return
    for f in sorted(src.rglob("*")):
        if not f.is_file() or f.relative_to(src).parts[0] == skip:
            continue
        dest = Path(dest_root) / f.relative_to(src)
        if dest.exists():
            continue
        if dry:
            print(f"  would restore: {dest}")
        else:
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(f, dest)
        copied.append(str(dest))


def restore_personal(config_root, shell, dry):
    """
    Clone or update the personal repo into ~/.local/share/pillbase-personal, then copy in what is
    missing: state/ -> ~/.local/state, common/config -> ~/.config, hosts/<this host>/config -> ~/.config.
    Returns (ok, detail, copied paths).
    """
    url = personal_url()
    if not url:
        return True, "no pillbase-personal repo found", []
    d = DATA / "pillbase-personal"
    q = shlex.quote
    ok, detail = shell(f"if [ -d {q(str(d))}/.git ]; then git -C {q(str(d))} pull -q --ff-only || true; "
                       f"else git clone -q {q(url)} {q(str(d))}; fi")
    if not ok:
        return ok, detail, []
    copied = []
    state = Path(os.environ.get("XDG_STATE_HOME") or (Path.home() / ".local" / "state"))
    try:
        _copy_missing(d / "state", state, dry, copied, skip="ricelin")
        # a personal repo last saved before the rename
        _copy_missing(d / "state" / "ricelin", state / "pillbase", dry, copied)
        _copy_missing(d / "common" / "config", config_root, dry, copied)
        _copy_missing(d / "hosts" / _host() / "config", config_root, dry, copied)
    except OSError as exc:
        return False, str(exc), copied
    return True, "", copied


def spotify_theming(config_root, run, shell, root, record, notes, dry):
    """
    Put the pinned Comfy theme and the visualizer app in ~/.config/spicetify, write its config
    and Spotify's launch flags (the debug port wallcolors.py talks to), let the user write to
    /opt/spotify, install a pacman hook that re-applies after Spotify updates, then apply.
    Spotify writes its prefs file on first start, and Spicetify needs it, so a never-started
    Spotify gets a note instead of the apply.
    """
    if not shutil.which("spicetify") and not dry:
        record(False, "spicetify is not installed", "Spotify theming",
               "Install spicetify-cli and spotify (AUR), then re-run with --reinstall.")
        return
    home = str(Path.home())
    user = getpass.getuser()
    spice = Path(config_root) / "spicetify"
    try:
        if dry:
            print(f"  would copy the Comfy theme and visualizer into {spice}")
        else:
            for sub in ("Themes", "CustomApps"):
                shutil.copytree(EXTRAS / "spicetify" / sub, spice / sub, dirs_exist_ok=True)
            cfg = spice / "config-xpui.ini"
            if not cfg.exists():
                text = (EXTRAS / "spicetify" / "config-xpui.ini.template").read_text()
                cfg.write_text(text.replace("@HOME@", home))
            flags = Path(config_root) / "spotify-flags.conf"
            if not flags.exists():
                shutil.copy2(EXTRAS / "spotify-flags.conf", flags)
    except OSError as exc:
        record(False, str(exc), "Spotify theming", "Copy extras/spicetify into ~/.config/spicetify by hand.")
        return

    hook = (EXTRAS / "spicetify.hook.template").read_text().replace("@USER@", user)
    ok, detail = shell(
        f"{root} install -d /etc/pacman.d/hooks && printf '%s' {shlex.quote(hook)} "
        f"| {root} tee /etc/pacman.d/hooks/spicetify.hook >/dev/null")
    record(ok, detail, "Spicetify pacman hook",
           "Copy extras/spicetify.hook.template to /etc/pacman.d/hooks/spicetify.hook with your user name.")
    if os.path.isdir("/opt/spotify") or dry:
        ok, detail = shell(f"{root} chmod a+wr /opt/spotify && {root} chmod -R a+wr /opt/spotify/Apps")
        record(ok, detail, "Let Spicetify patch Spotify",
               "Run: sudo chmod a+wr /opt/spotify && sudo chmod -R a+wr /opt/spotify/Apps")
    if Path(home, ".config", "spotify", "prefs").is_file() or dry:
        ok, detail = run(["spicetify", "backup", "apply"])
        record(ok, detail, "Apply Spicetify", "Run: spicetify backup apply")
    else:
        notes.append("Spotify has not been started yet: open it once, close it, then run "
                     "spicetify backup apply to theme it.")
