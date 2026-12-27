#!/usr/bin/env python3
"""
Pairs one Bluetooth device and passes on what it asks along the way, for the pill's Bluetooth panel and Settings.

  bt-pair.py <address>

BlueZ sends the questions of a pairing to the agent of whoever started it, so this script is one for as long as it runs. It
answers only for the device it was started for, and only with what comes in: anything else is turned down. Afterwards the
device is trusted, so it may connect by itself, and connected.

Out, one JSON object a line:
  {"ask": "confirm", "code": "012345"}               does the device show the same number?
  {"ask": "pin"} / {"ask": "passkey"}                a code to type in here: up to 16 characters / 6 digits
  {"ask": "authorize"}                               may it pair, without any code?
  {"ask": "show", "code": "012345", "entered": 2}    a code to type on the device, and how much of it is in
  {"ask": ""}                                        the question is off the table
  {"done": true, "connected": true} / {"error": "It took too long"}, "Cancelled" when the user said no
In: {"answer": true | false | "1234"}. When stdin closes, because it was cancelled or the pill died, the pairing stops.

Without python-gobject the pairing goes through bluetoothctl, which can only do devices that ask nothing.
"""

import json
import subprocess
import sys

try:
    from gi.repository import Gio, GLib
except ImportError:
    Gio = None

AGENT = "/org/pillbase/pair"
QUIET, ASKING = 30, 60  # seconds without a word from the device, or without an answer from the user

XML = """<node><interface name="org.bluez.Agent1">
<method name="Release"/><method name="Cancel"/>
<method name="RequestPinCode"><arg type="o" direction="in"/><arg type="s" direction="out"/></method>
<method name="RequestPasskey"><arg type="o" direction="in"/><arg type="u" direction="out"/></method>
<method name="DisplayPinCode"><arg type="o" direction="in"/><arg type="s" direction="in"/></method>
<method name="DisplayPasskey"><arg type="o" direction="in"/><arg type="u" direction="in"/><arg type="q" direction="in"/></method>
<method name="RequestConfirmation"><arg type="o" direction="in"/><arg type="u" direction="in"/></method>
<method name="RequestAuthorization"><arg type="o" direction="in"/></method>
<method name="AuthorizeService"><arg type="o" direction="in"/><arg type="s" direction="in"/></method>
</interface></node>"""

WHY = {
    "AuthenticationFailed": "The code didn't match",
    "AuthenticationRejected": "The device said no",
    "AuthenticationTimeout": "It took too long",
    "ConnectionAttemptFailed": "Couldn't reach it, is it in pairing mode?",
    "UnknownObject": "It is out of reach",
    "ServiceUnknown": "Bluetooth isn't running",
}


def say(**event):
    print(json.dumps(event), flush=True)


class Pairing:
    def __init__(self, address):
        self.address = address
        self.loop = GLib.MainLoop()
        self.device = None
        self.waiting = None  # the question on the table: (kind, D-Bus invocation)
        self.pairing = self.bonded = self.refused = False
        self.timer = 0
        self.code = 1
        self.unread = b""

    def call(self, path, interface, method, args=None, then=None):
        """`then` gets the short name of the error, or None."""
        def over(bus, result):
            why = None
            try:
                bus.call_finish(result)
            except GLib.Error as e:
                why = (Gio.DBusError.get_remote_error(e) or "").rsplit(".", 1)[-1] or "Failed"
            then(why)
        self.bus.call("org.bluez", path, interface, method, args, None, Gio.DBusCallFlags.NONE, GLib.MAXINT32, None, over if then else None)

    def run(self):
        try:
            self.bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
            found = self.bus.call_sync("org.bluez", "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects", None, None, 0, 5000, None).unpack()[0]
        except GLib.Error:
            self.end("Bluetooth isn't running")
            return self.code
        self.device = next((path for path, has in found.items() if has.get("org.bluez.Device1", {}).get("Address", "").upper() == self.address.upper()), None)
        if not self.device:
            self.end("It is out of reach")
            return self.code
        self.bus.register_object(AGENT, Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], self.asked, None, None)
        GLib.io_add_watch(sys.stdin.fileno(), GLib.PRIORITY_DEFAULT, GLib.IO_IN | GLib.IO_HUP, self.read)
        self.wait(QUIET)
        self.call("/org/bluez", "org.bluez.AgentManager1", "RegisterAgent", GLib.Variant("(os)", (AGENT, "KeyboardDisplay")), self.registered)
        self.loop.run()
        return self.code

    # -- the pairing, step by step

    def registered(self, why):
        if why:
            return self.end(WHY.get(why, "Pairing failed"))
        self.pairing = True
        self.call(self.device, "org.bluez.Device1", "Pair", None, self.paired)

    def paired(self, why):
        self.pairing = False
        self.withdraw()
        if why and why != "AlreadyExists":
            return self.end("Cancelled" if self.refused else WHY.get(why, "Pairing failed"))
        self.bonded = True
        self.wait(QUIET)
        trust = GLib.Variant("(ssv)", ("org.bluez.Device1", "Trusted", GLib.Variant("b", True)))
        self.call(self.device, "org.freedesktop.DBus.Properties", "Set", trust, lambda why: None)
        self.call(self.device, "org.bluez.Device1", "Connect", None, lambda why: self.end(connected=why in (None, "AlreadyConnected")))

    def end(self, error=None, connected=False):
        if not self.loop:
            return
        if self.pairing:
            self.pairing = False
            self.call(self.device, "org.bluez.Device1", "CancelPairing")
        self.withdraw()
        if error is None:
            say(done=True, connected=connected)
            self.code = 0
        else:
            say(error=error)
        if self.device:
            self.bus.flush_sync(None)
        self.loop.quit()
        self.loop = None

    def wait(self, seconds):
        if self.timer:
            GLib.source_remove(self.timer)
        self.timer = GLib.timeout_add_seconds(seconds, self.late)

    def late(self):
        self.timer = 0
        # paired but slow to connect is still paired
        self.end(None if self.bonded else "It took too long")
        return False

    # -- what the device asks

    def withdraw(self):
        """Takes the open question back; whoever still waits for its answer gets a no."""
        if not self.waiting:
            return
        call, self.waiting = self.waiting[1], None
        if call:
            call.return_dbus_error("org.bluez.Error.Canceled", "Canceled")
        say(ask="")

    def asked(self, bus, sender, path, interface, method, args, call):
        args = args.unpack()
        if method in ("Release", "Cancel"):
            self.withdraw()
            return call.return_value(None)
        if args[0] != self.device or not self.loop:
            return call.return_dbus_error("org.bluez.Error.Rejected", "Not the device being paired")
        if method == "AuthorizeService":  # the device the user just picked, connecting
            return call.return_value(None)
        self.wait(ASKING)
        if method.startswith("Display"):
            if self.waiting and self.waiting[1]:
                self.withdraw()
            self.waiting = ("show", None)
            code = args[1] if method == "DisplayPinCode" else "%06d" % args[1]
            say(ask="show", code=code, entered=args[2] if len(args) > 2 else 0)
            return call.return_value(None)
        self.withdraw()
        kind = {"RequestPinCode": "pin", "RequestPasskey": "passkey", "RequestConfirmation": "confirm"}.get(method, "authorize")
        self.waiting = (kind, call)
        say(ask=kind, **({"code": "%06d" % args[1]} if kind == "confirm" else {}))

    def read(self, fd, condition):
        data = sys.stdin.buffer.raw.read(4096) if condition & GLib.IO_IN else b""
        if not data:
            self.end("Cancelled")
            return False
        *lines, self.unread = (self.unread + data).split(b"\n")
        for line in lines:
            try:
                self.answer(json.loads(line)["answer"])
            except (ValueError, KeyError, TypeError):
                pass
        return True

    def answer(self, answer):
        kind, call = self.waiting or ("", None)
        if not call:
            return
        value = None
        if answer is not False:
            if kind == "pin":
                if not isinstance(answer, str) or not 1 <= len(answer.encode()) <= 16:
                    return  # stays on the table
                value = GLib.Variant("(s)", (answer,))
            elif kind == "passkey":
                if not isinstance(answer, str) or not (answer.isascii() and answer.isdigit() and len(answer) <= 6):
                    return
                value = GLib.Variant("(u)", (int(answer),))
            elif answer is not True:
                return
        self.waiting = None
        say(ask="")
        self.wait(QUIET)
        if answer is False:
            self.refused = True
            call.return_dbus_error("org.bluez.Error.Rejected", "Rejected")
        else:
            call.return_value(value)


def plain(address):
    """No agent of our own: devices that ask for a code fail."""
    def ctl(*args):
        try:
            return subprocess.run(["bluetoothctl", *args], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=QUIET).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            return False
    if not ctl("pair", address):
        say(error="Pairing failed. Devices with a code need python-gobject")
        return 1
    ctl("trust", address)
    say(done=True, connected=ctl("connect", address))
    return 0


def main():
    if len(sys.argv) != 2:
        print("usage: bt-pair.py <address>", file=sys.stderr)
        return 2
    return Pairing(sys.argv[1]).run() if Gio else plain(sys.argv[1])


if __name__ == "__main__":
    sys.exit(main())
