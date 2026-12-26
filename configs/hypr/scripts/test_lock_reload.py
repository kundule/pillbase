#!/usr/bin/env python3
"""
Self-check that a changed file never opens the lock: runs the real lock shell against a small stand-in compositor that
speaks just enough Wayland to be locked. Nothing here reaches the real session, its lock or the session bus.
"""
import os
import select
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

LOCK = Path(__file__).resolve().parent / "../../quickshell/lock"
GLOBALS = [("wl_compositor", 5), ("wl_shm", 1), ("wl_output", 4), ("ext_session_lock_manager_v1", 1), ("wl_subcompositor", 1), ("xdg_wm_base", 1)]


def text(value):
    raw = value.encode() + b"\0"
    return struct.pack("<I", len(raw)) + raw + b"\0" * (-len(raw) % 4)


class Client:
    def __init__(self, sock, seen):
        self.sock, self.seen = sock, seen
        self.kinds, self.buffer, self.frames, self.attached, self.serial = {1: "wl_display"}, b"", [], {}, 1

    def event(self, target, op, payload=b""):
        try:
            self.sock.sendall(struct.pack("<IHH", target, op, 8 + len(payload)) + payload)
        except OSError:
            pass

    def request(self, target, op, payload):
        kind = self.kinds.get(target)
        arg = lambda n: struct.unpack_from("<I", payload, 4 * n)[0]
        if kind == "wl_display" and op == 0:
            self.event(arg(0), 0, struct.pack("<I", self.serial))
            self.event(1, 1, struct.pack("<I", arg(0)))
        elif kind == "wl_display":
            self.kinds[arg(0)] = "wl_registry"
            for n, (name, version) in enumerate(GLOBALS, 1):
                self.event(arg(0), 0, struct.pack("<I", n) + text(name) + struct.pack("<I", version))
        elif kind == "wl_registry":
            size = arg(1)
            name = payload[8:8 + size - 1].decode()
            new = struct.unpack_from("<I", payload, 12 + size + (-size % 4))[0]
            self.kinds[new] = name
            if name == "wl_shm":
                self.event(new, 0, struct.pack("<I", 0))
                self.event(new, 0, struct.pack("<I", 1))
            elif name == "wl_output":
                self.event(new, 0, struct.pack("<iiiii", 0, 0, 600, 340, 0) + text("x") + text("y") + struct.pack("<i", 0))
                self.event(new, 1, struct.pack("<Iiii", 3, 640, 360, 60000))
                self.event(new, 3, struct.pack("<i", 1))
                self.event(new, 4, text("FAKE-1"))
                self.event(new, 2)
        elif kind == "wl_compositor":
            self.kinds[arg(0)] = "wl_surface" if op == 0 else "wl_region"
        elif kind == "wl_shm":
            self.kinds[arg(0)] = "wl_shm_pool"
        elif kind == "wl_shm_pool" and op == 0:
            self.kinds[arg(0)] = "wl_buffer"
        elif kind == "wl_surface":
            if op == 1 and arg(0):
                self.attached[target] = arg(0)
            elif op == 3:
                self.frames.append(arg(0))
            elif op == 6 and target in self.attached:
                self.event(self.attached.pop(target), 0)
        elif kind == "ext_session_lock_manager_v1" and op == 1:
            self.kinds[arg(0)] = "ext_session_lock_v1"
            self.seen.append("lock")
            self.event(arg(0), 0)
        elif kind == "ext_session_lock_v1" and op == 1:
            self.kinds[arg(0)] = "ext_session_lock_surface_v1"
            self.serial += 1
            self.event(arg(0), 0, struct.pack("<III", self.serial, 640, 360))
        elif kind == "ext_session_lock_v1" and op == 2:
            self.seen.append("unlock")

    def read(self):
        try:
            data, _, _, _ = self.sock.recvmsg(65536, socket.CMSG_SPACE(4 * 28))
        except OSError:
            data = b""
        self.buffer += data
        while len(self.buffer) >= 8:
            target, op, size = struct.unpack_from("<IHH", self.buffer)
            if len(self.buffer) < size:
                break
            payload, self.buffer = self.buffer[8:size], self.buffer[size:]
            self.request(target, op, payload)
        return bool(data)


def main():
    if not shutil.which("quickshell"):
        print("skipped, no quickshell")
        return 0
    tmp = Path(tempfile.mkdtemp())
    run, home, stubs = tmp / "run", tmp / "home", tmp / "bin"
    for folder in (run, home, stubs):
        folder.mkdir(mode=0o700)
    shutil.copytree(LOCK, tmp / "lock")
    for name, body in (("hyprctl", "[ \"$1\" = locked ] && echo false"), ("cava", "exit 1")):
        (stubs / name).write_text(f"#!/bin/sh\n{body}\nexit 0\n")
        (stubs / name).chmod(0o755)
    server = socket.socket(socket.AF_UNIX)
    server.bind(str(run / "wl"))
    server.listen(4)
    env = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE")}
    env.update(HOME=str(home), PATH=f"{stubs}:{env['PATH']}", WAYLAND_DISPLAY=str(run / "wl"), XDG_RUNTIME_DIR=str(run),
               XDG_CONFIG_HOME=str(home / ".config"), XDG_STATE_HOME=str(home / "state"), XDG_CACHE_HOME=str(home / "cache"),
               XDG_DATA_HOME=str(home / "data"), DBUS_SESSION_BUS_ADDRESS=f"unix:path={tmp}/no-bus",
               QT_QPA_PLATFORM="wayland", QT_QUICK_BACKEND="software")
    log = open(tmp / "log", "w+")
    shell = subprocess.Popen(["quickshell", "-p", str(tmp / "lock"), "--no-color"], env=env, stdout=log, stderr=log)
    seen, clients = [], {}

    def serve(seconds, until=lambda: False):
        end = time.time() + seconds
        while time.time() < end and not until():
            for sock in select.select([server, *clients], [], [], 0.016)[0]:
                if sock is server:
                    new, _ = server.accept()
                    clients[new] = Client(new, seen)
                elif not clients[sock].read():
                    del clients[sock]
            for client in clients.values():
                frames, client.frames = client.frames, []
                for frame in frames:
                    client.event(frame, 0, struct.pack("<I", int(time.time() * 1000) & 0xffffffff))
                    client.event(1, 1, struct.pack("<I", frame))
        return until()

    def loads():
        log.flush()
        return (tmp / "log").read_text().count("Configuration Loaded")

    try:
        flag = run / "pillbase-locked"
        assert serve(10, lambda: loads() == 1), "the shell starts:\n" + (tmp / "log").read_text()
        serve(1.5)
        with open(tmp / "lock/Content.qml", "a") as f:
            f.write("// changed while unlocked\n")
        assert serve(6, lambda: loads() == 2), "a change still reloads an unlocked shell, or this test proves nothing"
        serve(1.5)
        (run / "pillbase-lock-trigger").write_text(str(time.time_ns()))
        assert serve(8, lambda: flag.exists() and flag.read_text() == "1"), "it locks:\n" + (tmp / "log").read_text()
        for name in ("Content.qml", "shell.qml"):
            with open(tmp / "lock" / name, "a") as f:
                f.write("// changed while locked\n")
            serve(2.5)
        assert seen == ["lock"], f"a changed file opened the lock: {seen}"
        assert flag.read_text() == "1" and shell.poll() is None
    finally:
        shell.kill()
        shell.wait()
        shutil.rmtree(tmp, ignore_errors=True)
    print("a changed file never opens the lock: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
