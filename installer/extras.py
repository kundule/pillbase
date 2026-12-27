"""
The parts Pillbase adds on top of upstream Ricelin, run by pillbase_install.py:

- engine:   the patched linux-wallpaperengine package, ready-built from its GitHub release, or built here with
            makepkg when that doesn't fit this system. Optional and off unless picked (--engine)
- steam:    the Workshop helper (ricelin-steam), always built here with makepkg, optional too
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
import sys
from pathlib import Path

import pkg

REPO_ROOT = Path(__file__).resolve().parent.parent
EXTRAS = REPO_ROOT / "extras"

sys.path.insert(0, str(REPO_ROOT / "configs" / "hypr" / "scripts"))
import build_limit  # noqa: E402

DATA = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local" / "share"))

# (key, pacman package name); pillbase-pkgs.py knows the rest
PACKAGES = [
    ("engine", "linux-wallpaperengine-ricelin"),
    ("steam", "ricelin-steam"),
]

# (key, label, description, recommended) in wizard order.
OPTIONS = [
    ("engine", "Live wallpaper engine",
     "Shows Wallpaper Engine scenes (needs Wallpaper Engine in Steam). A 120 MB download, or a 10+ minute build "
     "when that doesn't fit your system", False),
    ("steam", "Steam Workshop helper",
     "Browse and subscribe to Wallpaper Engine items from the Wallpaper page (needs Steam and the engine). A short build", False),
    ("spotify", "Spotify theming",
     "Spicetify with the pinned Comfy theme, colours follow the wallpaper live", False),
    ("dictation", "Dictation",
     "Hold Right Alt and talk: offline speech-to-text (about 2 GB of models; processor-only under 8 GB of RAM)", False),
    ("settings", "Restore my settings",
     "From your private pillbase-personal repo, never over existing files (skipped if you have none)", False),
]

ARCH_ONLY = {"engine", "steam", "spotify"}

SPOTIFY_HOOK = "/etc/pacman.d/hooks/spicetify.hook"
# Spicetify writes to /opt/spotify. It goes to one user, never open to all, and root changes nothing through a link
# that was put there (chown -h; the chmod -R on Apps runs as the user). The pacman hook does the same after an update.
SPOTIFY_OWN = "chown {user} /opt/spotify && chmod 755 /opt/spotify && chown -hR {user} /opt/spotify/Apps"
SPOTIFY_GIVE_BACK = "chown -hR root:root /opt/spotify && chmod -R u+rwX,go+rX,go-w /opt/spotify"


def available(family):
    """The option keys this distro family can run: the package builds are PKGBUILDs."""
    return [k for k, *_ in OPTIONS if family == "arch" or k not in ARCH_ONLY]


def default_keys(family, full, engine=False):
    """
    Quickstart picks: Spotify theming on a Full install, the wallpaper engine and Workshop helper when asked for
    (--engine) or already installed, so running the installer again updates them, and your own settings when you
    have them.
    """
    keys = {k for k, _, _, rec in OPTIONS if rec}
    keys |= {k for k, name in PACKAGES if engine or pkg.is_installed(name, family)} if family == "arch" else set()
    if full:
        keys.add("spotify")
    if personal_url():
        keys.add("settings")
    return keys & set(available(family))


def summary_lines(keys):
    labels = {k: label for k, label, _, _ in OPTIONS}
    out = []
    if "engine" in keys:
        out.append(f"Install the {labels['engine'].lower()} (ready-built, or built here if that doesn't fit your system).")
    if "steam" in keys:
        out.append(f"Build and install the {labels['steam']} (makepkg).")
    if "spotify" in keys:
        out.append("Set up Spotify theming with Spicetify.")
    if "dictation" in keys:
        out.append("Set up offline dictation (downloads about 2 GB of speech models).")
    if "settings" in keys:
        out.append("Restore your saved shell settings where none exist yet.")
    return out


def ram_kb():
    """This machine's memory, 0 when it can't be read."""
    return build_limit.meminfo().get("MemTotal", 0)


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


def install_packages(keys, config_root, root, shell, record):
    """The engine and Workshop helper, by the deployed pillbase-pkgs.py that also updates them later."""
    script = Path(config_root) / "hypr" / "scripts" / "pillbase-pkgs.py"
    q = shlex.quote
    for key, pkgname in PACKAGES:
        if key not in keys:
            continue
        ok, detail = shell(f"PILLBASE_ROOT={q(root)} {q(sys.executable)} {q(str(script))} install {key}")
        record(ok, detail, f"Install {pkgname}", f"Run: python3 {script} install {key}")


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


def has_spotify_hook():
    """Whether the pacman hook on this PC is the one spotify_theming() puts there."""
    try:
        return "Re-applying Spicetify to Spotify" in Path(SPOTIFY_HOOK).read_text()
    except (OSError, UnicodeDecodeError):
        return False


def spotify_theming(config_root, run, shell, root, record, notes, dry):
    """
    Put the pinned Comfy theme and the visualizer app in ~/.config/spicetify, write its config
    and Spotify's launch flags (the debug port wallcolors.py talks to), make the user the owner of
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
        f"{root} install -d {os.path.dirname(SPOTIFY_HOOK)} && printf '%s' {shlex.quote(hook)} "
        f"| {root} tee {SPOTIFY_HOOK} >/dev/null")
    record(ok, detail, "Spicetify pacman hook",
           "Copy extras/spicetify.hook.template to /etc/pacman.d/hooks/spicetify.hook with your user name.")
    if os.path.isdir("/opt/spotify") or dry:
        own = SPOTIFY_OWN.format(user=user)
        ok, detail = shell(f"{root} sh -c {shlex.quote(own)} && chmod -R go-w /opt/spotify/Apps")
        record(ok, detail, "Let Spicetify patch Spotify", f"Run: sudo sh -c {shlex.quote(own)}")
    if Path(home, ".config", "spotify", "prefs").is_file() or dry:
        ok, detail = run(["spicetify", "backup", "apply"])
        record(ok, detail, "Apply Spicetify", "Run: spicetify backup apply")
    else:
        notes.append("Spotify has not been started yet: open it once, close it, then run "
                     "spicetify backup apply to theme it.")


def _selftest():
    """
    Runs the pacman hook's command, the installer's and the uninstaller's against a stand-in /opt/spotify, as root of a
    private user namespace with a /opt of its own. daemon plays the user, bin another account on the PC.
    """
    ns = ["unshare", "--user", "--map-auto", "--map-root-user", "--mount"]
    if subprocess.run([*ns, "true"], capture_output=True, check=False).returncode:
        print("extras.py selftest: SKIPPED, no private user namespace here")
        return
    line = next(x for x in (EXTRAS / "spicetify.hook.template").read_text().splitlines() if x.startswith("Exec = "))
    script = f"""
set -e
fail() {{ echo "FAILED: $1"; exit 1; }}
as() {{ who=$1; shift; setpriv --reuid "$who" --clear-groups "$@"; }}
fresh() {{
    rm -rf /opt/spotify /opt/victim
    mkdir -p /opt/spotify/Apps /opt/victim/sub; echo x > /opt/spotify/Apps/xpui.spa; echo x > /opt/spotify/spotify
    echo x > /opt/victim/sub/data; chmod 700 /opt/victim; chmod 600 /opt/victim/sub/data
    chmod 777 /opt/spotify; chmod 666 /opt/spotify/Apps/xpui.spa
}}
hook() {{ {shlex.join(shlex.split(line.removeprefix("Exec = ").replace("@USER@", "daemon")))}; }}
own() {{ {SPOTIFY_OWN.format(user="daemon")}; }}
mount -t tmpfs none /opt; chmod 755 /opt
mkdir -m 755 /opt/bin; printf '#!/bin/sh\nshift; who=$1; shift 2; exec setpriv --reuid "$who" --clear-groups sh -c "$1"\n' > /opt/bin/runuser
printf '#!/bin/sh\ntouch /opt/spotify/Apps/themed\n' > /opt/bin/spicetify; chmod 755 /opt/bin/*
export PATH=/opt/bin:$PATH
for way in hook own; do
    fresh; $way
    as daemon sh -c 'touch /opt/spotify/new && rm /opt/spotify/Apps/xpui.spa' || fail "$way: the user can not write"
    ! as bin touch /opt/spotify/evil 2>/dev/null || fail "$way: another account can write to /opt/spotify"
    [ "$way" = own ] || [ -e /opt/spotify/Apps/themed ] || fail "the hook does not re-apply the theme"
    fresh; rm -r /opt/spotify/Apps; ln -s /opt/victim /opt/spotify/Apps; $way
    [ "$(stat -c %u:%a /opt/victim /opt/victim/sub/data | xargs)" = "0:700 0:600" ] || fail "$way: root followed a link out of /opt/spotify"
done
fresh; hook; as daemon chmod 700 /opt/spotify/Apps; ln -s /opt/victim /opt/spotify/link
{SPOTIFY_GIVE_BACK}
[ "$(stat -c %u:%a /opt/spotify /opt/spotify/Apps | xargs)" = "0:755 0:755" ] || fail "undo: not back with root"
as bin cat /opt/spotify/Apps/xpui.spa >/dev/null || fail "undo: Spotify is unreadable"
[ "$(stat -c %u:%a /opt/victim)" = 0:700 ] || fail "undo: root followed a link"
"""
    out = subprocess.run([*ns, "sh", "-c", script], capture_output=True, text=True, check=False)
    if out.returncode:
        sys.exit(f"extras.py selftest: {out.stdout}{out.stderr}")
    print("extras.py selftest: all checks passed")


if __name__ == "__main__":
    _selftest()
