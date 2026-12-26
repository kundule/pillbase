#!/usr/bin/env python3
"""Uses the pill and Settings like a person would, on a screen nobody sees.

    test_pill_ui.py [--out DIR] [--list] [CHECK ...]

Everything runs in a bubblewrap sandbox: its own home, processes, message bus and sound server, no network, and
no way to reach the real monitors, keyboard or session. Inside, KWin draws a virtual screen that is never shown,
the real Hyprland runs on it with Pillbase's own config, and the pill starts as on a first login. Checks move a
mouse, type, and ask the pill what it shows through an IPC door that only this copy has.

Without a name every check runs, in order. Pictures go to --out; a failing check always leaves one there.
Prints "skipped" when a needed program is missing. Not covered: HDR, tearing, the live wallpaper and the lock.
"""

import argparse
import glob
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
NEEDS = ("bwrap", "kwin_wayland", "Hyprland", "hyprctl", "qs", "dbus-run-session", "grim", "git")
HOME, RUN = "/home/tester", "/run/tester"
CHECKS = []

# What the pill logs on any machine without a system bus or network, word for word, so that anything else counts.
EXPECTED = re.compile(r"quickshell\.(service\.upower|network\.networkmanager|bluetooth|service\.powerprofiles): Could not connect to DBus\."
                      r"|quickshell\.network: Network will not work\. Could not find an available backend\."
                      # a pinned screenshot's own `closed` signal, harmless so far
                      r"|qt\.qml\.invalidOverride: \S*/PinShot\.qml:\d+:\d+: Duplicate signal name")


def check(fn):
    CHECKS.append(fn)
    return fn


class Failed(Exception):
    pass


# what a check may raise when the pill misbehaves or dies
TROUBLE = (Failed, IndexError, KeyError, ValueError, OSError, subprocess.SubprocessError)


def need(ok, what):
    if not ok:
        raise Failed(what)


# ---------------------------------------------------------------- outside

def outside(args):
    missing = [n for n in NEEDS if not shutil.which(n)]
    nodes = sorted(glob.glob("/dev/dri/renderD*"))
    if missing or not nodes:
        print("skipped, missing " + (", ".join(missing) or "a graphics device"))
        return 0
    out = os.path.abspath(args.out or tempfile.mkdtemp(prefix="pill-ui-"))
    os.makedirs(out, exist_ok=True)
    for c in CHECKS:  # what a failure left in an earlier run would mislead
        for old in glob.glob(os.path.join(glob.escape(out), "FAIL-%s.*" % c.__name__)):
            os.remove(old)
    # listed out here: a git worktree's .git points outside the sandbox
    with open(os.path.join(out, "files.txt"), "w") as f:
        subprocess.run(["git", "-C", REPO, "ls-files", "-co", "--exclude-standard", "configs/hypr", "configs/quickshell"], stdout=f, check=True)
    cmd = ["bwrap", "--ro-bind", "/", "/", "--tmpfs", "/home", "--tmpfs", "/run", "--tmpfs", "/tmp", "--tmpfs", "/var/tmp",
           "--dev", "/dev", "--proc", "/proc", "--unshare-pid", "--unshare-net", "--unshare-ipc", "--die-with-parent", "--new-session",
           "--ro-bind", REPO, "/run/pillbase", "--bind", out, "/run/out", "--perms", "0700", "--dir", RUN]
    for node in nodes:
        cmd += ["--dev-bind", node, node]
    # a seat that cannot be opened: Hyprland must never find the real monitors
    env = {"PATH": "/usr/local/bin:/usr/bin:/bin", "LANG": "C.UTF-8", "TZ": "UTC", "USER": "tester", "HOME": HOME, "XDG_RUNTIME_DIR": RUN,
           "LIBSEAT_BACKEND": "seatd", "SEATD_SOCK": "/nonexistent", "PYTHONDONTWRITEBYTECODE": "1"}
    cmd.append("--clearenv")
    for k, v in env.items():
        cmd += ["--setenv", k, v]
    cmd += ["dbus-run-session", "--", sys.executable, "/run/pillbase/configs/hypr/scripts/" + os.path.basename(__file__), "--inside"] + args.names
    log = os.path.join(out, "session.log")  # the message bus and whatever it starts talk a lot
    try:
        with open(log, "w") as f:
            code = subprocess.run(cmd, timeout=args.timeout, stderr=f).returncode
    except subprocess.TimeoutExpired:
        print("FAIL, still running after %d s" % args.timeout)
        code = 1
    if code:
        print("".join(line for line in open(log) if line.startswith("bwrap:")), end="")
    if code or args.out:
        print("pictures and logs: " + out)
    else:
        shutil.rmtree(out)
    return code


# ----------------------------------------------------------------- inside

class Wayland:
    """A connection of our own to Hyprland, for input devices it has no command for."""

    def __init__(self, display, manager):
        self.wl = socket.socket(socket.AF_UNIX)
        self.wl.settimeout(5)
        self.wl.connect(os.path.join(RUN, display))
        self.last_id = 1
        self.registry = self.new_id()
        self.request(1, 1, "u", self.registry)
        self.names = {}
        for sender, opcode, data in self.roundtrip():
            if sender == self.registry and opcode == 0:
                name, size = struct.unpack("=II", data[:8])
                self.names[data[8:7 + size].decode()] = name
        self.manager = self.bind(manager)

    def bind(self, interface):
        need(interface in self.names, "Hyprland offers no " + interface)
        new = self.new_id()
        self.request(self.registry, 0, "usuu", self.names[interface], interface, 1, new)
        return new

    def new_id(self):
        self.last_id += 1
        return self.last_id

    def request(self, target, opcode, kinds="", *values, fd=None):
        data = b""
        for kind, value in zip(kinds, values):
            if kind == "s":
                raw = value.encode() + b"\0"
                data += struct.pack("=I", len(raw)) + raw.ljust((len(raw) + 3) // 4 * 4, b"\0")
            else:
                data += struct.pack("=i" if kind == "i" else "=I", value)
        message = struct.pack("=IHH", target, opcode, 8 + len(data)) + data
        if fd is None:
            self.wl.sendall(message)
        else:
            socket.send_fds(self.wl, [message], [fd])

    def read(self, size):
        data = b""
        while len(data) < size:
            part = self.wl.recv(size - len(data))
            need(part, "Hyprland closed an input device's connection")
            data += part
        return data

    def roundtrip(self):
        done = self.new_id()
        self.request(1, 0, "u", done)
        events = []
        while True:
            sender, opcode, size = struct.unpack("=IHH", self.read(8))
            data = self.read(size - 8)
            if sender == done:
                return events
            need((sender, opcode) != (1, 0), "Wayland error: %r" % data)
            events.append((sender, opcode, data))

    def now(self):
        return int(time.monotonic() * 1000) % 2**32


class Mouse(Wayland):
    """wlr-virtual-pointer."""

    def __init__(self, display):
        super().__init__(display, "zwlr_virtual_pointer_manager_v1")
        self.pointer = self.new_id()
        self.request(self.manager, 0, "uu", 0, self.pointer)
        self.roundtrip()

    def nudge(self):
        """One pixel to the right."""
        self.request(self.pointer, 0, "uii", self.now(), 256, 0)
        self.frame()

    def button(self, down, code=0x110):
        self.request(self.pointer, 2, "uuu", self.now(), code, int(down))
        self.frame()

    def wheel(self, notches):
        """Down is positive. One notch is 15 units of the protocol's fixed point."""
        self.request(self.pointer, 5, "u", 0)
        self.request(self.pointer, 7, "uuii", self.now(), 0, int(notches * 15 * 256), int(notches))
        self.frame()

    def frame(self):
        self.request(self.pointer, 4)
        self.roundtrip()


class Keyboard(Wayland):
    """virtual-keyboard with a US layout and a real keyboard's key codes. Hyprland looks its shortcuts up by code, and
    wtype makes up codes of its own, so its keys type text but never set off a shortcut."""

    KEYMAP = """xkb_keymap { xkb_keycodes { include "evdev+aliases(qwerty)" }; xkb_types { include "complete" };
        xkb_compat { include "complete" }; xkb_symbols { include "pc+us+inet(evdev)" }; };"""
    CODES = {"Escape": 1, "BackSpace": 14, "Tab": 15, "Return": 28, "space": 57, "Caps_Lock": 58, "Home": 102, "Up": 103, "Left": 105,
             "Right": 106, "End": 107, "Down": 108, "Delete": 111, "XF86AudioMute": 113, "XF86AudioLowerVolume": 114, "XF86AudioRaiseVolume": 115}
    for first, row in ((2, "1234567890-="), (16, "qwertyuiop[]"), (30, "asdfghjkl;'`"), (43, "\\zxcvbnm,./")):
        CODES.update(zip(row, range(first, 99)))
    SHIFTED = dict(zip('!@#$%^&*()_+{}:"~|<>?', "1234567890-=[];'`\\,./"))
    MODS = {"shift": (42, 1), "ctrl": (29, 4), "alt": (56, 8), "logo": (125, 64)}  # key code, modifier bit

    def __init__(self, display):
        super().__init__(display, "zwp_virtual_keyboard_manager_v1")
        seat = self.bind("wl_seat")
        self.keyboard = self.new_id()
        self.request(self.manager, 0, "uu", seat, self.keyboard)
        raw = self.KEYMAP.encode() + b"\0"
        with tempfile.TemporaryFile() as f:
            f.write(raw)
            f.flush()
            self.request(self.keyboard, 0, "uu", 1, len(raw), fd=f.fileno())
            self.roundtrip()

    def send(self, code, down):
        self.request(self.keyboard, 1, "uuu", self.now(), code, int(down))

    def key(self, key, *mods):
        held = 0
        for m in mods:
            held |= self.MODS[m][1]
            self.send(self.MODS[m][0], True)
            self.request(self.keyboard, 2, "uuuu", held, 0, 0, 0)
        self.send(self.CODES[key], True)
        self.roundtrip()
        self.send(self.CODES[key], False)
        for m in reversed(mods):
            held &= ~self.MODS[m][1]
            self.send(self.MODS[m][0], False)
            self.request(self.keyboard, 2, "uuuu", held, 0, 0, 0)
        self.roundtrip()

    def type(self, text):
        for c in text:
            if c in self.SHIFTED or c.isupper():
                self.key(self.SHIFTED.get(c, c.lower()), "shift")
            else:
                self.key("space" if c == " " else c)


# Added to the end of the copied shell.qml, where `root` and `appLoader` are in scope.
DOOR = r"""
    QtObject {
        id: testDoor
        /** Every item that is really on show: not faded out, and not scrolled out of a clipping parent (`view`). */
        function walk(item: var, seen: var, view: var): void {
            if (!item || !item.visible || item.opacity === 0)
                return;
            const b = box(item, "");
            const x = b.x + b.w / 2, y = b.y + b.h / 2;
            if (!view || (x >= view.x && x <= view.r && y >= view.y && y <= view.b))
                seen(item);
            if (item.clip)
                view = { x: Math.max(b.x, view ? view.x : b.x), y: Math.max(b.y, view ? view.y : b.y),
                    r: Math.min(b.x + b.w, view ? view.r : Infinity), b: Math.min(b.y + b.h, view ? view.b : Infinity) };
            const kids = item.children;
            for (let i = 0; i < kids.length; i++)
                walk(kids[i], seen, view);
        }
        function box(item: var, mon: string): var {
            const a = item.mapToItem(null, 0, 0), b = item.mapToItem(null, item.width, item.height);
            return { mon: mon, x: Math.min(a.x, b.x), y: Math.min(a.y, b.y), w: Math.abs(b.x - a.x), h: Math.abs(b.y - a.y) };
        }
        function windows(): var {
            const out = testOverlays.instances.map(o => ({ mon: o.modelData.name, item: o.contentItem, overlay: o }));
            if (appLoader.item)
                out.push({ mon: "settings", item: appLoader.item.contentItem });
            return out;
        }
    }
    IpcHandler {
        target: "test"
        /** What each monitor's pill is doing, and what is open. */
        function state(): string {
            const out = { openMon: root.openMon, openSurface: root.openSurface, page: appLoader.item ? appLoader.item.current : "", pages: Object.keys(TestPages.pages), pills: {} };
            for (const w of testDoor.windows()) {
                if (!w.overlay)
                    continue;
                testDoor.walk(w.item, it => {
                    if (it.restW === undefined || it.osdKind === undefined || it.surfaceDefs === undefined)
                        return;
                    out.pills[w.mon] = Object.assign(testDoor.box(it, w.mon), { mode: it.mode, osdKind: it.osdKind, opacity: it.opacity, restW: it.restW, restH: it.restH,
                        hovered: it.hovered, keyboard: it.Window.active, bootSettled: it.bootSettled, surfaces: it.surfaceNames, targetW: it.targetW, targetH: it.targetH });
                });
                if (!out.pills[w.mon])
                    out.pills[w.mon] = { mode: "gone", opacity: 0 };
                Object.assign(out.pills[w.mon], { hidden: w.overlay.pillHidden, autoHidden: w.overlay.autoHidden, fullscreen: w.overlay.monFullscreen });
            }
            return JSON.stringify(out);
        }
        /** Every shown text, or with a name every shown item with that objectName, and where it is. */
        function shown(name: string): string {
            const out = [];
            for (const w of testDoor.windows())
                testDoor.walk(w.item, it => {
                    if (name.length > 0 ? it.objectName === name : typeof it.text === "string" && it.text.length > 0)
                        out.push(Object.assign(testDoor.box(it, w.mon), { text: typeof it.text === "string" ? it.text : "" }));
                });
            return JSON.stringify(out);
        }
        function openPage(id: string): void { appLoader.item.present(id); }
        function setFlag(name: string, json: string): void { Flags[name] = JSON.parse(json); }
    }
}
"""

# A plain app: one window per `add`, with a colour and title of its own.
APP = """
import QtQuick
import Quickshell
import Quickshell.Io
ShellRoot {
    id: root
    property var names: []
    IpcHandler {
        target: "app"
        function add(name: string): void { root.names = root.names.concat([name]); }
        function clear(): void { root.names = []; }
    }
    Variants {
        model: root.names
        FloatingWindow {
            required property var modelData
            title: modelData
            color: Qt.hsla((modelData.length * 37 + modelData.charCodeAt(0) * 53) % 100 / 100, 0.4, 0.3, 1)
            Text { anchors.centerIn: parent; text: parent.title ?? ""; color: "white" }
        }
    }
}
"""


class Rig:
    MON = "TEST-1"
    SECOND = "TEST-2"
    SIZE = (1920, 1080)

    def __init__(self):
        self.procs = []
        self.seen_log = 0
        for d in (HOME, RUN):
            os.makedirs(d, exist_ok=True)
            os.chmod(d, 0o700)
        self.install()
        self.start("kwin", ["kwin_wayland", "--virtual", "--width", "1280", "--height", "720", "--no-lockscreen", "--no-global-shortcuts", "--socket", "host"])
        self.until(lambda: os.path.exists(RUN + "/host"), "KWin's virtual screen")
        self.start("hyprland", ["Hyprland"], WAYLAND_DISPLAY="host")
        self.until(lambda: glob.glob(RUN + "/hypr/*/.socket.sock"), "Hyprland")
        os.environ["HYPRLAND_INSTANCE_SIGNATURE"] = os.path.basename(os.path.dirname(glob.glob(RUN + "/hypr/*/.socket.sock")[0]))
        self.until(lambda: self.hypr("monitors"), "a monitor")
        # The window KWin shows stays behind as a third, unused screen: only outputs made here can have any size and be unplugged.
        self.output(self.MON, "1920x1080@60", "0x0")
        self.until(lambda: glob.glob(RUN + "/wayland-[0-9]"), "Hyprland's socket")
        os.environ["WAYLAND_DISPLAY"] = os.path.basename(sorted(glob.glob(RUN + "/wayland-[0-9]"))[0])
        self.lua('hl.monitor({ output = "WAYLAND-1", disabled = true })')
        self.until(lambda: len(self.hypr("monitors")) == 1, "KWin's own window to go away")
        self.sound()
        self.start("app", ["qs", "-p", RUN + "/app", "--no-color"])
        self.start("pill", ["qs", "-c", "pill", "--no-color"])
        self.until(self.up, "the pill", 20)
        self.mouse = Mouse(os.environ["WAYLAND_DISPLAY"])
        self.keyboard = Keyboard(os.environ["WAYLAND_DISPLAY"])
        self.move(960, 900)
        # it ignores the mouse for its first 3 seconds
        self.until(lambda: self.pill()["bootSettled"], "the pill to take the mouse")

    # -- setting up

    def install(self):
        """Pillbase as it is in the checkout, without this machine's ignored files."""
        files = open("/run/out/files.txt").read().split("\n")
        for f in files:
            src = "/run/pillbase/" + f
            if f and os.path.isfile(src):
                dst = HOME + "/.config/" + f[len("configs/"):]
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                shutil.copy(src, dst)
        # what the session would start: this script does it, one program at a time
        self.write(HOME + "/.config/hypr/modules/autostart.lua", "hl.config({ misc = { disable_watchdog_warning = true } })\n")
        shell = HOME + "/.config/quickshell/pill/shell.qml"
        text = open(shell).read().rstrip()
        marker = "    Variants {\n        model: Quickshell.screens\n"
        need(text.count(marker) == 1 and text.endswith("}"), "shell.qml no longer looks the way this test expects")
        text = text.replace('import "App"\n', 'import "App"\nimport "App/pages.js" as TestPages\n', 1)
        text = text.replace(marker, marker.replace("Variants {", "Variants {\n        id: testOverlays"))
        self.write(shell, text[:-1] + DOOR)
        self.write(RUN + "/app/shell.qml", APP)
        if shutil.which("cliphist"):  # it calls an empty history an error, which only a new machine has
            subprocess.run(["cliphist", "store"], input="Copied before", text=True, check=True)
        self.write(HOME + "/.local/share/applications/test-app.desktop", "[Desktop Entry]\nType=Application\nName=Zebra Painter\nExec=touch %s/launched\nIcon=x\n" % RUN)

    def write(self, path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)

    def start(self, name, cmd, **env):
        log = open("/run/out/%s.log" % name, "w")
        self.procs.append(subprocess.Popen(cmd, stdout=log, stderr=log, env=dict(os.environ, **env)))

    def sound(self):
        """A sound server with one silent output, so volume keys have something to turn."""
        self.has_sound = all(shutil.which(p) for p in ("pipewire", "wireplumber", "wpctl", "pw-cli"))
        if not self.has_sound:
            return
        self.write(HOME + "/.config/pipewire/pipewire.conf.d/silent.conf", """context.objects = [ { factory = adapter args = {
            factory.name = support.null-audio-sink node.name = silent node.description = Silent media.class = Audio/Sink
            audio.position = [ FL FR ] object.linger = true } } ]""")
        self.start("pipewire", ["pipewire"])
        self.until(lambda: os.path.exists(RUN + "/pipewire-0"), "PipeWire")
        self.start("wireplumber", ["wireplumber"])
        self.until(lambda: self.run("wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@").startswith("Volume"), "the silent sound output")

    def output(self, name, mode, position):
        self.lua('hl.monitor({ output = "%s", mode = "%s", position = "%s", scale = 1 })' % (name, mode, position))
        self.run("hyprctl", "output", "create", "headless", name)
        self.until(lambda: any(m["name"] == name for m in self.hypr("monitors")), "monitor " + name)

    # -- asking

    def run(self, *cmd):
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=10)
        return p.stdout if p.returncode == 0 else ""

    def hypr(self, what):
        try:
            return json.loads(self.run("hyprctl", "-j", *what.split()))
        except ValueError:
            return None

    def lua(self, code):
        got = self.run("hyprctl", "eval", code).strip()
        need(got == "ok", "Hyprland said %r to %s" % (got, code))

    def dispatch(self, code):
        got = self.run("hyprctl", "dispatch", code).strip()
        need(got == "ok", "Hyprland said %r to %s" % (got, code))

    def ipc(self, *args, config="pill"):
        where = ["-c", "pill"] if config == "pill" else ["-p", RUN + "/app"]
        return self.run("qs", "ipc", *where, "call", *args)

    def up(self):
        return bool(self.ipc("test", "state").strip())

    def ask(self, *question):
        try:
            return json.loads(self.ipc("test", *question))
        except ValueError:
            raise Failed("the pill does not answer, it may have crashed (see pill.log)") from None

    def state(self):
        return self.ask("state")

    def pill(self, mon=None):
        return self.state()["pills"][mon or self.MON]

    def texts(self):
        return [t["text"] for t in self.find()]

    def find(self, text=None, name=""):
        """Shown items whose text matches the pattern, or all of them."""
        items = self.ask("shown", name)
        return [i for i in items if text is None or re.search(text, i["text"])]

    def until(self, ready, what, seconds=8):
        end = time.monotonic() + seconds
        while True:
            got = ready()
            if got:
                return got
            if time.monotonic() > end:
                raise Failed("waited %d s for %s" % (seconds, what))
            time.sleep(0.05)

    def opened(self, name, what=None, mon=None):
        """Waits for a panel that also has the keyboard: keys sent before that go nowhere, though no person is that quick."""
        self.until(lambda: self.pill(mon)["mode"] == name and self.pill(mon)["keyboard"], what or name + " to open")

    def settled(self, mon=None):
        """The pill once it has stopped moving."""
        last = [None]

        def still():
            now = self.pill(mon)
            box = [now.get(k) for k in ("x", "y", "w", "h", "opacity")]
            same, last[0] = box == last[0] and abs(now["w"] - now["targetW"]) < 1 and abs(now["h"] - now["targetH"]) < 1, box
            return now if same else None
        return self.until(still, "the pill to stop moving")

    def complaints(self):
        """New warnings and errors in the pill's log."""
        lines = open("/run/out/pill.log").read().split("\n")
        new, self.seen_log = lines[self.seen_log:], len(lines) - 1
        return [l.strip() for l in new if re.search(r"WARN|ERROR|FATAL|CRITICAL|TypeError|ReferenceError", l) and not EXPECTED.search(l)]

    # -- doing

    def move(self, x, y):
        self.dispatch("hl.dsp.cursor.move({ x = %d, y = %d })" % (x, y))
        # a real motion event as well: moving the cursor by command alone does not always reach the surface under it
        self.mouse.nudge()

    def click(self, x, y, code=0x110):
        self.move(x, y)
        time.sleep(0.08)
        self.mouse.button(True, code)
        time.sleep(0.04)
        self.mouse.button(False, code)

    def point(self, item):
        """The middle of a found item, in screen coordinates."""
        x, y = item["x"] + item["w"] / 2, item["y"] + item["h"] / 2
        if item["mon"] == "settings":
            win = [c for c in self.hypr("clients") if c["title"] == "Pillbase Settings"][0]
            return win["at"][0] + x, win["at"][1] + y
        mon = [m for m in self.hypr("monitors") if m["name"] == item["mon"]][0]
        return mon["x"] + x, mon["y"] + y

    def click_on(self, text=None, name="", code=0x110):
        found = self.until(lambda: self.find(text, name), "%r to show" % (text or name))
        self.click(*self.point(found[0]), code)

    def type(self, text):
        self.keyboard.type(text)

    def key(self, key, *mods):
        self.keyboard.key(key, *mods)

    def picture(self, name, mon=None):
        self.run("grim", "-o", mon or self.MON, "/run/out/%s.png" % name)

    def failure(self, name):
        """What the screen and the pill's state were when a check failed."""
        self.picture("FAIL-" + name)
        self.write("/run/out/FAIL-%s.json" % name, self.ipc("test", "state") or "the pill does not answer\n")

    def window(self, title, workspace=None):
        self.ipc("app", "add", title, config="app")
        win = self.until(lambda: [c for c in self.hypr("clients") if c["title"] == title and c["mapped"]], "window " + title)[0]
        if workspace:
            self.dispatch('hl.dsp.window.move({ workspace = %d, window = "address:%s", follow = false })' % (workspace, win["address"]))
        return win["address"]

    def reset(self):
        """Back to an empty first workspace with the pill at rest."""
        self.ipc("app", "clear", config="app")
        self.ipc("pill", "hide")
        for c in self.hypr("clients") or []:
            if c["title"] == "Pillbase Settings":
                self.dispatch('hl.dsp.window.close({ window = "address:%s" })' % c["address"])
        self.dispatch("hl.dsp.focus({ workspace = 1 })")
        self.move(960, 900)
        self.until(lambda: not self.hypr("clients") and self.pill()["mode"] == "rest" and not self.pill()["hidden"], "the pill to rest", 12)


# ----------------------------------------------------------------- checks

@check
def rest(r):
    """The pill starts clean, at the top centre."""
    p = r.settled()
    need(p["mode"] == "rest" and p["opacity"] == 1, "not at rest: %s" % p)
    need(abs(p["x"] + p["w"] / 2 - 960) <= 1 and 0 < p["y"] < 40, "not at the top centre: %s" % p)
    r.picture("rest")


@check
def surfaces(r):
    """Every panel opens by name, grows out of the pill, and Escape closes it."""
    names = [n for n in r.pill()["surfaces"] if n != "clipboard" or shutil.which("cliphist")]
    need(len(names) > 10, "the list of panels looks wrong: %s" % names)
    for name in names:
        r.ipc("pill", "page", r.MON, name)
        r.opened(name)
        p = r.settled()
        need(p["h"] > 2 * p["restH"], "%s did not grow: %s" % (name, p))
        need(p["x"] >= 0 and p["x"] + p["w"] <= 1920 and p["y"] + p["h"] <= 1080, "%s runs off the screen: %s" % (name, p))
        r.picture("panel-" + name)
        for _ in range(3):  # a panel may first leave its search field or a sub-view
            r.key("Escape")
            time.sleep(0.15)
            if not r.state()["openSurface"]:
                break
        r.until(lambda: r.pill()["mode"] == "rest", name + " to close on Escape")
        bad = r.complaints()
        need(not bad, "%s logged: %s" % (name, bad[:3]))


@check
def shortcut_launcher(r):
    """Super+Space opens the launcher; typing finds an app and Enter starts it."""
    r.key("space", "logo")
    r.opened("launcher", "Super+Space to open the launcher")
    r.type("zebra")
    r.until(lambda: "Zebra Painter" in r.texts(), "the app to be found")
    r.settled()
    r.picture("launcher-search")
    r.key("Return")
    r.until(lambda: os.path.exists(RUN + "/launched"), "the app to start")
    r.until(lambda: r.pill()["mode"] == "rest", "the launcher to close")


@check
def click_outside(r):
    """A click beside an open panel closes it, one inside does not."""
    r.ipc("pill", "page", r.MON, "calendar")
    r.opened("calendar")
    p = r.settled()
    r.click(p["x"] + p["w"] / 2, p["y"] + p["h"] - 6)
    time.sleep(0.3)
    need(r.pill()["mode"] == "calendar", "a click inside closed it")
    r.click(300, 800)
    r.until(lambda: r.pill()["mode"] == "rest", "a click outside to close it")


@check
def hover(r):
    """The pill opens up under the mouse and rests again after it."""
    p = r.settled()
    r.move(960, p["y"] + p["h"] / 2)
    r.until(lambda: r.pill()["mode"] == "hover", "hover")
    need(r.settled()["w"] > p["w"], "it did not grow")
    r.picture("hover")
    r.move(960, 900)
    r.until(lambda: r.pill()["mode"] == "rest", "the pill to rest again")
    # Escape with the mouse lying still elsewhere, then straight onto the pill
    r.ipc("pill", "page", r.MON, "calendar")
    r.opened("calendar")
    r.settled()
    r.key("Escape")
    r.until(lambda: r.pill()["mode"] == "rest", "the pill to rest after a panel")
    r.move(960, p["y"] + p["h"] / 2)
    r.until(lambda: r.pill()["mode"] == "hover", "hover after a panel")


@check
def clipboard_deep(r):
    """A word far into a long copied text is found, and shows in its row."""
    if not shutil.which("cliphist"):
        return "no cliphist"
    text = "The quick brown fox. " * 40 + "marzipan " + "jumps again. " * 10
    subprocess.run(["cliphist", "store"], input=text, text=True, check=True)
    r.ipc("pill", "page", r.MON, "clipboard")
    r.opened("clipboard")
    r.until(lambda: any(t.startswith("The quick") for t in r.texts()), "the copied text")
    r.type("marzipan")
    r.until(lambda: any("marzipan" in t and t.startswith("…") for t in r.texts()), "the row to show the match")
    r.settled()
    r.picture("clipboard-search")


@check
def toast(r):
    """A notification shows in the pill and leaves."""
    r.run("gdbus", "call", "--session", "--dest", "org.freedesktop.Notifications", "--object-path", "/org/freedesktop/Notifications", "--method",
          "org.freedesktop.Notifications.Notify", "Tester", "0", "", "Kettle", "The water is hot", "[]", "{}", "1500")
    r.until(lambda: r.pill()["mode"] == "toast" and "Kettle" in r.texts(), "the notification")
    r.settled()
    r.picture("toast")
    r.until(lambda: r.pill()["mode"] == "rest", "it to leave", 12)


@check
def volume(r):
    """The volume key shows the level."""
    if not r.has_sound:
        return "no sound server"
    r.key("XF86AudioLowerVolume")
    r.until(lambda: r.pill()["mode"] == "osd" and r.pill()["osdKind"] == "volume", "the volume display")
    r.until(lambda: "95%" in r.texts(), "the new level")
    r.settled()
    r.picture("volume")
    r.until(lambda: r.pill()["mode"] == "rest", "it to leave")


@check
def fullscreen(r):
    """The pill leaves for a fullscreen window and comes back after it."""
    r.window("Film")
    r.dispatch("hl.dsp.window.fullscreen()")
    r.until(lambda: r.pill()["hidden"] and r.pill()["opacity"] == 0, "the pill to leave")
    r.picture("fullscreen")
    r.dispatch("hl.dsp.window.fullscreen()")
    r.until(lambda: not r.pill()["hidden"] and r.pill()["opacity"] == 1, "the pill to return")


@check
def auto_hide(r):
    """With auto-hide on the pill folds away, windows get its space, and the mouse brings it back."""
    r.window("Editor")
    time.sleep(0.4)
    top = r.hypr("clients")[0]["at"][1]
    r.ipc("test", "setFlag", "pillHideDelay", "1")
    r.ipc("test", "setFlag", "pillAutoHide", "true")
    try:
        r.until(lambda: r.pill()["autoHidden"], "the pill to hide")
        r.until(lambda: r.hypr("clients")[0]["at"][1] < top, "the window to take its space")
        r.until(lambda: r.pill()["opacity"] == 0, "it to fade out")
        r.picture("auto-hide")
        r.move(960, 2)
        r.until(lambda: r.pill()["mode"] == "hover" and not r.pill()["hidden"], "the mouse to bring it back")
    finally:
        r.ipc("test", "setFlag", "pillAutoHide", "false")


@check
def settings(r):
    """Super+I opens Settings; every page loads without an error."""
    r.key("i", "logo")
    r.until(lambda: r.state()["page"], "Settings", 10)
    pages = r.state()["pages"]
    need(len(pages) > 10, "the list of pages looks wrong: %s" % pages)
    for page in pages:
        r.ipc("test", "openPage", page)
        r.until(lambda: r.state()["page"] == page, "page " + page)
        time.sleep(0.25)
        r.picture("settings-" + page)
        bad = r.complaints()
        need(not bad, "page %s logged: %s" % (page, bad[:3]))


@check
def settings_click(r):
    """Pages open by clicking their names in the sidebar, which scrolls to the last ones."""
    r.ipc("pill", "page", r.MON, "settings")
    r.until(lambda: r.state()["page"], "Settings", 10)
    r.click_on(r"^Display$")
    r.until(lambda: r.state()["page"] == "display", "the Display page")
    end = time.monotonic() + 8

    before = None
    while True:  # a click on a list still in motion only stops it, so wait for it as a person would
        seen = r.find(r"^Weather$")
        if seen and seen == before:
            break
        if not seen:
            r.mouse.wheel(1)
        before = seen
        need(time.monotonic() < end, "the sidebar never scrolled to Weather")
        time.sleep(0.1)
    r.click_on(r"^Weather$")
    r.until(lambda: r.state()["page"] == "weather", "the Weather page")
    r.until(lambda: r.find(r"^Town$"), "its settings")
    time.sleep(0.25)
    r.picture("settings-click")


@check
def second_screen(r):
    """A second screen gets its own pill, a panel opens only there, and unplugging it is harmless."""
    r.output(r.SECOND, "1280x720@60", "1920x0")
    r.until(lambda: r.SECOND in r.state()["pills"], "a second pill")
    r.ipc("pill", "page", r.SECOND, "calendar")
    r.opened("calendar", mon=r.SECOND)
    need(r.pill()["mode"] == "rest", "it opened on both")
    r.settled(r.SECOND)
    r.picture("second-screen", r.SECOND)
    r.run("hyprctl", "output", "remove", r.SECOND)
    r.until(lambda: list(r.state()["pills"]) == [r.MON], "its pill to go")
    r.ipc("pill", "hide")


def inside(names):
    sys.stderr = sys.stdout  # the other one goes to a log
    unknown = set(names) - {c.__name__ for c in CHECKS}
    if unknown:
        print("no such check: " + ", ".join(sorted(unknown)))
        return 2
    failed = 0
    began = time.monotonic()
    rig = None
    try:
        rig = Rig()
        bad = rig.complaints()
        print("started in %.1f s%s" % (time.monotonic() - began, ", logged: %s" % bad[:3] if bad else ""), flush=True)
        failed += bool(bad)
        for c in CHECKS:
            if names and c.__name__ not in names:
                continue
            t = time.monotonic()
            why = skip = None
            try:
                skip = c(rig)
                bad = rig.complaints()
                need(not bad, "logged: %s" % bad[:3])
            except TROUBLE as e:
                why = "%s" % e if isinstance(e, Failed) else repr(e)
                rig.failure(c.__name__)
            print("%s %s, %.1f s%s" % ("FAIL" if why else "skip" if skip else "ok  ", c.__name__, time.monotonic() - t, ": " + (why or skip) if why or skip else ""), flush=True)
            failed += bool(why)
            try:
                rig.reset()
            except TROUBLE as e:
                print("FAIL cleaning up after %s: %s" % (c.__name__, e))
                rig.failure(c.__name__)
                failed += 1
                break
    except TROUBLE as e:
        print("FAIL starting: %s" % e)
        failed += 1
    finally:
        for p in reversed(rig.procs if rig else []):
            p.terminate()
    print("%d failed" % failed if failed else "ok", flush=True)
    return 1 if failed else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("names", nargs="*", metavar="CHECK")
    ap.add_argument("--out", help="keep pictures and logs here")
    ap.add_argument("--list", action="store_true", help="name the checks")
    ap.add_argument("--timeout", type=int, default=240)
    ap.add_argument("--inside", action="store_true", help=argparse.SUPPRESS)
    args = ap.parse_args()
    if args.list:
        for c in CHECKS:
            print("%-18s %s" % (c.__name__, c.__doc__))
        return 0
    return inside(args.names) if args.inside else outside(args)


if __name__ == "__main__":
    sys.exit(main())
