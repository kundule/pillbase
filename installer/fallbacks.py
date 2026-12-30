#!/usr/bin/env python3
"""
Tier-3 fallback handlers for the Pillbase installer. These cover the packages
that have no native package on a given distro family, so the installer has to
fetch them another way: build from source, pull a prebuilt release, run a
crate install, or hand off to Flathub or a project's own installer.

Each handler returns an ordered list of steps and nothing runs here. A step is
either {"desc": ..., "run": [argv...]} for a plain command, or
{"desc": ..., "shell": "..."} when it needs a pipe or a redirect. The installer
decides when and how to execute them; this module only describes the work.
"""
import hashlib
import os
import shlex
import shutil
import subprocess
import tempfile
from pathlib import Path

import distro
import pkg as _pkg
from distro import load_manifest

# Where user-level assets land. Fonts, cursors and source-built binaries go under
# the home directory so no root is needed for those, only for the udev and
# package-manager steps.
FONT_DIR = os.path.expanduser("~/.local/share/fonts")
ICON_DIR = os.path.expanduser("~/.local/share/icons")
BIN_DIR = os.path.expanduser("~/.local/bin")

# Source builds work under the user's cache, never the invocation CWD (a curl|sh
# run sits in $HOME and would litter it with clones). Each build wipes its own
# subdir first, so a re-run never trips over a stale checkout.
BUILD_DIR = os.path.expanduser("~/.cache/pillbase/build")


def _clone_step(desc, url, name, tag, commit):
    """
    One shell step that clears the build subdir and clones url's tag into it fresh. A tag can be
    moved, so nothing gets built unless it is still the full commit pinned here.
    """
    dest = shlex.quote(os.path.join(BUILD_DIR, name))
    return {"desc": desc,
            "shell": f"mkdir -p {shlex.quote(BUILD_DIR)} && rm -rf {dest} && "
                     f"git clone --depth 1 --branch {tag} {shlex.quote(url)} {dest} && "
                     f'{{ got="$(git -C {dest} rev-parse HEAD)"; [ "$got" = {commit} ] || '
                     f'{{ echo "{name} {tag} is commit $got now, not the {commit} this installer was '
                     f'checked with, so it was not built." >&2; rm -rf {dest}; exit 1; }}; }}'}


def _in_build(name, cmd):
    """Run cmd inside the named build subdir, by absolute path."""
    return f"cd {shlex.quote(os.path.join(BUILD_DIR, name))} && {cmd}"

# One shell prelude that guarantees cargo is on PATH: bootstrap rustup when cargo
# is missing, then source ~/.cargo/env so the freshly installed cargo is reachable
# in this very shell. A box that has cargo from its distro has no ~/.cargo/env, and
# sourcing a missing file ends a POSIX shell, so it is only sourced when it exists.
_CARGO_PREP = (
    "command -v cargo >/dev/null 2>&1 || "
    "(curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y); "
    'if [ -f "$HOME/.cargo/env" ]; then . "$HOME/.cargo/env"; fi'
)


def _pm_install(family, *pkgs):
    """One privileged native install step for these packages on this family."""
    return [distro.ROOT, *_pkg.install_argv(list(pkgs), family)]


def _swww_build_deps(family):
    """
    The native build deps the swww source build links against: a C toolchain,
    pkg-config and the liblz4 headers its common crate probes via pkg-config.
    Without them the cargo build panics on a bare box before compiling anything.
    """
    deps = {
        "arch": ["base-devel", "pkgconf", "lz4"],
        "debian": ["build-essential", "pkg-config", "liblz4-dev"],
        "fedora": ["gcc", "pkgconf-pkg-config", "lz4-devel"],
        "suse": ["gcc", "pkg-config", "liblz4-devel"],
        "gentoo": ["app-arch/lz4"],
    }
    return {"desc": "install the C toolchain, pkg-config and the liblz4 headers swww links against",
            "run": _pm_install(family, *deps.get(family, deps["debian"]))}


def _dotool_build_deps(family):
    """The native build deps dotool's build.sh wants: go, scdoc and libxkbcommon."""
    deps = {
        "arch": ["go", "scdoc", "libxkbcommon"],
        "debian": ["golang", "scdoc", "libxkbcommon-dev"],
        "fedora": ["golang", "scdoc", "libxkbcommon-devel"],
        "suse": ["go", "scdoc", "libxkbcommon-devel"],
        "gentoo": ["dev-lang/go", "app-text/scdoc", "x11-libs/libxkbcommon"],
    }
    return {"desc": "install go, scdoc and the libxkbcommon headers dotool builds against",
            "run": _pm_install(family, *deps.get(family, deps["debian"]))}


# The commit each tag pointed at when it was pinned: git ls-remote <url> '<tag>*', the ^{} line when there is one.
SWWW_TAG, SWWW_COMMIT = "v0.11.2", "a2864804e48533f4c70c63930d8cb24b394288ec"
DOTOOL_TAG, DOTOOL_COMMIT = "1.6", "180af21c46dcc848d93dbec2644c011f4eea1592"
# Bumping GHOSTTY_TAG means matching ZIG_VERSION to the minimum_zig_version in its build.zig.zon.
GHOSTTY_TAG, GHOSTTY_COMMIT = "v1.3.1", "332b2aefc6e72d363aa93ab6ecfc86eeeeb5ed28"
ZIG_VERSION = "0.15.2"
# Official tarball sha256 per `uname -m`, from ziglang.org/download/index.json.
ZIG_SHA256 = {
    "x86_64": "02aa270f183da276e5b5920b1dac44a63f1a49e55050ebde3aecc9eb82f93239",
    "aarch64": "958ed7d1e00d0ea76590d27666efbf7a932281b3d7ba0c6b01b0ff26498f667f",
}


# sha256 of Terra's signing key per Fedora release, https://repos.fyralabs.com/terra<release>/key.asc. The same
# files are in github.com/terrapkg/packages, anda/terra/gpg-keys; add the next release from there.
TERRA_KEY_SHA256 = {
    "42": "a566bfa1809c3751669075d9c54a28ad21322e2d4b30047c89c1d65acc37aded",
    "43": "5dc85eb2d7d8a2e630dba443e33b6c5a298626ebd4b3b637e02cef487590bc8f",
    "44": "77e2f7e36fe522c4c14d509741cadf83308b67b69800cf1ddc9ff8539925f468",
    "45": "411e0c66b22a3f3d79651c05b13c0dbcd9edd72f6839e5e33d1fd5e1c6248f7b",
    "rawhide": "0b78f3bb259cadbc22b4e76f04b21a634ce6bd7141ce2e5436699bdd179db2b9",
}


def _terra_step(os_release_path="/etc/os-release"):
    """
    One shell step that adds the Terra repo. Terra's own instructions pass --nogpgcheck, since its key
    comes inside the package being installed. Here the key is downloaded first and compared with the
    pinned sha256, then handed to dnf (4 and 5 alike) to check that package with. Skipped when the repo
    is already there: dnf refuses a --repofrompath with the name of a repo it knows.
    """
    data = distro._os_release(os_release_path)
    release = data.get("VERSION_ID", "")
    if data.get("REDHAT_BUGZILLA_PRODUCT_VERSION") == "rawhide":
        release = "rawhide"  # what dnf calls it too, while VERSION_ID is already the next number
    desc = "add the fyralabs Terra repo, a third-party repo that ships ghostty for fedora"
    have = "rpm -q terra-release >/dev/null 2>&1 || "
    sha = TERRA_KEY_SHA256.get(release)
    if not sha:
        msg = "This installer has no checked Terra signing key for this Fedora release, so the repo was not added."
        return {"desc": desc, "shell": f"{have}{{ echo '{msg}' >&2; exit 1; }}"}
    url = f"https://repos.fyralabs.com/terra{release}"
    return {"desc": desc,
            "shell": f'{have}{{ k="$(mktemp)" && curl -fsSL -o "$k" {url}/key.asc && '
                     f'echo "{sha}  $k" | sha256sum -c --quiet - && '
                     f"{distro.ROOT} dnf install -y --repofrompath terra,{url} "
                     '--setopt=terra.gpgcheck=1 --setopt="terra.gpgkey=file://$k" terra-release && '
                     'rm -f "$k"; }'}


def _zig_ensure_step():
    """
    One shell step that guarantees the pinned Zig: a `zig` on PATH with exactly
    ZIG_VERSION is used as-is, anything else pulls the official tarball, checks
    its sha256, unpacks it into ~/.local/share and links the binary into
    ~/.local/bin. No root, works on every family, and never trusts a distro
    package's version lottery.
    """
    arch = os.uname().machine
    name = "zig-%s-linux-%s" % (arch, ZIG_VERSION)
    url = "https://ziglang.org/download/" + ZIG_VERSION + "/" + name + ".tar.xz"
    return {"desc": "make sure the Zig %s ghostty pins is here (PATH zig wins, else official tarball)" % ZIG_VERSION,
            "shell":
            'v=$(zig version 2>/dev/null || true); '
            'if [ "$v" != "%s" ]; then '
            'a="$(mktemp --suffix=.tar.xz)" && '
            'curl -fsSL -o "$a" %s && '
            'echo "%s  $a" | sha256sum -c --quiet - && '
            'mkdir -p "$HOME/.local/share" "$HOME/.local/bin" && '
            'rm -rf "$HOME/.local/share/%s" && '
            'tar -xf "$a" -C "$HOME/.local/share" && rm -f "$a" && '
            'ln -sf "$HOME/.local/share/%s/zig" "$HOME/.local/bin/zig"; '
            'fi' % (ZIG_VERSION, shlex.quote(url), ZIG_SHA256.get(arch, ""), name, name)}


def _cargo(pkg, family):
    """
    Install a Rust tool, bootstrapping rustup first when cargo is missing. The
    toolchain check, the rustup pull and the build all live in ONE shell step so
    cargo lands on PATH (via ~/.cargo/env) inside the same process the build runs
    in; the old split that ran "cargo install" as its own step never saw the fresh
    cargo on a bare box and failed.

    swww has no crate on crates.io, so it is special-cased to a source build off
    github: clone, cargo build --release, then drop both binaries (swww and the
    swww-daemon) into ~/.local/bin, which needs no root. Every other crate
    (matugen) keeps the plain cargo install.
    """
    crate = pkg["id"]
    if crate == "swww":
        release = os.path.join(BUILD_DIR, "swww", "target", "release")
        return [
            _swww_build_deps(family),
            _clone_step("no swww crate on crates.io, clone the %s source from github" % SWWW_TAG,
                        "https://github.com/LGFae/swww", "swww", SWWW_TAG, SWWW_COMMIT),
            {"desc": "make sure cargo is here, then build swww and swww-daemon (release)",
             "shell": _CARGO_PREP + "; " + _in_build("swww", "cargo build --release"), "compiles": True},
            {"desc": "install both swww binaries into ~/.local/bin, no root needed",
             "shell": "mkdir -p %s && install -m755 %s %s %s"
                      % (shlex.quote(BIN_DIR),
                         shlex.quote(os.path.join(release, "swww")),
                         shlex.quote(os.path.join(release, "swww-daemon")),
                         shlex.quote(BIN_DIR))},
        ]
    return [
        {"desc": "make sure cargo is here, then build %s from crates.io" % crate,
         "shell": _CARGO_PREP + "; cargo install " + shlex.quote(crate), "compiles": True},
    ]


def _ghostty(pkg, family):
    """
    Ghostty the honest way. On fedora the fyralabs Terra repo ships it, so add
    that and install. Everywhere else there is no package, so build GHOSTTY_TAG
    from source with the exact Zig it pins. The build runs as the user and stages
    into DESTDIR with the final /usr prefix, so root only copies the result.
    """
    if family == "fedora":
        return [
            _terra_step(),
            {"desc": "install ghostty from Terra",
             "run": [distro.ROOT, "dnf", "install", "-y", "ghostty"]},
        ]
    stage = shlex.quote(os.path.join(BUILD_DIR, "ghostty", "stage"))
    return [
        _zig_ensure_step(),
        _clone_step("no ghostty package here, clone the %s source (the build needs the exact Zig it pins)" % GHOSTTY_TAG,
                    "https://github.com/ghostty-org/ghostty", "ghostty", GHOSTTY_TAG, GHOSTTY_COMMIT),
        {"desc": "compile a release build with Zig as you, staged for /usr",
         "shell": 'export PATH="$HOME/.local/bin:$PATH"; '
                  + _in_build("ghostty", "DESTDIR=%s zig build -j${CARGO_BUILD_JOBS:-1} --prefix /usr -Doptimize=ReleaseFast" % stage), "compiles": True},
        {"desc": "copy the staged ghostty into /usr",
         "shell": "%s cp -r %s/usr/. /usr/" % (distro.ROOT, stage)},
    ]


def _dotool(pkg, family):
    """
    Build dotool from sourcehut, then wire up uinput. Its build.sh only ever runs
    as the user, into a staging folder; root copies the files out of there. They
    include the project's own 0620 udev rule, but that mode leaves an
    EACCES on /dev/uinput, so we drop in a 0660 rule and add the user to the
    input group, which is the fix the rice already runs on.
    """
    rule = ('KERNEL=="uinput", SUBSYSTEM=="misc", GROUP="input", '
            'MODE="0660", OPTIONS+="static_node=uinput"')
    stage = os.path.join(BUILD_DIR, "dotool", "stage")
    staged = lambda *paths: " ".join(shlex.quote(os.path.join(stage, p)) for p in paths)
    return [
        _dotool_build_deps(family),
        _clone_step("no dotool package off arch, clone the %s source from sourcehut" % DOTOOL_TAG,
                    "https://git.sr.ht/~geb/dotool", "dotool", DOTOOL_TAG, DOTOOL_COMMIT),
        {"desc": "build the binaries as you and stage them (needs go, libxkbcommon-dev and scdoc)",
         "shell": _in_build("dotool", "./build.sh && DOTOOL_DESTDIR=%s ./build.sh install" % shlex.quote(stage)),
         "compiles": True},
        {"desc": "copy the staged dotool, dotoolc and dotoold, the udev rule and the man page into place",
         "shell": " && ".join([
             "%s install -Dm755 %s -t /usr/local/bin" % (distro.ROOT, staged(
                 "usr/local/bin/dotool", "usr/local/bin/dotoolc", "usr/local/bin/dotoold")),
             "%s install -Dm644 %s -t /etc/udev/rules.d" % (distro.ROOT, staged("etc/udev/rules.d/80-dotool.rules")),
             "%s install -Dm644 %s -t /usr/share/man/man1" % (distro.ROOT, staged("usr/share/man/man1/dotool.1"))])},
        {"desc": "load the uinput module now and keep it loading on every boot",
         "shell": "%s modprobe uinput && echo uinput | %s tee /etc/modules-load.d/uinput.conf"
                  % (distro.ROOT, distro.ROOT)},
        {"desc": "let the input group reach /dev/uinput at 0660, which cures the EACCES the 0620 rule leaves",
         "shell": "printf '%%s\\n' '%s' | %s tee /etc/udev/rules.d/99-uinput.rules" % (rule, distro.ROOT)},
        {"desc": "create the input group if it is missing and add you to it",
         "shell": '%s groupadd -f input && %s usermod -aG input "$(id -un)"' % (distro.ROOT, distro.ROOT)},
        {"desc": "reload udev so the new rule takes effect",
         "run": [distro.ROOT, "udevadm", "control", "--reload"]},
        {"desc": "re-trigger udev for /dev/uinput",
         "run": [distro.ROOT, "udevadm", "trigger"]},
    ]


def _fetch_unpack_shell(url, sha256, dest):
    """
    One shell line that downloads url into a fresh mktemp file, checks it against
    the pinned sha256, unpacks it into dest, then deletes the temp. mktemp gives an
    unpredictable name so nothing can sit on a known /tmp path and win a TOCTOU
    race against the download.
    """
    return ('a="$(mktemp --suffix=.tar.xz)" && '
            'curl -fsSL -o "$a" %s && echo "%s  $a" | sha256sum -c --quiet - && '
            'tar -xf "$a" -C %s && rm -f "$a"'
            % (shlex.quote(url), sha256, shlex.quote(dest)))


def _nerdfont(pkg, family):
    """Pull the JetBrainsMono Nerd Font from a pinned nerd-fonts release."""
    url = "https://github.com/ryanoasis/nerd-fonts/releases/download/v3.5.1/JetBrainsMono.tar.xz"
    sha = "04d5e8f903693f9dd13e16f867e994834e681eb3c72c0d337a770dcda09010cf"
    return [
        {"desc": "make sure the user font dir exists",
         "run": ["mkdir", "-p", FONT_DIR]},
        {"desc": "download the patched JetBrainsMono Nerd Font to a private temp file and unpack it",
         "shell": _fetch_unpack_shell(url, sha, FONT_DIR)},
        {"desc": "rebuild the font cache so the glyphs show up",
         "run": ["fc-cache", "-f"]},
    ]


def _bibata(pkg, family):
    """Pull the Bibata-Modern-Ice cursor env.lua sets from a pinned Bibata release."""
    url = ("https://github.com/ful1e5/Bibata_Cursor/releases/download/v2.0.7/"
           "Bibata-Modern-Ice.tar.xz")
    sha = "a68cae60c4dc706350e194ebc91c5fe48bc7bc9d59e119555834a2a7ee5078ef"
    return [
        {"desc": "make sure the user icon dir exists",
         "run": ["mkdir", "-p", ICON_DIR]},
        {"desc": "download the Bibata-Modern-Ice cursor theme to a private temp file and extract it",
         "shell": _fetch_unpack_shell(url, sha, ICON_DIR)},
    ]


def _flatpak(pkg, family):
    """
    Make sure flatpak and flathub are set up, then install the app from there. The
    remote and the install are both --user, a per-user install that needs no root
    or polkit; a system-wide flatpak would stall waiting on an auth prompt the bare
    TTY install path can never answer.
    """
    app = pkg["flatpak_id"]
    flatpak = "sys-apps/flatpak" if family == "gentoo" else "flatpak"
    return [
        {"desc": "make sure flatpak itself is installed",
         "run": _pm_install(family, flatpak)},
        {"desc": "add the flathub remote for this user if it is not there already",
         "run": ["flatpak", "--user", "remote-add", "--if-not-exists", "flathub",
                 "https://flathub.org/repo/flathub.flatpakrepo"]},
        {"desc": "install %s from flathub for this user, no root needed" % app,
         "run": ["flatpak", "--user", "install", "-y", "flathub", app]},
    ]


def _curl(pkg, family):
    """Hand off to the project's own curl-pipe installer (rishot)."""
    return [
        {"desc": "run rishot's own installer",
         "shell": "curl -fsSL https://raw.githubusercontent.com/Gakuseei/rishot/main/install.sh | sh"},
    ]


_HANDLERS = {
    "cargo": _cargo,
    "ghostty": _ghostty,
    "dotool": _dotool,
    "nerdfont": _nerdfont,
    "bibata": _bibata,
    "flatpak": _flatpak,
    "curl": _curl,
}


def steps_for(fallback_id, pkg, family):
    """
    The ordered steps that get one package onto this family without a native
    package. Returns [] for an unknown fallback id so the caller can skip it.
    """
    handler = _HANDLERS.get(fallback_id)
    if handler is None:
        return []
    return handler(pkg, family)


def present(fallback_id, pkg):
    """
    Whether this fallback's result is already on the box, so a re-run skips the
    rebuild instead of compiling ghostty or re-downloading the font every time.
    Each check probes what the handler actually leaves behind; an unknown handler
    or a failed probe reads as absent, which only costs a redundant install.
    """
    try:
        if fallback_id in ("cargo", "ghostty", "dotool", "curl"):
            return shutil.which(pkg["id"]) is not None
        if fallback_id == "nerdfont":
            font_dir = Path(FONT_DIR)
            return font_dir.is_dir() and any(font_dir.glob("JetBrainsMono*"))
        if fallback_id == "bibata":
            return os.path.isdir(os.path.join(ICON_DIR, "Bibata-Modern-Ice"))
        if fallback_id == "flatpak":
            r = subprocess.run(["flatpak", "info", "--user", pkg["flatpak_id"]],
                               capture_output=True)
            return r.returncode == 0
    except (OSError, KeyError):
        pass
    return False


def _stub(folder, name, body):
    """A stand-in command for the checks below."""
    path = os.path.join(folder, name)
    with open(path, "w") as fh:
        fh.write("#!/bin/sh\n" + body + "\n")
    os.chmod(path, 0o755)


def _check_clone():
    """A clone only stands when the tag is still the pinned commit, for annotated tags too."""
    global BUILD_DIR
    real = BUILD_DIR
    with tempfile.TemporaryDirectory() as tmp:
        BUILD_DIR = os.path.join(tmp, "build")
        repo = os.path.join(tmp, "repo")

        def git(*args):
            return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", "-C", repo, *args],
                                  check=True, capture_output=True, text=True).stdout.strip()

        def clone(commit):
            step = _clone_step("x", "file://" + repo, "thing", "1.0", commit)
            return subprocess.run(["sh", "-c", step["shell"]], capture_output=True, text=True)

        try:
            os.mkdir(repo)
            git("init", "-q")
            git("commit", "-q", "--allow-empty", "-m", "one")
            git("tag", "-a", "1.0", "-m", "one")
            pinned = git("rev-parse", "HEAD")
            assert clone(pinned).returncode == 0 and os.path.isdir(os.path.join(BUILD_DIR, "thing"))
            git("commit", "-q", "--allow-empty", "-m", "two")
            git("tag", "-f", "-a", "1.0", "-m", "moved")
            moved = clone(pinned)
            assert moved.returncode != 0 and pinned in moved.stderr and git("rev-parse", "HEAD") in moved.stderr
            assert not os.path.exists(os.path.join(BUILD_DIR, "thing")), "a moved tag leaves nothing to build"
        finally:
            BUILD_DIR = real


def _check_terra():
    """The Terra repo only goes in with a checked key, with stand-ins for rpm, curl, sudo and dnf."""
    with tempfile.TemporaryDirectory() as tmp:
        osr = os.path.join(tmp, "os-release")

        def step(text):
            with open(osr, "w") as fh:
                fh.write(text)
            return _terra_step(osr)["shell"]

        for release in TERRA_KEY_SHA256:
            sh = step("VERSION_ID=99\nREDHAT_BUGZILLA_PRODUCT_VERSION=rawhide\n" if release == "rawhide"
                      else f"VERSION_ID={release}\n")
            assert f"/terra{release}/key.asc" in sh and TERRA_KEY_SHA256[release] in sh, release
            assert "nogpgcheck" not in sh and "terra.gpgcheck=1" in sh and "terra.gpgkey=file://" in sh
        sh = step("VERSION_ID=43\n")

        bins = os.path.join(tmp, "bin")
        os.mkdir(bins)
        log = os.path.join(tmp, "log")
        _stub(bins, "sudo", 'exec "$@"')
        _stub(bins, "dnf", f'echo "$@" >> {log}')
        # $3 is curl's -o file
        _stub(bins, "curl", 'printf key > "$3"')
        _stub(bins, "rpm", "exit 1")

        def go(cmd):
            open(log, "w").close()
            env = {"PATH": bins + ":/usr/bin:/bin", "TMPDIR": tmp}
            done = subprocess.run(["sh", "-c", cmd], env=env, capture_output=True, text=True)
            with open(log) as fh:
                return done, fh.read()

        done, ran = go(sh)
        assert done.returncode != 0 and not ran, "another key than the pinned one stops before dnf"
        good = sh.replace(TERRA_KEY_SHA256["43"], hashlib.sha256(b"key").hexdigest())
        done, ran = go(good)
        assert done.returncode == 0 and "--repofrompath terra,https://repos.fyralabs.com/terra43 " in ran, done
        done, ran = go(step("VERSION_ID=99\n"))
        assert done.returncode != 0 and not ran and "no checked Terra signing key" in done.stderr
        _stub(bins, "rpm", "exit 0")
        done, ran = go(good)
        assert done.returncode == 0 and not ran, "a repo that is there already is left alone"


def _check_dotool_install():
    """Root runs nothing of dotool's own: it only copies the staged files to where build.sh puts them."""
    build, copy = steps_for("dotool", {"id": "dotool"}, "debian")[2:4]
    assert distro.ROOT not in build["shell"].split() and "DOTOOL_DESTDIR=" in build["shell"]
    assert "build.sh" not in copy["shell"]
    assert all(part.startswith(distro.ROOT + " install -Dm") for part in copy["shell"].split(" && "))
    with tempfile.TemporaryDirectory() as tmp:
        stage, root = os.path.join(BUILD_DIR, "dotool", "stage"), os.path.join(tmp, "root")
        want = {"usr/local/bin/dotool": 0o755, "usr/local/bin/dotoolc": 0o755, "usr/local/bin/dotoold": 0o755,
                "etc/udev/rules.d/80-dotool.rules": 0o644, "usr/share/man/man1/dotool.1": 0o644}
        for f in want:
            path = Path(tmp, "stage", f)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(f)
        _stub(tmp, distro.ROOT, 'exec "$@"')
        sh = copy["shell"].replace(stage, os.path.join(tmp, "stage")).replace(" -t /", f" -t {root}/")
        subprocess.run(["sh", "-c", "umask 077; " + sh], env={"PATH": tmp + ":/usr/bin:/bin"}, check=True)
        got = {str(p.relative_to(root)): p.stat().st_mode & 0o777 for p in Path(root).rglob("*") if p.is_file()}
        assert got == want, got


def _selftest():
    m = load_manifest()
    seen = set()
    for pkg in m["packages"]:
        fb = pkg.get("fallback")
        if not fb:
            continue
        for fam in ("debian", "fedora"):
            steps = steps_for(fb, pkg, fam)
            assert steps, "%s on %s returned no steps" % (fb, fam)
            for s in steps:
                assert "desc" in s and ("run" in s or "shell" in s), \
                    "bad step for %s on %s: %r" % (fb, fam, s)
        seen.add(fb)

    _check_clone()
    _check_terra()
    _check_dotool_install()

    # an unknown id gets no steps
    assert steps_for("nope", {}, "debian") == []

    # ghostty really branches on family: Terra on fedora, a Zig build elsewhere
    fed = steps_for("ghostty", {"id": "ghostty"}, "fedora")
    deb = steps_for("ghostty", {"id": "ghostty"}, "debian")
    assert any("terra" in s.get("shell", "").lower() for s in fed)
    assert any("zig build" in s.get("shell", "") for s in deb)
    zig = next(s for s in deb if "ziglang.org" in s.get("shell", ""))
    assert ZIG_VERSION in zig["shell"] and "zig version" in zig["shell"]
    build = next(s for s in deb if "zig build" in s.get("shell", ""))
    assert "--prefix /usr" in build["shell"] and "sudo" not in build["shell"], "zig builds as the user"
    assert any(s.get("shell", "").startswith("sudo cp -r ") for s in deb), "root only copies the staged build"
    assert any("--branch %s" % GHOSTTY_TAG in s.get("shell", "") for s in deb)

    # every download is pinned to a release and checked against its sha256
    for fb in ("nerdfont", "bibata"):
        sh = steps_for(fb, {}, "debian")[1]["shell"]
        assert "/latest/" not in sh and "sha256sum -c" in sh, fb
    assert "sha256sum -c" in zig["shell"] and ZIG_SHA256.get(os.uname().machine, "") in zig["shell"]

    # dotool pulls its build deps natively before build.sh runs
    dot = steps_for("dotool", {"id": "dotool"}, "debian")
    ddeps = next(s for s in dot if "scdoc" in s.get("desc", ""))
    assert "libxkbcommon-dev" in ddeps["run"] and "golang" in ddeps["run"]
    fdot = next(s for s in steps_for("dotool", {"id": "dotool"}, "fedora") if "scdoc" in s.get("desc", ""))
    assert "libxkbcommon-devel" in fdot["run"]

    # cargo bootstraps rustup and sources ~/.cargo/env in the same shell as the
    # build, so a plain crate is one step that ends in `cargo install <crate>`.
    matugen = steps_for("cargo", {"id": "matugen"}, "debian")
    assert len(matugen) == 1
    sh = matugen[0]["shell"]
    assert "rustup" in sh and '. "$HOME/.cargo/env"' in sh and sh.endswith("cargo install matugen")

    # cargo from the distro, with no ~/.cargo/env, still gets to run
    with tempfile.TemporaryDirectory() as tmp:
        stub = os.path.join(tmp, "cargo")
        with open(stub, "w") as fh:
            fh.write('#!/bin/sh\necho "$@" > "$HOME/ran"\n')
        os.chmod(stub, 0o755)
        subprocess.run(["sh", "-c", sh], env={"HOME": tmp, "PATH": tmp + ":/usr/bin:/bin"}, check=True)
        with open(os.path.join(tmp, "ran")) as fh:
            assert fh.read().strip() == "install matugen"

    # swww is the special case: no crate, so clone LGFae/swww, build a release, and
    # install both the swww and swww-daemon binaries instead of cargo install.
    swww = steps_for("cargo", {"id": "swww"}, "debian")
    assert any("https://github.com/LGFae/swww" in s.get("shell", "") for s in swww)
    assert any("cargo build --release" in s.get("shell", "") for s in swww)
    deps = next(s for s in swww if "liblz4" in s.get("desc", ""))
    assert deps["run"][0] == distro.ROOT and "apt-get" in deps["run"] and "liblz4-dev" in deps["run"]
    fed_deps = next(s for s in steps_for("cargo", {"id": "swww"}, "fedora") if "liblz4" in s.get("desc", ""))
    assert "lz4-devel" in fed_deps["run"]
    install_sh = next(s["shell"] for s in swww if "install -m755" in s.get("shell", ""))
    assert "swww/target/release/swww" in install_sh and "swww-daemon" in install_sh
    assert not any(s.get("run", [None])[0] == "cargo" for s in swww)

    # every source build works under the wiped cache dir, never the caller's CWD
    for handler, pid in (("cargo", "swww"), ("ghostty", "ghostty"), ("dotool", "dotool")):
        steps = steps_for(handler, {"id": pid}, "debian")
        clone = next(s["shell"] for s in steps if "git clone" in s.get("shell", ""))
        assert BUILD_DIR in clone and "rm -rf" in clone, \
            "%s clone does not use the build dir" % pid
        assert not any(s.get("shell", "").startswith("cd %s " % pid) for s in steps), \
            "%s still cds into a relative dir" % pid

    # presence probes answer without raising, for every handler in the manifest
    for pkg in m["packages"]:
        if pkg.get("fallback"):
            assert present(pkg["fallback"], pkg) in (True, False)

    # flatpak installs per-user so a bare TTY needs no root or polkit.
    flat = steps_for("flatpak", {"flatpak_id": "com.example.App"}, "debian")
    assert all("--user" in s["run"] for s in flat if s["run"][0] == "flatpak")
    gflat = steps_for("flatpak", {"flatpak_id": "com.example.App"}, "gentoo")
    assert gflat[0]["run"] == ["sudo", "emerge", "--noreplace", "sys-apps/flatpak"]

    # the root wrapper follows the wizard's pick into every privileged step
    distro.ROOT = "doas"
    dsteps = steps_for("dotool", {"id": "dotool"}, "gentoo")
    assert dsteps[0]["run"][0] == "doas"
    assert all("sudo" not in (st.get("shell", "") + " ".join(st.get("run", []))) for st in dsteps)
    assert "doas tee" in dsteps[5]["shell"]
    distro.ROOT = "sudo"

    print("fallbacks.py selftest: %d handlers, all return steps" % len(seen))


if __name__ == "__main__":
    _selftest()
