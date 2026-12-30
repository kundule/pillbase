#!/usr/bin/env python3
"""
The Pillbase installer orchestrator: the thin top layer that ties distro
detection, the package planner, the fallback handlers, the config deploy and the
terminal UI into one real install flow.

It only sequences and runs; every decision lives in the modules it imports.
distro.py says what to do with each package, pkg.py builds the argv that does it,
fallbacks.py describes the from-source work, deploy.py moves the configs, tui.py
draws the prompts. This file just walks them in order, asks the user the few
questions that matter, runs each step fail-soft (one bad package never aborts the
rest), and prints a report at the end.

--dry-run walks the whole flow and changes nothing: every command prints as
`would run: ...` and the deploy runs with apply=False. That is the primary test
path and is meant to work headless. --quickstart skips the wizard and takes the
Quick-profile defaults (Lite with --lite), so it pairs with --dry-run for a non-interactive check.
"""
import argparse
import getpass
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

import deploy
import distro
import extras
import fallbacks
import grub_theme
import pkg
import tui


def _run(argv, dry, env=None):
    """
    Run one command, or print it as `would run:` under a dry run. Returns
    (ok, detail); detail carries the failure text the report turns into a hint.
    A missing binary or a non-zero exit is a soft failure, never a raise, so the
    install keeps going past a single bad step.
    """
    printable = " ".join(shlex.quote(a) for a in argv)
    if dry:
        print(f"  would run: {printable}")
        return True, ""
    runenv = None
    if env:
        runenv = dict(os.environ)
        runenv.update(env)
    try:
        result = subprocess.run(argv, env=runenv)
    except OSError as exc:
        return False, f"{exc}: {printable}"
    if result.returncode != 0:
        return False, f"exit {result.returncode}: {printable}"
    return True, ""


def _shell(cmd, dry):
    """Run a shell step (a pipe or a redirect), or print it under a dry run."""
    if dry:
        print(f"  would run: {cmd}")
        return True, ""
    try:
        result = subprocess.run(["sh", "-c", cmd])
    except OSError as exc:
        return False, f"{exc}: {cmd}"
    if result.returncode != 0:
        return False, f"exit {result.returncode}: {cmd}"
    return True, ""


def _limited(cmd, dry):
    """A shell step that compiles something, under the memory limits in build_limit.py."""
    if dry:
        print(f"  would run, within the free memory: {cmd}")
        return True, ""
    ok, detail = _shell(extras.build_limit.shell_line(cmd), dry)
    return ok, "" if ok else detail.split(":", 1)[0] + ": " + cmd


def _compositor():
    """The running Wayland session, read off the environment the rice sets."""
    if os.environ.get("HYPRLAND_INSTANCE_SIGNATURE"):
        return "Hyprland"
    if os.environ.get("NIRI_SOCKET"):
        return "Niri"
    return os.environ.get("XDG_CURRENT_DESKTOP") or "Unknown"


def _bootloader():
    """
    The boot loader in use, so the GRUB theme prompt only shows on a GRUB box.
    Spotted by the config the loader leaves on disk, with its tool on PATH as the
    backup signal.
    """
    if os.path.isfile("/boot/grub/grub.cfg") or shutil.which("grub-mkconfig"):
        return "grub"
    if os.path.isdir("/boot/loader/entries") or shutil.which("bootctl"):
        return "systemd-boot"
    if (os.path.isfile("/boot/limine.conf")
            or os.path.isfile("/boot/limine/limine.conf") or shutil.which("limine")):
        return "limine"
    return "other"


def _has_display_manager():
    """True when a login manager is set up, so the SDDM theme prompt makes sense."""
    if os.path.exists("/etc/systemd/system/display-manager.service"):
        return True
    return any(shutil.which(dm) for dm in ("sddm", "gdm", "lightdm", "ly", "greetd"))


def _active(unit):
    """Read-only check whether a systemd unit is active right now."""
    try:
        return subprocess.run(["systemctl", "is-active", "--quiet", unit]).returncode == 0
    except OSError:
        return False


def _root_cmd():
    """sudo when it is there, else doas (common on Gentoo); the wizard can override."""
    return "doas" if not shutil.which("sudo") and shutil.which("doas") else "sudo"


def detect():
    """Read the whole machine state the flow branches on into one dict."""
    family = distro.detect_family()
    return {
        "family": family,
        "root_cmd": _root_cmd(),
        "pretty": distro.detect_pretty(),
        "compositor": _compositor(),
        "pm": distro.PM.get(family, "Unknown"),
        "aur_helper": pkg.aur_helper(),
        "existing": deploy.detect_existing(),
        "bootloader": _bootloader(),
        "init": distro.detect_init(),
        "immutable": distro.is_immutable(),
    }


def _ram_text():
    return f"{extras.ram_kb() / 1048576:.1f} GB"


def _auto_lite(args, info):
    """
    Lite unless another profile was asked for, on a first install with under 8 GB of memory. An update never
    changes how an install looks.
    """
    return not (args.full or args.quick) and not _is_update(info) and extras.low_spec()


def _default_choices(args, info, manifest):
    """The non-interactive choices for --quickstart and the no-terminal fallback."""
    full_ids = {p["id"] for p in manifest["packages"] if p.get("group") == "full"}
    profile = "full" if args.full else "lite" if args.lite or _auto_lite(args, info) else "quick"
    return {
        "profile": profile,
        "aur_choice": info["aur_helper"] or "yay",
        "optional_ids": set(full_ids) if profile == "full" else set(),
        "sddm": args.sddm,
        "grub": False,
        "fish": True,
        "brave": args.brave,
        "root_cmd": info["root_cmd"],
        "overlays": True,
        "services": True,
        "extras": set() if args.no_extras else extras.default_keys(info["family"], args.full, args.engine),
    }


def _wizard(args, info, manifest):
    """
    Walk the few questions that shape the install. Raises RuntimeError up from the
    UI when there is no controlling terminal, so the caller can drop to defaults.
    """
    family = info["family"]

    low = _auto_lite(args, info)
    if low:
        tui.info([f"This PC has {_ram_text()} of memory, so Lite is picked below. Any other choice works too."])
    pidx = tui.select_one("Install profile", [
        ("Quick", "Core rice, sensible defaults, no questions", not low),
        ("Lite", "For older or low-memory PCs: AI features, blur and shadows off", low),
        ("Full", "Everything, plus the daily apps", False),
        ("Custom", "Walk every choice yourself", False),
    ], default=2 if args.full else 1 if args.lite or low else 0)
    profile = ("quick", "lite", "full", "custom")[pidx]

    aur_choice = "yay"
    if family == "arch":
        aidx = tui.select_one("AUR helper", [
            ("yay", "Build AUR packages with yay", True),
            ("paru", "Build AUR packages with paru", False),
            ("None", "Skip the AUR, use fallbacks instead", False),
        ], default=0)
        aur_choice = ("yay", "paru", "none")[aidx]

    root_cmd, overlays = info["root_cmd"], True
    if family == "gentoo":
        ridx = tui.select_one("Root command", [
            ("sudo", "Run the privileged steps through sudo", True),
            ("doas", "Run the privileged steps through doas", False),
        ], default=0 if root_cmd == "sudo" else 1)
        root_cmd = ("sudo", "doas")[ridx]
        overlays = tui.confirm("Gentoo overlays", [
            "Enable the GURU and hyproverlay overlays and accept their ~amd64 "
            "packages. (Recommended)",
            "Hyprland and quickshell only exist there. This writes two files named "
            "pillbase under /etc/portage and touches nothing else of yours.",
        ])

    services = True
    if info["init"] == "openrc":
        services = tui.confirm("OpenRC services", [
            "Add NetworkManager and bluetooth to the default runlevel and start "
            "them now. (Recommended)",
        ])

    full_pkgs = [p for p in manifest["packages"] if p.get("group") == "full"]
    optional_ids = set()
    if profile in ("full", "custom"):
        options = [(p["id"], p["desc"], False) for p in full_pkgs]
        preselect = range(len(full_pkgs)) if profile == "full" else ()
        chosen = tui.select_many("Optional apps", options, preselect=preselect)
        optional_ids = {full_pkgs[i]["id"] for i in chosen}

    sddm = True if args.sddm else False
    if not args.sddm and _has_display_manager():
        sddm = tui.confirm("SDDM login theme", [
            "Install the torii SDDM login theme. (Recommended)",
            "A system change that needs sudo.",
        ])

    grub = False
    if info["bootloader"] == "grub":
        grub = tui.confirm("GRUB theme", [
            "Install the torii GRUB theme.",
            "Theme only, it does not touch your boot entries.",
        ])

    brave = True if args.brave else False
    if not args.brave:
        bidx = tui.select_one("Brave browser", [
            ("Install Brave", "Brave browser that follows your wallpaper colors", True),
            ("Skip", "Leave Brave out for now", False),
        ], default=1)
        brave = bidx == 0

    extra_keys = set()
    if not args.no_extras:
        avail = extras.available(family)
        rows = [o for o in extras.OPTIONS if o[0] in avail]
        default = extras.default_keys(family, profile == "full", args.engine)
        chosen = tui.select_many("Pillbase extras", [(label, desc, rec) for _, label, desc, rec in rows],
                                 preselect=[i for i, o in enumerate(rows) if o[0] in default])
        extra_keys = {rows[i][0] for i in chosen}

    fish = tui.confirm("Login shell", ["Set fish as your login shell. (Recommended)"])

    return {
        "profile": profile, "aur_choice": aur_choice, "optional_ids": optional_ids,
        "sddm": sddm, "grub": grub, "fish": fish, "brave": brave,
        "root_cmd": root_cmd, "overlays": overlays, "services": services,
        "extras": extra_keys,
    }


def _build_plan(manifest, info, choices):
    """
    Resolve the chosen groups into concrete batches. Native packages already on
    the box are dropped (idempotent); the AUR ones, the repos to enable and the
    fallbacks are kept. Returns the split lists the runner walks.
    """
    family = info["family"]
    by_id = {p["id"]: p for p in manifest["packages"]}
    profile = choices["profile"]
    # Lite installs the same packages as Quick: the updater checks every core package, so leaving
    # one out would only have it reported as missing. Lite saves on extras and effects instead.
    light = profile in ("quick", "lite")
    groups = ("core",) if light else ("core", "full")
    rows = distro.plan(manifest, family, groups, choices["aur_choice"])
    if not light:
        optional = choices["optional_ids"]
        rows = [r for r in rows if r["group"] == "core" or r["id"] in optional]

    repos, native, aur, fb, skipped, manual = [], [], [], [], [], []
    optional_native, ids = set(), {}
    atom_repos = {}
    for r in rows:
        if r["action"] == "skip":
            continue
        if (r["repo"] or "").startswith("overlay:") and not choices["overlays"]:
            manual.append(r["target"])
            continue
        if r["action"] == "fallback":
            if fallbacks.present(r["target"], by_id[r["id"]]):
                skipped.append(r["id"])
            else:
                fb.append((r["id"], r["target"], by_id[r["id"]]))
            continue
        if pkg.is_installed(r["target"], family):
            skipped.append(r["id"])
            continue
        if r["repo"] and r["repo"] not in repos:
            repos.append(r["repo"])
        (aur if r["aur"] else native).append(r["target"])
        ids[r["target"]] = r["id"]
        atom_repos[r["target"]] = r["repo"]
        if not r["aur"] and not r["required"]:
            optional_native.add(r["target"])
    return {"repos": repos, "native": native, "aur": aur, "fallbacks": fb,
            "skipped": skipped, "optional_native": optional_native,
            "manual": manual, "atom_repos": atom_repos, "ids": ids,
            "required": {r["id"] for r in rows if r["required"]}}


def _aur_install_argv(names, family, aur_choice):
    """
    The unwrapped AUR-helper install command (the helper self-escalates, so sudo
    would break makepkg). Falls back to the chosen helper name when none is on
    PATH yet, so a dry run can print the line before the helper is bootstrapped.
    """
    if pkg.aur_helper():
        return pkg.install_argv(names, family, aur=True)
    helper = aur_choice if aur_choice in ("yay", "paru") else "yay"
    return [helper, "-S", "--needed", "--noconfirm", *names]


def _service_note(init):
    """The manual service commands for a non-systemd init, printed not run."""
    su = distro.ROOT
    cmds = {
        "openrc": [f"{su} rc-update add NetworkManager default && {su} rc-service NetworkManager start",
                   f"{su} rc-update add bluetooth default && {su} rc-service bluetooth start"],
        "runit": [f"{su} ln -s /etc/sv/NetworkManager /var/service",
                  f"{su} ln -s /etc/sv/bluetoothd /var/service"],
        "dinit": [f"{su} dinitctl enable NetworkManager", f"{su} dinitctl enable bluetoothd"],
        "s6": ["s6-rc -u change NetworkManager", "s6-rc -u change bluetoothd"],
    }
    lines = ["Non-systemd init detected, enable the services yourself:"]
    lines += cmds.get(init, ["Enable NetworkManager and bluetooth with your init's tools."])
    return lines


def _openrc_service_shell(name):
    """
    Enable and start one OpenRC service. bluez names its script bluetooth on
    Gentoo and bluetoothd on Artix, so the daemon spelling is tried second.
    """
    su = distro.ROOT
    return (f's={name}; [ -e /etc/init.d/$s ] || s={name}d; '
            f'{su} rc-update add $s default && {su} rc-service $s start')


def sudo_keepalive():
    """
    Ask for the password once, then keep the sudo timestamp warm in the
    background so no later step prompts again. Returns a stop callback the runner
    calls when the install is done. doas has no timestamp to refresh, so there it
    is a no-op and each privileged step prompts on its own unless persist is set.
    """
    if distro.ROOT != "sudo":
        return lambda: None
    subprocess.run(["sudo", "-v"])
    stop = threading.Event()

    def _loop():
        while not stop.wait(60):
            subprocess.run(["sudo", "-n", "-v"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    threading.Thread(target=_loop, daemon=True).start()
    return stop.set


def _summary_lines(info, choices, plan, args, do_pkgs):
    """The go/no-go summary the Ready confirm shows."""
    lines = []
    if not do_pkgs:
        lines.append("Skipping packages, deploying configs only.")
    else:
        count = len(plan["native"]) + len(plan["aur"]) + len(plan["fallbacks"])
        lines.append(f"Install {count} packages ({len(plan['skipped'])} already present).")
        if plan["repos"]:
            lines.append("Enable repos: " + ", ".join(plan["repos"]) + ".")
        if plan["fallbacks"]:
            names = ", ".join(sorted({h for _, h, _ in plan["fallbacks"]}))
            lines.append("Build via fallback: " + names + ".")
        if info["family"] == "gentoo":
            if pkg.portage_config_argv(plan["atom_repos"]):
                lines.append("Write package.accept_keywords/pillbase and package.use/pillbase "
                             "under /etc/portage.")
            if plan["manual"]:
                lines.append("Overlays skipped, install yourself: emerge -av "
                             + " ".join(plan["manual"]) + ".")
            lines.append("emerge compiles from source; this is the long part.")
    if choices["sddm"]:
        lines.append("Install the torii SDDM login theme.")
    if choices["grub"]:
        lines.append("Install the GRUB theme.")
    if choices["brave"]:
        lines.append("Install Brave and set it to follow your wallpaper colors.")
    lines.extend(extras.summary_lines(choices.get("extras", set())))
    if choices["profile"] == "lite":
        if _auto_lite(args, info) and not args.lite:
            lines.append(f"Use the Lite profile, because this PC has {_ram_text()} of memory (--quick picks the normal one).")
        lines.append("Lite: turn off window and pill blur and shadows (Settings > Windows and Pill turn them back on).")
    if _ai_off(info, choices):
        lines.append("Leave the AI features off on this low-spec machine (Settings > AI turns them on).")
    if choices["fish"]:
        lines.append("Set fish as your login shell.")
    if _is_update(info):
        lines.append("Update the Pillbase config; your Settings are kept, other files you edited are copied "
                     "to ~/.local/share/pillbase-update-backup first.")
    else:
        lines.append("Back up and deploy the Pillbase config.")
    return lines


def _is_update(info):
    """
    True when this run lands on top of an earlier Pillbase deploy, spotted by the
    managed marker on the two dirs that always deploy. That flips the messaging
    from "back up and deploy" to "update, your files are kept", since a managed
    replace carries the protected user files across and only copies other edited
    files aside. A deploy that was cut short before its baseline and seeds, on a box
    the pill never ran on, doesn't count: its next run is still the first install.
    """
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state")
    if not any((state / name / f).is_file() for name in ("pillbase", "ricelin")
               for f in ("update.json", "flags.json")):
        return False
    existing = info["existing"]
    return any(existing.get(name, {}).get("managed") for name in ("hypr", "quickshell"))


def seed_wallpapers(dry):
    """
    Give a fresh box a wallpaper to show. Every wallpaper consumer reads
    ~/Pillbase/wallpapers (wallpaper.sh, the picker, the search, the palette), but
    that dir is gitignored and untracked, so a clone ships none: no background, an
    empty picker, the palette never fires. Create the dir plus the downloads
    subfolder and the pillbase cache, and when it holds no images yet, copy the
    tracked starter set in so swww, the picker and the palette all light up.
    Fail-soft like every other step: an OSError comes back as (ok, detail) for
    the report instead of aborting the run.
    """
    home = Path.home()
    wp = home / "Pillbase" / "wallpapers"
    if not wp.exists() and (home / "Ricelin" / "wallpapers").is_dir():
        wp = home / "Ricelin" / "wallpapers"  # from before the rename
    starters = Path(__file__).resolve().parent / "starter-wallpapers"
    if dry:
        print("  would seed wallpapers -> ~/Pillbase/wallpapers")
        return True, ""
    try:
        (wp / "downloads").mkdir(parents=True, exist_ok=True)
        (home / ".cache" / "pillbase").mkdir(parents=True, exist_ok=True)
        exts = (".jpg", ".jpeg", ".png")
        has_image = any(p.is_file() and p.suffix.lower() in exts for p in wp.iterdir())
        if has_image:
            print(f"  wallpapers already present -> {wp}")
            return True, ""
        if not starters.is_dir():
            print(f"  no starter wallpapers to seed at {starters}")
            return True, ""
        seeded = 0
        for src in sorted(starters.iterdir()):
            if src.is_file() and src.suffix.lower() in exts:
                shutil.copy2(src, wp / src.name)
                seeded += 1
        print(f"  seeded {seeded} starter wallpaper(s) -> {wp}")
        return True, ""
    except OSError as exc:
        return False, f"{exc}: seed wallpapers"


def apply_lite(config_root, dry):
    """
    The Lite profile's effects: blur and shadows are the GPU's heaviest work on an old or
    integrated chip. Turns them off in the deployed decoration.lua, the same file and fields
    Settings > Windows edits, so they can be turned back on there, and turns off the pill's
    blur and shadow in flags.json (Settings > Pill). Fail-soft like the other seeds.
    """
    deco = Path(config_root) / "hypr" / "modules" / "decoration.lua"
    flags = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "pillbase" / "flags.json"
    if dry:
        print(f"  would turn off blur and shadows in {deco} and {flags}")
        return True, ""
    try:
        if deco.is_file():
            text = deco.read_text()
            for block in ("shadow", "blur"):
                text = re.sub(r"(\b" + block + r"\s*=\s*\{[^}]*?\benabled\s*=\s*)true\b", r"\1false", text, count=1)
            deco.write_text(text)
        data = json.loads(flags.read_text()) if flags.is_file() else {}
        data["pillBlur"] = False
        data["pillShadow"] = False
        flags.parent.mkdir(parents=True, exist_ok=True)
        flags.write_text(json.dumps(data, indent=2) + "\n")
        return True, ""
    except (OSError, ValueError) as exc:
        return False, f"{exc}: lite effects"


def seed_app_theme(dry):
    """
    Fresh boxes start with GTK apps on the palette; the first palette run at login applies it. A choice
    that is already there, restored from pillbase-personal, stays.
    """
    flags = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "pillbase" / "flags.json"
    if dry:
        print(f"  would turn on the app theme in {flags}")
        return True, ""
    try:
        data = json.loads(flags.read_text()) if flags.is_file() else {}
        data.setdefault("appTheme", True)
        flags.parent.mkdir(parents=True, exist_ok=True)
        flags.write_text(json.dumps(data, indent=2) + "\n")
        return True, ""
    except (OSError, ValueError) as exc:
        return False, f"{exc}: app theme flag"


def _ai_off(info, choices):
    """AI starts off on a fresh Lite or low-memory install. An update never changes what is on."""
    return not _is_update(info) and (choices["profile"] == "lite" or extras.low_spec())


def seed_ai_off(dry):
    """
    Start with Ask AI off; dictation already is until it is turned on in Settings. A choice that is
    already there, restored from pillbase-personal, stays.
    """
    flags = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "pillbase" / "flags.json"
    if dry:
        print(f"  would turn off the AI features in {flags}")
        return True, ""
    try:
        data = json.loads(flags.read_text()) if flags.is_file() else {}
        data.setdefault("askAi", False)
        data.setdefault("dictateEnabled", False)
        flags.parent.mkdir(parents=True, exist_ok=True)
        flags.write_text(json.dumps(data, indent=2) + "\n")
        return True, ""
    except (OSError, ValueError) as exc:
        return False, f"{exc}: AI flags"


def bridge_wallpaper_binary(dry):
    """
    Point the rice's awww binary at swww. The wallpaper scripts call awww and
    awww-daemon (the CachyOS names); the manifest installs the `swww` package,
    which is real awww on CachyOS but plain swww/swww-daemon everywhere else
    (vanilla Arch, Fedora, openSUSE, a Debian source build). On those boxes no
    awww binary exists, so the wallpaper never sets. When awww is missing but
    swww is present, symlink the awww names onto swww in ~/.local/bin. A no-op
    where awww is the real binary. Returns (ok, detail, bridged) so the caller
    folds it into record() and flags the PATH note only when a link was made.
    """
    if dry:
        print("  would bridge: awww -> swww")
        return True, "", False
    if shutil.which("awww"):
        return True, "", False
    swww = shutil.which("swww")
    if not swww:
        return True, "", False
    pairs = [("awww", swww)]
    swww_daemon = shutil.which("swww-daemon")
    if swww_daemon:
        pairs.append(("awww-daemon", swww_daemon))
    bindir = Path.home() / ".local" / "bin"
    try:
        bindir.mkdir(parents=True, exist_ok=True)
        for name, target in pairs:
            link = bindir / name
            if link.is_symlink() or link.exists():
                link.unlink()
            link.symlink_to(target)
    except OSError as exc:
        return False, f"{exc}: bridge awww -> swww", False
    print(f"  bridged: awww -> {swww} (in {bindir})")
    return True, "", True


def link_pillbase_cli(dry):
    """
    Put the `pillbase` control CLI on PATH. The script ships inside the deployed
    config at ~/.config/hypr/scripts/pillbase, so symlink it into ~/.local/bin where
    the wallpaper bridge already lives. Returns (ok, detail, linked) so the caller
    folds it into record() and flags the PATH note only when a fresh link was made.
    """
    target = deploy.CONFIG_ROOT / "hypr" / "scripts" / "pillbase"
    link = Path.home() / ".local" / "bin" / "pillbase"
    if dry:
        print(f"  would link: pillbase -> {target}")
        return True, "", False
    if not target.exists():
        return True, "", False
    try:
        link.parent.mkdir(parents=True, exist_ok=True)
        if link.is_symlink() or link.exists():
            link.unlink()
        link.symlink_to(target)
    except OSError as exc:
        return False, f"{exc}: link pillbase CLI", False
    print(f"  linked: pillbase -> {target}")
    return True, "", True


def _update_engine():
    import importlib.util
    spec = importlib.util.spec_from_file_location(
        "_pillbase_update", deploy.REPO_ROOT / "configs" / "hypr" / "scripts" / "pillbase-update.py")
    engine = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(engine)
    return engine


def link_settings_entry(dry):
    """Link Pillbase Settings into the launcher through the update engine, so updates restore it the same way."""
    engine = _update_engine()
    link = engine.settings_entry_link()
    if dry:
        print(f"  would link: {link.name} -> {deploy.CONFIG_ROOT / 'quickshell/pill/App' / link.name}")
        return True, ""
    try:
        if engine.link_settings_entry(deploy.CONFIG_ROOT):
            print(f"  linked: {link.name} -> {os.readlink(link)}")
    except OSError as exc:
        return False, f"{exc}: link settings launcher entry"
    return True, ""


def seed_brave_gtk(dry):
    """Seed GTK colors into a Brave profile that has never run; an existing profile is left alone since Brave owns it."""
    native = Path.home() / ".config" / "BraveSoftware" / "Brave-Browser"
    flat = Path.home() / ".var" / "app" / "com.brave.Browser" / "config" / "BraveSoftware" / "Brave-Browser"
    if shutil.which("brave"):
        base = native
    elif any((root / "app" / "com.brave.Browser").exists()
             for root in (Path("/var/lib/flatpak"), Path.home() / ".local" / "share" / "flatpak")):
        base = flat
    else:
        return True, "", True
    if dry:
        print(f"  would point Brave at GTK colors in {base}")
        return True, "", True
    if base.exists():
        return True, "", False
    try:
        (base / "Default").mkdir(parents=True)
        (base / "Default" / "Preferences").write_text(
            json.dumps({"extensions": {"theme": {"system_theme": 1}}}) + "\n")
    except OSError as exc:
        return False, f"{exc}: seed Brave preferences", False
    print(f"  pointed Brave at GTK colors in {base}")
    return True, "", True


def _update_remote(repo):
    """
    The repo this checkout came from, for the updater to follow, or "" for its default. Only one that holds
    the installed commit on its main branch counts, so unpushed work or another project's remote never does,
    and only an address that works without a login (or the one PILLBASE_REPO names).
    """
    def git(*args):
        return subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True)

    url = git("remote", "get-url", "origin").stdout.strip()
    plain = url.startswith("https://") and "@" not in url
    if not url or not (plain or url == os.environ.get("PILLBASE_REPO")):
        return ""
    if url.removesuffix("/").removesuffix(".git") == _update_engine().DEFAULT_REMOTE.removesuffix(".git"):
        return ""
    return url if git("merge-base", "--is-ancestor", "HEAD", "origin/main").returncode == 0 else ""


def _seed_update_baseline(source, config_root, dry, kept=()):
    """
    Hand the in-app updater the commit just installed, so its first check counts new
    commits from here instead of treating a fresh box as already up to date. Without
    it the updater has no synced sha to count from and reports a box that is really
    several commits back as current, with no way to ever reach an apply.

    Best effort: only the git-clone install path (the real curl-bash flow) has a sha
    to record, so a tarball or dev run with no checkout is simply skipped. The engine
    itself ignores a box that updates through plain git. On a re-install, kept names
    the protected files deploy left alone; those keep their own merge base. Returns
    (ok, detail); a failed
    baseline means the updater would report a stale box as current forever, so the
    caller surfaces it instead of letting it vanish.
    """
    if dry:
        return True, ""
    repo = Path(source).resolve().parent
    try:
        head = subprocess.run(
            ["git", "-C", str(repo), "rev-parse", "HEAD"],
            capture_output=True, text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return True, ""
    engine = Path(config_root) / "hypr" / "scripts" / "pillbase-update.py"
    if not head or not engine.exists():
        return True, ""
    argv = [sys.executable, str(engine), "baseline", "--sha", head,
            "--config-root", str(config_root), "--kept", ",".join(kept)]
    remote = _update_remote(repo)
    if remote:
        argv += ["--remote", remote]
    try:
        result = subprocess.run(argv, capture_output=True, text=True)
    except OSError as exc:
        return False, str(exc)
    if result.returncode != 0:
        return False, (result.stderr or result.stdout or "").strip() or "baseline failed"
    return True, ""


def _report(plan, failures, notes, info, choices, args, do_pkgs, dry, lost, configs_ok):
    """
    The closing report: a package tally, the next steps, and anything still owed. lost holds the ids of the
    planned packages that did not land; a required one, or the configs, makes the title say so.
    """
    tally = None
    if do_pkgs:
        parts = []
        landed = [name for name in plan["native"] + plan["aur"] if plan["ids"][name] not in lost]
        built = [fid for fid, _, _ in plan["fallbacks"] if fid not in lost]
        if landed:
            parts.append(f"{len(landed)} new")
        if built:
            parts.append(f"{len(built)} built")
        if plan["skipped"]:
            parts.append(f"{len(plan['skipped'])} already here")
        if lost:
            parts.append(f"{len(lost)} missing")
        if parts:
            tally = ("would add " if dry else "") + " · ".join(parts)

    missing = sorted(lost & plan["required"]) + ([] if configs_ok else ["the configs"])
    steps = []
    if missing:
        steps.append(("run this again", "safe: skips what is installed, keeps your settings"))
    if dry:
        steps.append(("dry run", "nothing changed, a real run ends like this"))
    steps.append(("log back in", "fish and the input group need a fresh session"))
    openrc_done = info["init"] == "openrc" and choices["services"]
    if info["init"] != "systemd" and not openrc_done and do_pkgs:
        steps.append(("enable services", "NetworkManager and bluetooth via your init"))
    if do_pkgs or shutil.which("Hyprland"):
        steps.append(("start Hyprland", "from a TTY"))
    else:
        steps.append(("install Hyprland", "packages were skipped, the rice needs it"))
    steps.append(("open the launcher", "Super+Space; keybinds live in Settings"))
    steps.append(("pick a wallpaper", "Super+C to swap or grab more"))

    attention = []
    for step, _detail, hint in failures:
        cmd = hint[len("Run: "):] if hint.startswith("Run: ") else hint
        attention.append((step, cmd))

    title = "Dry run complete" if dry else "Pillbase is in"
    if missing:
        title = f"Pillbase is not complete, {len(missing)} required part{'' if len(missing) == 1 else 's'} missing"
        attention.append(("Still missing", ", ".join(missing)))
        # --reinstall, or install.sh stops at the configs that are already there
        attention.append(("Run this again", f"sh {shlex.quote(str(Path(__file__).resolve().parent.parent / 'install.sh'))} --reinstall"))
    tui.closing(title, tally, steps, attention, notes or None)


def run(args):
    """Walk the whole install flow and return an exit code."""
    dry = args.dry_run
    manifest = distro.load_manifest()
    info = detect()
    family_ok = info["family"] in distro.FAMILIES
    do_pkgs = not args.no_deps and family_ok and not info["immutable"]

    tui.banner()
    helper = info["aur_helper"]
    if helper:
        helper_label = helper
    elif info["family"] == "arch":
        helper_label = "Will install yay"
    else:
        helper_label = "Not needed"
    has_config = any(v["exists"] for v in info["existing"].values())
    if _is_update(info):
        config_label = "Pillbase (this run updates it, your Settings are kept)"
    elif has_config:
        config_label = "Found (backed up before anything is replaced)"
    else:
        config_label = "Fresh machine"
    tui.detected([
        ("OS", info["pretty"], True),
        ("Session", info["compositor"], True),
        ("Packages", info["pm"], True),
        ("AUR helper", helper_label, True),
        ("Configs", config_label, True),
    ])

    # An unsupported family (Gentoo, Void, ...) gets a loud gate up front, not a
    # quiet mid-run info line: nothing installs there, so the rice will miss its
    # dependencies unless the user provides them. Same gate for a read-only-root
    # box like SteamOS, where the package manager cannot write the system at all.
    if not args.no_deps and not do_pkgs:
        if info["immutable"]:
            why = "This system has a read-only root, so no packages can be installed."
        else:
            why = (f"{info['pretty']} is not a supported distro family "
                   "(arch, debian, fedora, suse or gentoo), so no packages will be installed.")
        warn = [why,
                "Only the configs will be deployed. The rice needs Hyprland, "
                "quickshell and its other dependencies installed by hand, "
                "at your own risk."]
        if args.quickstart:
            tui.info(warn)
        else:
            try:
                if not tui.confirm("Unsupported system", warn + ["Continue anyway?"]):
                    tui.outro("Cancelled")
                    return 0
            except RuntimeError:
                tui.info(warn)

    if args.quickstart:
        choices = _default_choices(args, info, manifest)
    else:
        try:
            choices = _wizard(args, info, manifest)
        except RuntimeError:
            tui.info(["No controlling terminal, taking the Quick defaults."])
            choices = _default_choices(args, info, manifest)

    distro.ROOT = choices["root_cmd"]
    plan = _build_plan(manifest, info, choices)

    summary = _summary_lines(info, choices, plan, args, do_pkgs)
    if args.quickstart:
        tui.info(summary)
    else:
        try:
            if not tui.confirm("Ready", summary):
                tui.outro("Cancelled")
                return 0
        except RuntimeError:
            tui.info(summary)

    # Settled now: restoring settings and the seeds change what these look at.
    update, ai_off = _is_update(info), _ai_off(info, choices)
    failures, notes = [], []
    lost = set()  # ids of planned packages that did not land

    def record(ok, detail, step, hint):
        if not ok:
            failures.append((step, detail, hint))

    # the AUR helper's builds read these: as many jobs as the free memory allows
    build_conf = tempfile.TemporaryDirectory(prefix="pillbase-build-")
    limit = extras.build_limit
    os.environ.update(limit.build_env(limit.jobs(), limit.small(), build_conf.name))

    needs_sudo = (do_pkgs or choices["sddm"] or choices.get("grub")
                  or choices["fish"] or choices["brave"] or choices["extras"]) and not dry
    keepalive_stop = sudo_keepalive() if needs_sudo else None
    try:
        if do_pkgs:
            family = info["family"]

            # a. refresh the package index first so a stale list never sinks the run.
            ok, detail = _run(pkg.refresh_argv(family), dry)
            record(ok, detail, "Refresh package index",
                   "Update the package list yourself, then re-run.")

            # b. bootstrap an AUR helper on Arch when one is wanted but missing.
            if family == "arch" and choices["aur_choice"] != "none" and pkg.aur_helper() is None:
                for step_argv in pkg.ensure_aur_helper_steps():
                    ok, detail = _run(step_argv, dry)
                    record(ok, detail, "Bootstrap yay",
                           "Install yay or paru by hand, then re-run.")
                    if not ok:
                        break

            # c. enable any extra repos the native packages need.
            for repo in plan["repos"]:
                for argv in pkg.enable_repo_argv(repo, family):
                    ok, detail = _run(pkg.privileged(argv, family), dry)
                    record(ok, detail, f"Enable repo {repo}",
                           "Enable the repo by hand, then re-run.")

            # c2. gentoo: the per-atom keyword and USE lines, in files of our own.
            if family == "gentoo":
                for argv in pkg.portage_config_argv(plan["atom_repos"]):
                    ok, detail = _run(pkg.privileged(argv, family), dry)
                    record(ok, detail, "Write portage overrides",
                           "Make sure /etc/portage/package.accept_keywords and package.use "
                           "are directories, then re-run.")
            if plan["manual"]:
                notes.append("Overlays skipped, these need one: emerge -av "
                             + " ".join(plan["manual"]))

            # d. the native batch, one install, sudo-wrapped. If the whole
            #    transaction aborts on a single bad name, retry each package
            #    alone so one failure never loses the family's core set.
            if plan["native"]:
                batch = pkg.install_argv(plan["native"], family)
                if family == "fedora":
                    batch = [*batch, "--skip-broken"]
                ok, detail = _run(pkg.privileged(batch, family), dry)
                left = [] if ok else plan["native"]
                if ok and family == "fedora" and not dry:
                    # --skip-broken leaves packages out and still calls it a success
                    left = [name for name in plan["native"] if not pkg.rpm_provided(name)]
                for name in left:
                    argv = pkg.privileged(pkg.install_argv([name], family), family)
                    ok, detail = _run(argv, dry)
                    if not ok:
                        lost.add(plan["ids"][name])
                    if not ok and name in plan["optional_native"]:
                        notes.append(f"Optional package {name} did not install, skipped.")
                        continue
                    record(ok, detail, f"Install {name}",
                           "Install this one package by hand, then re-run.")

            # e. the AUR batch, unwrapped, the helper escalates itself. Same
            #    per-package retry on a batch abort.
            if plan["aur"] and not dry and pkg.aur_helper() is None:
                lost.update(plan["ids"][name] for name in plan["aur"])
                notes.append("AUR packages skipped, there is no helper to build them: "
                             + " ".join(plan["aur"]))
            elif plan["aur"]:
                argv = _aur_install_argv(plan["aur"], family, choices["aur_choice"])
                ok, detail = _run(argv, dry)
                if ok or dry:
                    record(ok, detail, "Install AUR packages",
                           "Build the AUR packages with your helper, then re-run.")
                else:
                    for name in plan["aur"]:
                        one = _aur_install_argv([name], family, choices["aur_choice"])
                        ok, detail = _run(one, dry)
                        if not ok:
                            lost.add(plan["ids"][name])
                        record(ok, detail, f"Install AUR {name}",
                               "Build this AUR package by hand, then re-run.")

            # f. the fallbacks, each handler's steps in order. A failed step ends
            #    that fallback: later steps build on it, and one attention entry
            #    per package beats a doubled failure label.
            for fid, handler, pkgdict in plan["fallbacks"]:
                for step in fallbacks.steps_for(handler, pkgdict, family):
                    if step.get("compiles"):
                        ok, detail = _limited(step["shell"], dry)
                    elif "run" in step:
                        ok, detail = _run(step["run"], dry)
                    else:
                        ok, detail = _shell(step["shell"], dry)
                    if not ok:
                        record(ok, detail, f"Fallback {fid} ({handler})",
                               "Follow the project's own install steps for this one.")
                        lost.add(fid)
                        break

            # g. wire up uinput on every family, the dotool handler's last steps.
            #    Skipped only when the dotool fallback already ran them (off Arch),
            #    so uinput ends up set up everywhere with no double work.
            dotool_fb = any(handler == "dotool" for _, handler, _ in plan["fallbacks"])
            if "dotool" in lost:
                notes.append("dotool did not install, so its uinput setup was left for the next run.")
            elif not dotool_fb:
                for step in fallbacks.steps_for("dotool", {"id": "dotool"}, family)[4:]:
                    if "run" in step:
                        ok, detail = _run(step["run"], dry)
                    else:
                        ok, detail = _shell(step["shell"], dry)
                    record(ok, detail, "Set up uinput",
                           "Add yourself to the input group and reload udev by hand.")

            # h. services: enable on systemd, print the manual commands otherwise.
            #    One whose package did not land has nothing to enable.
            no_service = {name for name, pid in (("NetworkManager", "networkmanager"), ("bluetooth", "bluez"))
                          if pid in lost}
            for name in sorted(no_service):
                notes.append(f"{name} did not install, so its service was not enabled.")
            if info["init"] == "systemd":
                if _active("systemd-networkd") or _active("iwd"):
                    notes.append("Another network manager is active, left NetworkManager "
                                 "alone. The Link surface wants NetworkManager.")
                elif "NetworkManager" not in no_service:
                    ok, detail = _run(
                        [distro.ROOT, "systemctl", "enable", "--now", "NetworkManager.service"], dry)
                    record(ok, detail, "Enable NetworkManager",
                           "Enable NetworkManager.service yourself.")
                if "bluetooth" not in no_service:
                    ok, detail = _run(
                        [distro.ROOT, "systemctl", "enable", "--now", "bluetooth.service"], dry)
                    record(ok, detail, "Enable bluetooth", "Enable bluetooth.service yourself.")
                if shutil.which("hyprsunset"):
                    ok, detail = _run(
                        ["systemctl", "--user", "enable", "--now", "hyprsunset.service"], dry)
                    record(ok, detail, "Enable night light",
                           "Run: systemctl --user enable --now hyprsunset.service")
                else:
                    notes.append("hyprsunset is not installed, night light left off. "
                                 "Install it and run: systemctl --user enable --now hyprsunset.service")
            elif info["init"] == "openrc" and choices["services"]:
                for name in ("NetworkManager", "bluetooth"):
                    if name in no_service:
                        continue
                    ok, detail = _shell(_openrc_service_shell(name), dry)
                    record(ok, detail, f"Enable {name}", f"Enable {name} with rc-update yourself.")
            else:
                notes.extend(_service_note(info["init"]))

        # i. bridge the wallpaper binary onto swww when the rice's awww name is
        #    missing, so the background sets on every family, not just CachyOS.
        ok, detail, bridged = bridge_wallpaper_binary(dry)
        record(ok, detail, "Bridge wallpaper binary",
               "Symlink ~/.local/bin/awww to $(command -v swww) yourself.")
        if bridged:
            notes.append("Linked awww to swww in ~/.local/bin. Make sure "
                         "~/.local/bin is on PATH so the wallpaper script finds it.")

        # j. fish as the login shell, kept even with --no-deps. Never chsh onto a
        #    binary that is not there: root's chsh skips the shell validation, so
        #    a missing fish would land in /etc/passwd and break every login.
        if choices["fish"]:
            fishbin = shutil.which("fish")
            if fishbin:
                # chsh prompts for the login password through PAM, which a piped
                # `curl | bash` run has no terminal for, so it always failed. Set
                # it as root instead; the sudo timestamp is already warm.
                ok, detail = _run([distro.ROOT, "chsh", "-s", fishbin, getpass.getuser()], dry)
                record(ok, detail, "Set fish as login shell",
                       "Run: chsh -s $(command -v fish)")
            elif dry:
                print("  would set fish as login shell (once fish is installed)")
            else:
                record(False, "fish is not installed, login shell left unchanged",
                       "Set fish as login shell",
                       "Install fish, then run: chsh -s $(command -v fish)")

        # k. deploy the configs and make them portable. A copytree or write
        #    that hits an OSError mid-iteration is recorded and stepped past,
        #    so a real run still finishes with a report instead of a traceback.
        saved_edits, kept, deployed, portable = [], [], False, False
        try:
            if not dry:
                subprocess.run(["sh", str(Path(args.source) / "hypr" / "scripts" / "migrate-names.sh")])
                if not update:  # left by an install that was removed since
                    _update_engine().manifest_path().unlink(missing_ok=True)
            for action in deploy.deploy(src=args.source, config_root=deploy.CONFIG_ROOT,
                                        apply=not dry):
                if action["action"] == "skip":
                    print(f"  deploy skip: {action['item']} ({action.get('reason', '')})")
                    continue
                head = "would deploy" if dry else "deployed"
                extra = f" (backup {action['backup']})" if action.get("backup") else ""
                kept += action.get("preserved", [])
                if action.get("preserved"):
                    extra += f" (kept {len(action['preserved'])} user files)"
                print(f"  {head}: {action['item']} -> {action['dest']}{extra}")
                if action.get("saved"):
                    saved_edits.append(action)
            deployed = True
            if saved_edits:
                notes.append(f"Copied {sum(a['saved'] for a in saved_edits)} files that this run changed to "
                             f"{saved_edits[0]['saved_to']}, in case you had edited them.")
        except OSError as exc:
            record(False, str(exc), "Deploy configs",
                   "Check ~/.config permissions and re-run the installer.")
        try:
            for action in deploy.neutralize(config_root=deploy.CONFIG_ROOT, apply=not dry,
                                            src=args.source):
                head = "would neutralize" if dry else "neutralized"
                print(f"  {head}: {action['step']}")
            portable = True
        except OSError as exc:
            record(False, str(exc), "Neutralize configs",
                   "Check ~/.config permissions and re-run the installer.")

        # k1. your own settings from a private pillbase-personal repo, before the seeds below
        #     can create their own copies.
        if "settings" in choices["extras"]:
            ok, detail, restored = extras.restore_personal(deploy.CONFIG_ROOT, lambda cmd: _shell(cmd, dry), dry)
            record(ok, detail, "Restore settings",
                   "Clone your pillbase-personal repo and copy its files in by hand.")
            if restored:
                notes.append(f"Restored {len(restored)} files from your pillbase-personal repo.")
            elif detail:
                notes.append("Restore my settings: " + detail + ", skipped.")

        # k2. put the pillbase control CLI on PATH now that the script is deployed.
        ok, detail, linked = link_pillbase_cli(dry)
        record(ok, detail, "Link pillbase CLI",
               "Symlink ~/.local/bin/pillbase to ~/.config/hypr/scripts/pillbase yourself.")
        if linked:
            notes.append("Linked the pillbase CLI into ~/.local/bin. With it on PATH "
                         "you can run: pillbase status, pillbase restart, pillbase update.")

        ok, detail = link_settings_entry(dry)
        record(ok, detail, "Link the settings launcher entry",
               "Symlink ~/.local/share/applications/pillbase-settings.desktop to "
               "~/.config/quickshell/pill/App/pillbase-settings.desktop yourself.")

        # l. seed a starter wallpaper so the first boot has a background, a
        #    populated picker and a palette to render.
        ok, detail = seed_wallpapers(dry)
        record(ok, detail, "Seed wallpapers",
               "Copy any image into ~/Pillbase/wallpapers yourself.")
        if not update:
            ok, detail = seed_app_theme(dry)
            record(ok, detail, "Turn on the app theme",
                   "Turn on App theme in Settings > Appearance.")
        if ai_off:
            ok, detail = seed_ai_off(dry)
            record(ok, detail, "Turn off the AI features", "Turn them off in Settings > AI.")
        if choices["profile"] == "lite":
            ok, detail = apply_lite(deploy.CONFIG_ROOT, dry)
            record(ok, detail, "Turn off blur and shadows (Lite)",
                   "Turn off Blur and Shadow in Settings > Windows and Settings > Pill.")

        # l2. the install is whole from here on, so record its version before the slow extras:
        #     stopping during those must not leave a box the updater can't place. After a failed
        #     deploy there is nothing to record, and the updater offers to complete it.
        if deployed:
            ok, detail = _seed_update_baseline(args.source, deploy.CONFIG_ROOT, dry, kept)
            record(ok, detail, "Seed update baseline",
                   "Open Settings > Updates once; the first apply sets it up.")

        # l3. the extras that need the deployed configs, with their large downloads and builds.
        extras.install_packages(choices["extras"], deploy.CONFIG_ROOT, distro.ROOT, lambda cmd: _shell(cmd, dry), record)
        if "spotify" in choices["extras"]:
            extras.spotify_theming(deploy.CONFIG_ROOT, lambda argv: _run(argv, dry),
                                   lambda cmd: _shell(cmd, dry), distro.ROOT, record, notes, dry)
        if "dictation" in choices["extras"]:
            extras.dictation_setup(deploy.CONFIG_ROOT, lambda cmd: _shell(cmd, dry), record, notes, dry)

        # m. themes.
        if choices["sddm"]:
            sddm_installer = os.path.join(args.source, "sddm", "themes", "torii", "install.sh")
            if os.path.isfile(sddm_installer):
                ok, detail = _run(["sh", sddm_installer], dry, env={"SUDO": distro.ROOT})
                record(ok, detail, "Install SDDM theme",
                       "Run the SDDM theme installer by hand.")
            else:
                notes.append(f"SDDM installer not found at {sddm_installer}, skipped.")
        if choices["grub"] and info["bootloader"] == "grub":
            for action in grub_theme.apply(args.source, dry):
                if dry:
                    printable = " ".join(shlex.quote(a) for a in action["cmd"])
                    print(f"  would run: {printable}")
                else:
                    record(action["ok"], action["detail"], "Install GRUB theme",
                           "Run the GRUB theme steps by hand.")

        # n. optional Brave: install it through the same resolve/fallback path the
        #    core packages use (arch -> AUR brave-bin, off arch -> Flathub), then
        #    point a never-run profile at the GTK theme so it follows the app theme.
        if choices["brave"]:
            if do_pkgs:
                family = info["family"]
                brave_pkg = next(
                    (p for p in manifest["packages"] if p["id"] == "brave"), None)
                if brave_pkg is None:
                    action, target = "skip", None
                else:
                    action, target = distro.resolve(brave_pkg, family, choices["aur_choice"])
                if action == "skip":
                    notes.append("No Brave package for this distro, skipped the install.")
                elif action == "fallback":
                    for step in fallbacks.steps_for(target, brave_pkg, family):
                        if "run" in step:
                            ok, detail = _run(step["run"], dry)
                        else:
                            ok, detail = _shell(step["shell"], dry)
                        record(ok, detail, "Install Brave",
                               "Install Brave by hand.")
                        if not ok:
                            break
                elif pkg.is_installed(target, family):
                    notes.append("Brave is already installed.")
                elif distro.is_aur(brave_pkg, family):
                    ok, detail = _run(
                        _aur_install_argv([target], family, choices["aur_choice"]), dry)
                    record(ok, detail, "Install Brave",
                           "Install Brave by hand.")
                else:
                    argv = pkg.privileged(pkg.install_argv([target], family), family)
                    ok, detail = _run(argv, dry)
                    record(ok, detail, "Install Brave",
                           "Install Brave by hand.")
            else:
                notes.append("Skipped the Brave install.")
            ok, detail, seeded = seed_brave_gtk(dry)
            record(ok, detail, "Set Brave to GTK colors",
                   "In brave://settings/appearance click Use GTK.")
            if ok and not seeded:
                notes.append("Brave already has a profile, so switch it yourself: "
                             "brave://settings/appearance, Use GTK, colors Same as Linux.")
    finally:
        build_conf.cleanup()
        if keepalive_stop:
            keepalive_stop()

    _report(plan, failures, notes, info, choices, args, do_pkgs, dry, lost, deployed and portable)
    return 0


def run_uninstall(args):
    """
    Remove every Pillbase-managed config and put the pre-install backups back.
    Packages stay; only the deployed files go. Confirms interactively before
    touching anything, and refuses to run headless, since a piped one-liner
    should never be able to wipe a config unattended.
    """
    dry = args.dry_run
    tui.banner()
    plan = deploy.uninstall(config_root=deploy.CONFIG_ROOT, apply=False)
    removals = [a for a in plan if a["action"] == "remove"]
    if not removals:
        tui.info(["Nothing Pillbase-managed found in ~/.config, nothing to remove."])
        tui.outro("Done")
        return 0

    lines = []
    for a in removals:
        line = f"Move {a['dest']} out"
        if a["restored"]:
            line += f", restore your backup from {a['restored']}"
        lines.append(line)
    portage_files = [f for f in pkg.portage_config_files() if os.path.exists(f)]
    for f in portage_files:
        lines.append(f"Remove {f} (needs root)")
    spotify_hook = extras.has_spotify_hook()
    if spotify_hook:
        lines.append(f"Remove {extras.SPOTIFY_HOOK} and give /opt/spotify back to root (needs root)")
    lines.append("Nothing is deleted: it all goes to a pillbase-removed folder in "
                 f"{deploy.CONFIG_ROOT}, your own files and edits included.")
    lines.append("Installed packages are not touched.")

    if dry:
        tui.info(lines)
        tui.outro("Dry run complete")
        return 0
    try:
        if not tui.confirm("Remove Pillbase", lines):
            tui.outro("Cancelled")
            return 0
    except RuntimeError:
        tui.info(["No controlling terminal; run the uninstall from a real "
                  "terminal so it can confirm first."])
        return 1

    wallcolors = Path(deploy.CONFIG_ROOT) / "hypr" / "scripts" / "wallcolors.py"
    if wallcolors.is_file():
        _run(["python3", str(wallcolors), "--apps", "off"], dry)
    for a in deploy.uninstall(config_root=deploy.CONFIG_ROOT, apply=True):
        if a["action"] == "remove":
            tail = f" (restored {a['restored']})" if a["restored"] else ""
            print(f"  moved: {a['dest']} -> {a['kept']}{tail}")

    for f in portage_files:
        ok, _ = _run([_root_cmd(), "rm", "-f", f], dry)
        print(f"  removed: {f}" if ok else f"  could not remove {f}, delete it yourself")
    if spotify_hook:
        ok, _ = _run([_root_cmd(), "rm", "-f", extras.SPOTIFY_HOOK], dry)
        print(f"  removed: {extras.SPOTIFY_HOOK}" if ok
              else f"  could not remove {extras.SPOTIFY_HOOK}, delete it yourself")
        if os.path.isdir("/opt/spotify"):
            ok, _ = _run([_root_cmd(), "sh", "-c", extras.SPOTIFY_GIVE_BACK], dry)
            print("  /opt/spotify belongs to root again" if ok
                  else "  could not give /opt/spotify back to root: reinstall the spotify package")

    for link in (Path.home() / ".local" / "bin" / "pillbase", Path.home() / ".local" / "bin" / "ricelin", _update_engine().settings_entry_link()):
        if link.is_symlink():
            try:
                link.unlink()
                print(f"  removed: {link}")
            except OSError:
                pass
    tui.info(["The repo clone in ~/.local/share/pillbase and your wallpapers in "
              "~/Pillbase are left for you to delete."])
    tui.outro("Pillbase removed")
    return 0


def _config_home_problem():
    """Why this box can't take Pillbase, or "": the pill, hyprland.lua and the updater only look in ~/.config."""
    home = os.environ.get("XDG_CONFIG_HOME")
    default = Path.home() / ".config"
    if not home or os.path.realpath(home) == os.path.realpath(default):
        return ""
    return (f"XDG_CONFIG_HOME is set to {home}, but Pillbase only works from {default}. Nothing was changed. "
            "Unset XDG_CONFIG_HOME (or make ~/.config a link to that folder) and run the installer again.")


def main():
    parser = argparse.ArgumentParser(
        description="Install Pillbase (a fork of the Ricelin Hyprland rice) across distro families.")
    parser.add_argument("--dry-run", action="store_true",
                        help="Walk the whole flow and change nothing")
    parser.add_argument("--quickstart", action="store_true",
                        help="Skip the wizard, take the Quick-profile defaults")
    parser.add_argument("--source", default=str(deploy.CONFIGS),
                        help="The repo configs directory to deploy from")
    parser.add_argument("--full", action="store_true",
                        help="Preselect the Full profile")
    parser.add_argument("--quick", action="store_true",
                        help="Preselect the Quick profile, also on a PC with under 8 GB of memory, which otherwise gets Lite")
    parser.add_argument("--lite", action="store_true",
                        help="Preselect the Lite profile for older or low-memory PCs (AI features, "
                             "blur and shadows off); the default under 8 GB of memory")
    parser.add_argument("--engine", action="store_true",
                        help="Preselect the live wallpaper engine and the Workshop helper (Arch only)")
    parser.add_argument("--sddm", action="store_true",
                        help="Preselect the torii SDDM login theme")
    parser.add_argument("--brave", action="store_true",
                        help="Preselect Brave, set to follow the app theme")
    parser.add_argument("--no-deps", action="store_true",
                        help="Skip the package step, only deploy the configs")
    parser.add_argument("--no-extras", action="store_true",
                        help="Skip the Pillbase extras (engine, Workshop helper, Spotify theming, settings)")
    # install.sh reads --reinstall to skip its already-installed gate, then forwards "$@" here.
    parser.add_argument("--reinstall", action="store_true",
                        help="Run the full install over an existing install")
    parser.add_argument("--uninstall", action="store_true",
                        help="Remove the deployed configs and restore the backups")
    args = parser.parse_args()
    if args.lite + args.full + args.quick > 1:
        parser.error("--quick, --lite and --full pick different profiles, use one")
    try:
        if args.uninstall:
            return run_uninstall(args)
        problem = _config_home_problem()
        if problem:
            print(f"pillbase: {problem}", file=sys.stderr)
            return 1
        return run(args)
    except KeyboardInterrupt:
        tui.outro("Cancelled")
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
