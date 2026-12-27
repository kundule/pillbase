#!/usr/bin/env python3
"""Asks the pill what to share when an app wants the screen, and Hyprland's own picker when the pill can't answer.

xdg-desktop-portal-hyprland runs this when ~/.config/hypr/xdph.conf names it:

    screencopy {
        custom_picker_binary = /home/YOU/.config/hypr/scripts/share-pick.py
    }

What the portal gives and wants back (its 1.5.0: src/shared/ScreencopyShared.cpp):
  --allow-token                    "remember this" starts switched on
  XDPH_WINDOW_SHARING_LIST         ID[HC>]class[HT>]title[HE>]window address[HA>], repeated
  XDPH_OUTPUT_SHARING_LIST         LENGTH:name:x:y:width:height; repeated, lengths in bytes
  XDPH_WORKSPACE_SHARING_LIST_V3   ID[HN>]LENGTH:name[HM>]COUNT:LENGTH:output...[HE>], repeated
  stdout                           [SELECTION]FLAGS/screen:NAME, window:ID, workspace-id:ID or region:OUTPUT@x,y,w,h
                                   The flag r lets the app come back without asking. Without that line nothing is shared.

The portal waits for this program and does nothing else meanwhile, so every wait here ends by itself. The pill talks
over a socket: if it dies, the connection drops, and if it freezes, its once-a-second beat stops.
"""

import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

ANSWER = 2      # seconds for the pill to take the request and show the picker
BEAT = 5        # without a sign of life, once it shows
PATIENCE = 180  # for the person to choose; after that nothing is shared
STOCK = "hyprland-share-picker"


class NoPill(Exception):
    """The pill can't do this one."""


def windows(raw):
    out = []
    while raw:
        fields = []
        for mark in (b"[HC>]", b"[HT>]", b"[HE>]", b"[HA>]"):
            field, found, raw = raw.partition(mark)
            if not found:
                return out
            fields.append(field.decode(errors="replace"))
        if fields[0].isdecimal():
            out.append({"id": fields[0], "app": fields[1], "title": fields[2], "address": int(fields[3]) if fields[3].isdecimal() else 0})
    return out


def sized(raw):
    """LENGTH:text, and what follows it."""
    length, _, raw = raw.partition(b":")
    n = int(length)
    if n < 0 or n > len(raw):
        raise ValueError("cut short")
    return raw[:n].decode(errors="replace"), raw[n:]


def outputs(raw):
    out = []
    try:
        while raw:
            name, raw = sized(raw)
            box, _, raw = raw.partition(b";")
            x, y, w, h = (int(v) for v in box[1:].split(b":"))
            out.append({"name": name, "x": x, "y": y, "w": w, "h": h})
    except ValueError:
        pass
    return out


def workspaces(raw):
    out = []
    try:
        while raw:
            ident, _, raw = raw.partition(b"[HN>]")
            name, raw = sized(raw)
            count, _, raw = raw.removeprefix(b"[HM>]").partition(b":")
            on = []
            for _ in range(int(count)):
                screen, raw = sized(raw)
                on.append(screen)
            if not raw.startswith(b"[HE>]"):
                break
            raw = raw[5:]
            out.append({"id": str(int(ident)), "name": name, "outputs": on})
    except ValueError:
        pass
    return out


def hypr(what):
    try:
        return json.loads(subprocess.run(["hyprctl", "-j", what], capture_output=True, timeout=1).stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return []


def place(wins):
    """Adds where each window is, topmost first. One that is not on a screen now gets no box, and can be picked by name."""
    monitors = hypr("monitors")
    shown = {m["activeWorkspace"]["name"] for m in monitors}
    special = {m["specialWorkspace"]["name"] for m in monitors} - {""}
    clients = {int(c["address"], 16): c for c in hypr("clients")}

    def height(w):
        c = clients.get(w["address"])
        # hyprctl does not tell the real stacking: special workspaces lie on top, then fullscreen, floating and tiled windows
        return (c["workspace"]["name"] not in special, not c["fullscreen"], not (c["floating"] or c["pinned"]), c["focusHistoryID"]) if c else (True,) * 4

    for w in wins:
        c = clients.get(w["address"])
        if c and c["mapped"] and not c["hidden"] and (c["pinned"] or c["workspace"]["name"] in shown | special):
            w["box"] = c["at"] + c["size"]
        if c:
            w["workspace"] = c["workspace"]["name"]
    return sorted(wins, key=height)


def ask(request):
    """The pill's answer as the portal wants it, or "" when the person chose nothing."""
    # short, because a socket's path may have only 107 characters
    folder = tempfile.mkdtemp(prefix="pillbase-share-", dir=os.environ.get("XDG_RUNTIME_DIR"))
    path = os.path.join(folder, "s")
    server = socket.socket(socket.AF_UNIX)
    try:
        server.bind(path)
        server.listen(1)
        server.settimeout(ANSWER)
        said = subprocess.run(["qs", "-c", "pill", "ipc", "call", "share", "pick", path], capture_output=True, text=True, timeout=ANSWER)
        if said.returncode or said.stdout.strip() != "ok":
            raise NoPill("it said %r" % (said.stdout + said.stderr).strip()[-200:])
        pill = server.accept()[0]
        with pill:
            pill.settimeout(ANSWER)
            pill.sendall(json.dumps(request).encode() + b"\n")
            return listen(pill, request)
    except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError) as e:
        raise NoPill(repr(e)) from None
    finally:
        server.close()
        shutil.rmtree(folder, ignore_errors=True)


def listen(pill, request):
    began, heard, data = time.monotonic(), time.monotonic(), b""
    wait = ANSWER
    while True:
        now = time.monotonic()
        if now - began > PATIENCE:
            return ""
        if now - heard > wait:
            raise NoPill("it stopped answering")
        pill.settimeout(max(0.05, min(heard + wait - now, began + PATIENCE - now)))
        try:
            part = pill.recv(4096)
        except TimeoutError:
            continue
        if not part:
            raise NoPill("it went away")
        data += part
        while b"\n" in data:
            line, data = data.split(b"\n", 1)
            said = json.loads(line)
            if said.get("shown"):
                heard, wait = time.monotonic(), BEAT
            if "pick" in said:
                return answer(said, request)


def answer(said, request):
    """Only what the portal offered goes back to it."""
    pick = said["pick"]
    if pick is None:
        return ""
    kind = pick["kind"]
    if kind == "screen" and any(o["name"] == pick["name"] for o in request["outputs"]):
        what = "screen:" + pick["name"]
    elif kind == "window" and any(w["id"] == pick["id"] for w in request["windows"]):
        what = "window:" + pick["id"]
    elif kind == "workspace" and any(w["id"] == pick["id"] for w in request["workspaces"]):
        what = "workspace-id:" + pick["id"]
    elif kind == "region":
        screen = [o for o in request["outputs"] if o["name"] == pick["name"]][:1]
        x, y, w, h = (int(pick[k]) for k in "xywh")
        if not screen or x < 0 or y < 0 or w < 1 or h < 1 or x + w > screen[0]["w"] or y + h > screen[0]["h"]:
            raise NoPill("an area off the screen")
        what = "region:%s@%d,%d,%d,%d" % (pick["name"], x, y, w, h)
    else:
        raise NoPill("it chose something that was not offered")
    return "[SELECTION]%s/%s" % ("r" if said.get("remember") else "", what)


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))  # so that the socket's folder still goes
    try:
        wins = windows(os.environb.get(b"XDPH_WINDOW_SHARING_LIST", b""))
        try:
            wins = place(wins)
        except (KeyError, TypeError, ValueError) as e:  # another Hyprland's words for it: every window is still there by name
            print("share-pick: can't tell where the windows are: %r" % e, file=sys.stderr)
        request = {
            "remember": "--allow-token" in sys.argv[1:],
            "windows": wins,
            "outputs": outputs(os.environb.get(b"XDPH_OUTPUT_SHARING_LIST", b"")),
            "workspaces": workspaces(os.environb.get(b"XDPH_WORKSPACE_SHARING_LIST_V3", b"")),
        }
        if not request["outputs"]:
            raise NoPill("no screens listed")
        got = ask(request)
    except Exception as e:  # whatever went wrong, the app still gets a picker
        print("share-pick: Hyprland's own picker instead: %s" % e, file=sys.stderr, flush=True)
        try:
            # the same arguments and environment this got; the limit is for one left open and forgotten
            os.execvp("timeout", ["timeout", "600", STOCK] + sys.argv[1:])
        except OSError as gone:
            print("share-pick: %s" % gone, file=sys.stderr)
            return 1
    if got:
        print(got, flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
