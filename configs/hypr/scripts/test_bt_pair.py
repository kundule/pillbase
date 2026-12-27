#!/usr/bin/env python3
"""
Self-test for bt-pair.py against a made-up BlueZ on a message bus of its own; no real Bluetooth is touched.

  test_bt_pair.py              the test
  test_bt_pair.py serve LOG    only the made-up BlueZ, on the bus in DBUS_SYSTEM_BUS_ADDRESS (test_pill_ui.py uses it)
"""

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "bt-pair.py"
# address: name, icon, what its pairing asks
DEVICES = {
    "AA:00:00:00:00:01": ("Test Phone", "phone", "confirm"),
    "AA:00:00:00:00:02": ("Old Headset", "audio-headset", "pin"),
    "AA:00:00:00:00:03": ("Door Lock", "", "passkey"),
    "AA:00:00:00:00:04": ("Travel Keyboard", "input-keyboard", "show"),
    "AA:00:00:00:00:05": ("Desk Speaker", "audio-speakers", "nothing"),
    "AA:00:00:00:00:06": ("Old Tablet", "computer", "authorize"),
    "AA:00:00:00:00:07": ("Silent Box", "", "never"),
}
PIN, PASSKEY = "0000", 1234


def serve(log):
    from gi.repository import Gio, GLib
    node = Gio.DBusNodeInfo.new_for_xml("""<node>
<interface name="org.freedesktop.DBus.ObjectManager"><method name="GetManagedObjects"><arg type="a{oa{sa{sv}}}" direction="out"/></method></interface>
<interface name="org.freedesktop.DBus.Properties">
<method name="Get"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
<method name="GetAll"><arg type="s" direction="in"/><arg type="a{sv}" direction="out"/></method>
<method name="Set"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="in"/></method></interface>
<interface name="org.bluez.Adapter1"><method name="StartDiscovery"/><method name="StopDiscovery"/></interface>
<interface name="org.bluez.Device1"><method name="Pair"/><method name="CancelPairing"/><method name="Connect"/><method name="Disconnect"/></interface>
<interface name="org.bluez.AgentManager1">
<method name="RegisterAgent"><arg type="o" direction="in"/><arg type="s" direction="in"/></method>
<method name="UnregisterAgent"><arg type="o" direction="in"/></method></interface></node>""")
    faces = {i.name: i for i in node.interfaces}
    hci, agents, open_pairings, out = "/org/bluez/hci0", {}, {}, open(log, "a", buffering=1)
    V = GLib.Variant
    objects = {hci: ("org.bluez.Adapter1", {"Address": V("s", "AA:00:00:00:00:00"), "Name": V("s", "test"), "Alias": V("s", "test"), "Powered": V("b", True),
               "Discovering": V("b", False), "Discoverable": V("b", False), "Pairable": V("b", True), "DiscoverableTimeout": V("u", 0), "PairableTimeout": V("u", 0)})}
    kinds = {}
    for address, (name, icon, kind) in DEVICES.items():
        path = hci + "/dev_" + address.replace(":", "_")
        kinds[path] = kind
        objects[path] = ("org.bluez.Device1", {"Address": V("s", address), "Name": V("s", name), "Alias": V("s", name), "Icon": V("s", icon), "Paired": V("b", False), "Bonded": V("b", False),
                         "Trusted": V("b", False), "Connected": V("b", False), "Blocked": V("b", False), "WakeAllowed": V("b", False), "Adapter": V("o", hci)})

    def change(bus, path, **values):
        interface, props = objects[path]
        for k, v in values.items():
            props[k] = V("b", v)
        bus.emit_signal(None, path, "org.freedesktop.DBus.Properties", "PropertiesChanged", V("(sa{sv}as)", (interface, {k: V("b", v) for k, v in values.items()}, [])))

    def pair(bus, sender, path, call):
        """Asks the caller's agent, as BlueZ does."""
        kind = kinds[path]
        change(bus, path, Connected=True)  # the link comes first
        open_pairings[path] = call

        def finish(error=None):
            if open_pairings.pop(path, None) is not call:
                return
            if error:
                change(bus, path, Connected=False)
                call.return_dbus_error("org.bluez.Error." + error, error)
            else:
                change(bus, path, Paired=True, Bonded=True)
                call.return_value(None)

        def ask(method, args, then):
            def over(b, result):
                try:
                    then(b.call_finish(result).unpack())
                except GLib.Error as e:
                    out.write("%s %s\n" % (method, Gio.DBusError.get_remote_error(e)))
                    finish("AuthenticationRejected")
            bus.call(sender, agents[sender], "org.bluez.Agent1", method, args, None, 0, 100000, None, over)

        if kind == "nothing":
            GLib.timeout_add(300, lambda: finish())
        elif kind == "confirm":
            # a question about another device comes in between and must not be answered with yes
            other = hci + "/dev_" + "AA_00_00_00_00_05"

            def stranger(b, result):
                try:
                    b.call_finish(result)
                    out.write("stranger let in\n")
                except GLib.Error:
                    out.write("stranger refused\n")
            ask("RequestConfirmation", V("(ou)", (path, 12345)), lambda got: finish())
            bus.call(sender, agents[sender], "org.bluez.Agent1", "RequestAuthorization", V("(o)", (other,)), None, 0, 5000, None, stranger)
        elif kind == "pin":
            ask("RequestPinCode", V("(o)", (path,)), lambda got: finish(None if got[0] == PIN else "AuthenticationFailed"))
        elif kind == "passkey":
            ask("RequestPasskey", V("(o)", (path,)), lambda got: finish(None if got[0] == PASSKEY else "AuthenticationFailed"))
        elif kind == "authorize":
            ask("RequestAuthorization", V("(o)", (path,)), lambda got: finish())
        elif kind == "show":
            for n, entered in enumerate((0, 3, 6)):
                GLib.timeout_add(100 + n * 1200, lambda entered=entered: ask("DisplayPasskey", V("(ouq)", (path, 4242, entered)), lambda got: None))
            GLib.timeout_add(3600, lambda: finish())

    def called(bus, sender, path, interface, method, args, call):
        args = args.unpack() if args else ()
        if interface.startswith("org.bluez"):
            out.write("%s %s\n" % (method, args[1] if method == "RegisterAgent" else path[-2:]))
        if method == "GetManagedObjects":
            return call.return_value(V("(a{oa{sa{sv}}})", ({p: {i: props} for p, (i, props) in objects.items()},)))
        if method == "GetAll":
            return call.return_value(V("(a{sv})", (objects[path][1],)))
        if method == "Get":
            return call.return_value(V("(v)", (objects[path][1][args[1]],)))
        if method == "Set":
            out.write("%s %s %s\n" % (args[1], args[2], path[-2:]))
            change(bus, path, **{args[1]: args[2]})
        elif method == "RegisterAgent":
            agents[sender] = args[0]
        elif method == "Pair":
            return pair(bus, sender, path, call)
        elif method == "CancelPairing":
            waiting = open_pairings.pop(path, None)
            if waiting:
                change(bus, path, Connected=False)
                waiting.return_dbus_error("org.bluez.Error.AuthenticationCanceled", "Canceled")
        elif method in ("Connect", "Disconnect"):
            change(bus, path, Connected=method == "Connect")
        elif method.endswith("Discovery"):
            change(bus, path, Discovering=method == "StartDiscovery")
        call.return_value(None)

    def acquired(bus, name):
        bus.register_object("/", faces["org.freedesktop.DBus.ObjectManager"], called, None, None)
        bus.register_object("/org/bluez", faces["org.bluez.AgentManager1"], called, None, None)
        for path, (interface, props) in objects.items():
            bus.register_object(path, faces[interface], called, None, None)
            bus.register_object(path, faces["org.freedesktop.DBus.Properties"], called, None, None)

    Gio.bus_own_name(Gio.BusType.SYSTEM, "org.bluez", 0, acquired, lambda *a: print("ready", flush=True), lambda *a: os._exit(1))
    GLib.MainLoop().run()


def main():
    try:
        import gi  # noqa: F401
    except ImportError:
        print("skipped, no python-gobject")
        return
    tmp = Path(tempfile.mkdtemp())
    bus = subprocess.Popen(["dbus-daemon", "--session", "--nofork", "--print-address"], stdout=subprocess.PIPE, text=True)
    env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS=bus.stdout.readline().strip())
    log = tmp / "log"
    fake = subprocess.Popen([sys.executable, __file__, "serve", str(log)], env=env, stdout=subprocess.PIPE, text=True)
    assert fake.stdout.readline().strip() == "ready"
    address = {kind: a for a, (_, _, kind) in DEVICES.items()}

    def pair(kind, *answers, args=None):
        """What the script said, with `answers` given to its questions in turn; None closes its stdin instead."""
        log.write_text("")
        p = subprocess.Popen([sys.executable, SCRIPT, args or address[kind]], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        said, answers = [], list(answers)
        if kind == "never":
            p.stdin.close()
        for line in p.stdout:
            event = json.loads(line)
            said.append(event)
            if event.get("ask") and event["ask"] != "show":
                while answers:
                    a = answers.pop(0)
                    if a is None:
                        p.stdin.close()
                        break
                    p.stdin.write(json.dumps({"answer": a}) + "\n")
                    p.stdin.flush()
        return said, p.wait(10), log.read_text().split("\n")

    done, gone = {"done": True, "connected": True}, {"ask": ""}
    try:
        said, code, did = pair("nothing")
        assert said == [done] and code == 0, said
        assert did[:2] == ["RegisterAgent KeyboardDisplay", "Pair 05"] and "Trusted True 05" in did and "Connect 05" in did, did

        said, code, did = pair("confirm", True)
        assert said == [{"ask": "confirm", "code": "012345"}, gone, done], said
        assert "stranger refused" in did, "another device's question was answered: %s" % did
        said, code, did = pair("confirm", False)
        assert said[1:] == [gone, {"error": "Cancelled"}] and code == 1 and "Trusted True 01" not in did, (said, did)

        assert pair("pin", "", "x" * 17, True, "0000")[0] == [{"ask": "pin"}, gone, done], "unusable answers leave the question open"
        said, code, did = pair("pin", "1111")
        assert said[-1] == {"error": "The code didn't match"} and "Connect 02" not in did, (said, did)
        assert pair("passkey", "12a", "1234567", "001234")[0] == [{"ask": "passkey"}, gone, done]
        assert pair("authorize", True)[0] == [{"ask": "authorize"}, gone, done]
        assert pair("authorize", False)[0][-1] == {"error": "Cancelled"}
        assert pair("show")[0] == [{"ask": "show", "code": "004242", "entered": n} for n in (0, 3, 6)] + [gone, done]

        said, code, did = pair("pin", None)  # cancelled, or the pill died, with the question open
        assert said[-1] == {"error": "Cancelled"} and "CancelPairing 02" in did and "Connect 02" not in did, (said, did)
        said, code, did = pair("never")
        assert said == [{"error": "Cancelled"}], said
        assert pair("nothing", args="AA:00:00:00:00:99")[0] == [{"error": "It is out of reach"}]

        slow = "import sys; sys.path.insert(0, %r); import importlib as i; m = i.import_module('bt-pair'); m.QUIET = m.ASKING = 1; sys.exit(m.Pairing(%r).run())"
        quiet, held = os.pipe()  # stays open and says nothing
        for kind in ("never", "pin"):
            p = subprocess.run([sys.executable, "-B", "-c", slow % (str(HERE), address[kind])], env=env, stdin=quiet, capture_output=True, text=True, timeout=10)
            assert json.loads(p.stdout.split("\n")[-2]) == {"error": "It took too long"}, p
    finally:
        fake.terminate()
        bus.terminate()
    print("ok")


if __name__ == "__main__":
    serve(sys.argv[2]) if sys.argv[1:2] == ["serve"] else main()
