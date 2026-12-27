#!/usr/bin/env python3
"""
Self-test: no password, nor its hash, is ever an argument of a program, where every user on the machine can read it.
Accounts (users.py) run against a made-up AccountsService on a message bus of its own, the hotspot (WifiSurface.qml)
against a stand-in nmcli. No real account, network or bus is touched.

  test_passwords.py            the test
  test_passwords.py serve LOG  only the made-up AccountsService, on the bus in DBUS_SYSTEM_BUS_ADDRESS
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
WIFI = HERE / "../../quickshell/pill/WifiSurface.qml"
PASSWORD = "not a real pass-1"
# every program the tested code starts is one of these: the PATH holds nothing else
SPY = """#!/bin/sh
printf '%%s\\n' "%s $*" >>"$ARGS"
%s
"""


def spy(folder, name, then=None):
    then = then or 'exec %s "$@"' % shutil.which(name)
    (folder / name).write_text(SPY % (name, then))
    (folder / name).chmod(0o755)


def serve(log_path):
    from gi.repository import Gio, GLib
    face = "org.freedesktop.Accounts"
    node = Gio.DBusNodeInfo.new_for_xml("""<node><interface name="%s">
      <method name="CreateUser"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="i" direction="in"/><arg type="o" direction="out"/></method>
    </interface><interface name="%s.User">
      <method name="SetPassword"><arg type="s" direction="in"/><arg type="s" direction="in"/></method>
      <property name="Uid" type="t" access="read"/><property name="UserName" type="s" access="read"/>
    </interface></node>""" % (face, face))

    def called(bus, sender, path, interface, method, args, call):
        with open(log_path, "a") as log:
            log.write(json.dumps([method, path[-4:], args.unpack(), bool(
                call.get_message().get_flags() & Gio.DBusMessageFlags.ALLOW_INTERACTIVE_AUTHORIZATION)]) + "\n")
        if method == "CreateUser":
            call.return_value(GLib.Variant("(o)", ("/org/freedesktop/Accounts/User1001",)))
        elif path.endswith("1002"):  # the administrator prompt was closed
            call.return_dbus_error(face + ".Error.PermissionDenied", "Not authorized")
        else:
            call.return_value(None)

    def acquired(bus, _):
        bus.register_object("/org/freedesktop/Accounts", node.interfaces[0], called, None, None)
        for uid in (1000, 1001, 1002):
            bus.register_object("/org/freedesktop/Accounts/User%d" % uid, node.interfaces[1], called,
                                lambda b, s, p, i, name: GLib.Variant("t", int(p[-4:])) if name == "Uid" else GLib.Variant("s", "x"), None)
    Gio.bus_own_name(Gio.BusType.SYSTEM, face, 0, acquired, lambda *a: print("ready", flush=True), lambda *a: os._exit(1))
    GLib.MainLoop().run()


def accounts(tmp):
    try:
        import gi  # noqa: F401
    except ImportError:
        print("accounts skipped, no python-gobject")
        return
    log, args, path = tmp / "log", tmp / "args", tmp / "path"
    path.mkdir()
    for name in ("busctl", "openssl"):
        spy(path, name)
    bus = subprocess.Popen(["dbus-daemon", "--session", "--nofork", "--print-address"], stdout=subprocess.PIPE, text=True)
    env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=bus.stdout.readline().strip(), ARGS=str(args), PYTHONDONTWRITEBYTECODE="1")
    fake = subprocess.Popen([sys.executable, __file__, "serve", str(log)], env=env, stdout=subprocess.PIPE, text=True)

    def users(*argv, password=PASSWORD, **more):
        log.write_text("")
        args.write_text("")
        r = subprocess.run([sys.executable, HERE / "users.py", *argv], capture_output=True, text=True, timeout=20,
                           env=dict(env, PATH=str(path), USERS_PASSWORD=password, **more))
        assert "$6$" not in args.read_text(), "the hash is on a command line: %s" % argv[0]
        assert PASSWORD not in args.read_text(), "the password is on a command line: %s" % argv[0]
        return json.loads(r.stdout), [json.loads(line) for line in log.read_text().splitlines()]

    def is_hash(value):
        salt = value.split("$")[2]
        return value == subprocess.run(["openssl", "passwd", "-6", "-salt", salt, "-stdin"], input=PASSWORD + "\n",
                                       capture_output=True, text=True).stdout.strip()
    try:
        assert fake.stdout.readline().strip() == "ready"
        said, did = users("set-password", "1000")
        assert said == {"ok": True}, said
        assert [d[:2] for d in did] == [["SetPassword", "1000"]] and is_hash(did[0][2][0]) and did[0][2][1] == "", "a wrong call"
        assert did[0][3], "the administrator prompt may not come up"
        said, _ = users("set-password", "1002")
        assert said == {"ok": False, "error": "Not allowed, or the password prompt was cancelled"}, said
        said, _ = users("set-password", "1003")
        assert said["ok"] is False and said["error"] and "GDBus" not in said["error"], said

        said, did = users("create", "guest", "A Guest", "standard")
        assert said == {"ok": True, "uid": 1001}, said
        assert [d[:2] for d in did] == [["CreateUser", "unts"], ["SetPassword", "1001"]] and is_hash(did[1][2][0]), "a wrong call"
        said, did = users("create", "guest", "A Guest", "standard", password="")
        assert said["ok"] and [d[0] for d in did] == ["CreateUser"], (said, did)

        # without python-gobject: said so, and no account that is left without its password
        (tmp / "none/gi").mkdir(parents=True)
        (tmp / "none/gi/__init__.py").write_text("raise ImportError\n")
        for argv in (("set-password", "1000"), ("create", "guest", "A Guest", "standard")):
            said, did = users(*argv, PYTHONPATH=str(tmp / "none"))
            assert said == {"ok": False, "error": "Setting a password needs python-gobject"} and not did, (said, did)
    finally:
        fake.terminate()
        bus.terminate()


def hotspot(tmp):
    if not shutil.which("quickshell"):
        print("hotspot skipped, no quickshell")
        return
    source = WIFI.read_text()
    part = source[source.index("    Process {\n        id: rescanProc"):source.index("    Process {\n        id: hsDownProc")]
    part = part.replace("function refreshHotspot()", "function refreshPanel()")  # the test has its own
    shell, path, args = tmp / "shell", tmp / "hs", tmp / "hs-args"
    for d in (shell, path, tmp / "run"):
        d.mkdir()
    (tmp / "run").chmod(0o700)
    spy(path, "sh", 'exec /bin/sh "$@"')
    # a profile is there once it was added; what its editor is told goes to a file of its own
    spy(path, "nmcli", """case "$*" in
"-t connection show "*) [ -e "$ARGS.profile" ]; exit ;;
"connection add "*) : >"$ARGS.profile" ;;
"connection edit "*) while IFS= read -r line; do printf '%s\\n' "$line"; done >"$ARGS.edit" ;;
esac""")
    password = 'two words "q" $HOME\\n'
    (shell / "shell.qml").write_text("""import QtQuick
import Quickshell
import Quickshell.Io
ShellRoot {
    id: root
    readonly property string hsCon: "PillbaseHotspot"
    property string hsName: "my; net"
    property string hsPw: %s
    property string hsIface: "wlan9"
    property string hsEdit: ""
    property string hsDraft: ""
    property bool hsBusy: false
    property bool hsActive: false
    property int done: 0
    function refreshHotspot() { console.log("DONE " + ++done); if (done === 1) applyHotspot(); }
    Component.onCompleted: saveHotspot()
%s
}
""" % (json.dumps(password), part))
    env = {k: v for k, v in os.environ.items() if k not in ("WAYLAND_DISPLAY", "DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE")}
    env.update(PATH=str(path), ARGS=str(args), HOME=str(tmp), XDG_RUNTIME_DIR=str(tmp / "run"), XDG_CONFIG_HOME=str(tmp), XDG_STATE_HOME=str(tmp),
               XDG_CACHE_HOME=str(tmp), XDG_DATA_HOME=str(tmp), DBUS_SESSION_BUS_ADDRESS="unix:path=%s/no-bus" % tmp,
               DBUS_SYSTEM_BUS_ADDRESS="unix:path=%s/no-bus" % tmp, QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software")
    out = open(tmp / "hs-log", "w+")
    qs = subprocess.Popen([shutil.which("quickshell"), "-p", str(shell), "--no-color"], env=env, stdout=out, stderr=subprocess.STDOUT)
    try:
        for _ in range(100):
            log = (tmp / "hs-log").read_text()
            if "DONE 2" in log:
                break
            time.sleep(0.1)
        assert "DONE 2" in log, log[-1500:]
    finally:
        qs.kill()
        qs.wait()
    ran = args.read_text()
    assert password not in ran, "the hotspot password is on a command line"
    calls = [line for line in ran.splitlines() if line.startswith("nmcli ")]
    kinds = [" ".join(c.split()[1:3]) for c in calls]
    assert kinds == ["-t connection", "connection add", "connection edit",
                     "-t connection", "connection modify", "connection edit", "connection up"], kinds
    assert "802-11-wireless.ssid my; net " in calls[1] and "autoconnect no" in calls[1], calls[1]
    assert Path(str(args) + ".edit").read_text() == "set 802-11-wireless-security.psk %s\nsave persistent\nquit\n" % password


def main():
    with tempfile.TemporaryDirectory() as tmp:
        accounts(Path(tmp))
        hotspot(Path(tmp))
    print("ok")


if __name__ == "__main__":
    serve(sys.argv[2]) if sys.argv[1:2] == ["serve"] else main()
