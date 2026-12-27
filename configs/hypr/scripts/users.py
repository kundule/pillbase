#!/usr/bin/env python3
"""
User accounts for Settings > Users, through AccountsService (the same D-Bus service GNOME's
Users page uses), driven with busctl so nothing beyond systemd is needed. Only setting a password
needs python-gobject: busctl takes values on its command line alone.

Every command prints one JSON object: {"ok": true, ...} or {"ok": false, "error": "..."}.
Changes that need an administrator go through polkit, so the polkit agent asks for the
password; a cancelled prompt comes back as an error. Passwords come in the USERS_PASSWORD
environment variable, never on the command line: any user can read another's command line in
the process list, but only you and root can read your processes' environment.

    users.py list
    users.py set-name   <uid> <real name>
    users.py set-icon   <uid> <image file>      (cropped to a 256 px square first)
    users.py set-password <uid>                 (password in USERS_PASSWORD)
    users.py set-type   <uid> standard|admin
    users.py create     <username> <real name> standard|admin   (password in USERS_PASSWORD, may be empty)
    users.py delete     <uid> keep|remove        (remove also deletes the home folder)
"""
import json
import os
import re
import subprocess
import sys
import tempfile

BUS = "org.freedesktop.Accounts"
ROOT = "/org/freedesktop/Accounts"
USER_IFACE = "org.freedesktop.Accounts.User"
USERNAME_RE = re.compile(r"^[a-z_][a-z0-9_-]{0,31}$")


class Fail(Exception):
    pass


def busctl(*args):
    """Run busctl with JSON output and interactive polkit auth; return the reply's data list."""
    proc = subprocess.run(
        ["busctl", "--system", "--json=short", "--allow-interactive-authorization=yes", "call", BUS, *args],
        capture_output=True, text=True)
    if proc.returncode != 0:
        raise Fail(friendly(proc.stderr.strip()))
    out = proc.stdout.strip()
    return json.loads(out)["data"] if out else []


def gio():
    """PyGObject's Gio and GLib, for the one call that must not go through busctl."""
    try:
        from gi.repository import Gio, GLib
    except ImportError:
        raise Fail("Setting a password needs python-gobject") from None
    return Gio, GLib


def set_password(path, password):
    """Sent from this process: as an argument of busctl the hash would be there for every user to read and guess at."""
    Gio, GLib = gio()
    args = GLib.Variant("(ss)", (hash_password(password), ""))
    try:
        Gio.bus_get_sync(Gio.BusType.SYSTEM, None).call_sync(
            BUS, path, USER_IFACE, "SetPassword", args, None,
            Gio.DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION, 300000, None)  # ms, the administrator prompt included
    except GLib.Error as exc:
        remote = f"GDBus.Error:{Gio.DBusError.get_remote_error(exc)}: "
        raise Fail(friendly("Call failed: " + exc.message.removeprefix(remote))) from None


def friendly(err):
    """Turn a D-Bus error into a sentence for the toast."""
    low = err.lower()
    if "not authorized" in low or "authentication" in low or "permission" in low or "dismissed" in low:
        return "Not allowed, or the password prompt was cancelled"
    if "already exists" in low:
        return "That username is already taken"
    return err.split(":", 1)[-1].strip() or "Failed"


def user_path(uid):
    if not str(uid).isdigit():
        raise Fail("bad user id")
    return f"{ROOT}/User{int(uid)}"


def props(path):
    data = busctl(path, "org.freedesktop.DBus.Properties", "GetAll", "s", USER_IFACE)[0]
    return {k: v["data"] for k, v in data.items()}


def describe(path, me):
    p = props(path)
    icon = p.get("IconFile", "")
    return {
        "uid": int(p["Uid"]),
        "userName": p["UserName"],
        "realName": p.get("RealName", ""),
        "icon": icon if icon and os.access(icon, os.R_OK) else "",
        "admin": p.get("AccountType", 0) == 1,
        "locked": bool(p.get("Locked", False)),
        "noPassword": p.get("PasswordMode", 0) == 2,
        "me": int(p["Uid"]) == me,
    }


def cmd_list():
    me = os.getuid()
    paths = busctl(ROOT, BUS, "ListCachedUsers")[0]
    own = user_path(me)
    if own not in paths:
        paths = [own] + paths
    users = [describe(p, me) for p in paths]
    users.sort(key=lambda u: (not u["me"], u["userName"]))
    return {"users": users}


def hash_password(password):
    proc = subprocess.run(["openssl", "passwd", "-6", "-stdin"], input=password + "\n",
                          capture_output=True, text=True)
    if proc.returncode != 0 or not proc.stdout.startswith("$6$"):
        raise Fail("couldn't hash the password")
    return proc.stdout.strip()


def read_password():
    return os.environ.pop("USERS_PASSWORD", "")


def cmd_set_name(uid, name):
    busctl(user_path(uid), USER_IFACE, "SetRealName", "s", name.strip())
    return {}


def cmd_set_icon(uid, image):
    if not os.path.isfile(image):
        raise Fail("no such image")
    # AccountsService copies the file in as root, so a temp file of ours is fine.
    fd, out = tempfile.mkstemp(suffix=".png")
    os.close(fd)
    try:
        proc = subprocess.run(["magick", image + "[0]", "-auto-orient", "-thumbnail", "256x256^",
                               "-gravity", "center", "-extent", "256x256", out],
                              capture_output=True, text=True)
        if proc.returncode != 0:
            raise Fail("couldn't read that image")
        os.chmod(out, 0o644)
        busctl(user_path(uid), USER_IFACE, "SetIconFile", "s", out)
    finally:
        os.unlink(out)
    return {}


def cmd_set_password(uid):
    password = read_password()
    if not password:
        raise Fail("empty password")
    set_password(user_path(uid), password)
    return {}


def account_type(kind):
    if kind not in ("standard", "admin"):
        raise Fail("type is standard or admin")
    return "1" if kind == "admin" else "0"


def cmd_set_type(uid, kind):
    if int(uid) == os.getuid() and kind == "standard":
        raise Fail("You can't take away your own administrator rights here")
    busctl(user_path(uid), USER_IFACE, "SetAccountType", "i", account_type(kind))
    return {}


def cmd_create(username, real_name, kind):
    if not USERNAME_RE.match(username):
        raise Fail("Usernames are lowercase letters, digits, - and _, starting with a letter")
    password = read_password()
    if password:
        gio()  # or the account would be there without its password
    path = busctl(ROOT, BUS, "CreateUser", "ssi", username, real_name.strip(), account_type(kind))[0]
    if password:
        set_password(path, password)
    return {"uid": props(path)["Uid"]}


def cmd_delete(uid, files):
    if int(uid) == os.getuid():
        raise Fail("You can't remove the account you're signed in to")
    if files not in ("keep", "remove"):
        raise Fail("files is keep or remove")
    busctl(ROOT, BUS, "DeleteUser", "xb", str(int(uid)), "true" if files == "remove" else "false")
    return {}


COMMANDS = {
    "list": (cmd_list, 0),
    "set-name": (cmd_set_name, 2),
    "set-icon": (cmd_set_icon, 2),
    "set-password": (cmd_set_password, 1),
    "set-type": (cmd_set_type, 2),
    "create": (cmd_create, 3),
    "delete": (cmd_delete, 2),
}


def main(argv):
    try:
        if not argv or argv[0] not in COMMANDS:
            raise Fail("usage: users.py " + "|".join(COMMANDS))
        fn, n = COMMANDS[argv[0]]
        if len(argv) - 1 != n:
            raise Fail(f"{argv[0]} takes {n} argument(s)")
        result = fn(*argv[1:])
        print(json.dumps({"ok": True, **result}))
    except Fail as exc:
        print(json.dumps({"ok": False, "error": str(exc)}))
    except Exception as exc:  # noqa: BLE001 - always answer in JSON for the page
        print(json.dumps({"ok": False, "error": f"{type(exc).__name__}: {exc}"}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
