#!/usr/bin/env python3
"""Self-test for askagent.py's limits. Never talks to a model, the web or the user's session."""
import io
import json
import sys
import tempfile
from contextlib import redirect_stdout
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import askagent as a


def quiet(fn, *args):
    out = io.StringIO()
    with redirect_stdout(out):
        r = fn(*args)
    return r, [json.loads(l) for l in out.getvalue().splitlines()]


def main():
    for c in ("systemctl --user restart pipewire", "pkill firefox", "mkdir -p /tmp/a", "playerctl next", "bluetoothctl power on"):
        assert a.runnable(c)[0], c
    for c in ("sudo systemctl restart bluetooth", "systemctl restart bluetooth", "rm x", "bash -c 'rm x'", "pkill -9 -u someone", "pkill .*",
              "systemctl --user restart a; rm x", "systemctl --user start $(rm x)", "systemctl --user -H evil restart a", "mkdir -m 777 a",
              "hyprctl dispatch 'hl.dsp.exec_cmd(1)'", "nmcli connection delete x", "mkdir a\nrm b", "pactl load-module x", "", "env rm x", "/bin/rm x"):
        assert not a.runnable(c)[0], c

    st = {"urls": {"https://ok.example/a"}, "manual": False}
    for c in ("rm -rf ~/x", "sudo rm x", "find . -delete", "ls; rm x", "git clean -fd", "/usr/bin/rm x"):
        r, out = quiet(a.suggest_command, st, c, "")
        assert r.startswith("Refused") and not out, c
    r, out = quiet(a.suggest_command, st, "sudo pacman -Syu", "")
    assert out == [{"manual": "sudo pacman -Syu", "why": ""}] and r.startswith("Not run")

    ran = []
    real, a.output = a.output, lambda cmd, t=0: (ran.append(cmd), (0, ""))[1]
    for answer, count in (({}, 0), ({"ok": False}, 0), ({"ok": "yes"}, 0), ({"ok": True}, 1)):
        a.listen = lambda answer=answer: answer
        quiet(a.suggest_command, st, "playerctl next", "")
        assert len(ran) == count, answer
    a.output = real

    assert a.allowed(st, "https://ok.example/a/") and not a.allowed(st, "https://ok.example/a?leak=1")
    for u in ("http://127.0.0.1:11434/", "http://192.168.0.1/", "http://localhost/", "file:///etc/passwd", "http://[::1]/"):
        assert not a.public(u), u

    home = a.HOME
    for p in ("~/.ssh/config", "~/.ssh/id_ed25519", "~/x/.env", "~/my-passwords.txt", "~/.mozilla/firefox/x", "/etc/shadow", "~/.claude.json", "~/.bash_history"):
        assert a.local(p)[0] is None, p
    assert "outside" in a.local("/proc/self/environ")[1]
    with tempfile.TemporaryDirectory() as d:
        link = Path(d) / "innocent.txt"
        link.symlink_to(home / ".ssh")
        assert a.local(str(link))[0] is None, "a link doesn't get around it"
        script = Path(d) / "notes.txt"
        script.write_text("#!/bin/sh\n")
        assert a.open_path(st, str(script)).startswith("Refused")
        log = Path(d) / "x.log"
        log.write_text("a\n" * 9000 + "the end")
        assert quiet(a.read_file, st, str(log))[0].endswith("the end")

    with tempfile.TemporaryDirectory() as d:
        a.HOME, home = Path(d).resolve(), a.HOME
        for name, size, days in (("Downloads/big film.mkv", 3_000_000, 1), ("Downloads/old film.mkv", 10, 400), ("Downloads/note.txt", 10, 2),
                                 (".config/app/app.conf", 10, 1), (".config/restic/env", 10, 1), ("x/my-token.txt", 10, 1)):
            f = a.HOME / name
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_text("needle port=8080\npassword = hunter2\n" + "x" * size)
            when = a.time.time() - days * 86400
            a.os.utime(f, (when, when))
        find = lambda **k: quiet(a.act, st, "search_files", k)[0]
        assert "big film" in find(kind="video", larger_than_mb=2) and "old film" not in find(kind="video", larger_than_mb=2)
        assert "old film" in find(older_than_days=300) and "big film" not in find(older_than_days=300)
        assert "note.txt" in find(newer_than_days="7", folder="downloads", kind="txt")
        assert find(folder="Downloads", sort="oldest").splitlines()[1].count("old film")
        assert "app.conf" in find(words="app") and "app.conf" in find(folder=".config", kind="conf")
        inside, _ = quiet(a.act, st, "search_inside", {"text": "needle"})
        assert "app.conf" in inside and "note.txt" in inside and "restic" not in inside and "my-token" not in inside, inside
        assert "note.txt" in quiet(a.act, st, "search_inside", {"text": "needle", "kind": "text"})[0]
        (a.HOME / "repo/hypr").mkdir(parents=True)
        (a.HOME / "repo/hypr/monitors.lua").write_text("needle")
        (a.HOME / ".config/hypr").symlink_to(a.HOME / "repo/hypr")
        assert "monitors.lua" in quiet(a.act, st, "search_inside", {"text": "needle", "folder": ".config"})[0], "linked settings"
        assert "monitors.lua" in find(words="monitors", kind="config", folder=".config")
        inside, _ = quiet(a.act, st, "search_inside", {"text": "password"})
        assert "hunter2" not in inside and "[hidden]" in inside, inside
        assert "hunter2" not in quiet(a.act, st, "read_file", {"path": str(a.HOME / "Downloads/note.txt")})[0]
        a.HOME = home

    apps = {"org.gnome.Nautilus": ("Files", "File Manager", "nautilus"), "spotify": ("Spotify", "", "spotify"),
            "steam": ("Steam", "", "steam"), "code": ("VSCodium", "Text Editor", "codium")}
    assert a.match_app("spotify", apps)[0] == "spotify"
    assert a.match_app("nautilus", apps)[0] == "org.gnome.Nautilus"
    assert a.match_app("File Manager", apps)[0] == "org.gnome.Nautilus"
    assert a.match_app("nothing here", apps) == (None, [])

    assert quiet(a.act, st, "set_timer", {"seconds": 720, "label": "pizza"})[1][0]["timer"] == {"seconds": 720, "label": "pizza"}
    assert a.act(st, "set_timer", {"seconds": 999999, "label": "x"}).startswith("Refused")
    status, out = quiet(a.act, st, "system_status", {})
    assert "CPU: " in status and "Memory (RAM): " in status and "Disk: " in status and out[-1]["step"], status
    assert a.act(st, "nope", {}) == "There is no such tool."
    assert a.act(st, "open_app", {"wrong": 1}).startswith("Wrong")
    assert {f["function"]["name"] for f in a.TOOLS} == set(a.DO), "every tool the model sees exists"
    asked = []
    a.spotify_ready, a.spotify = lambda: True, lambda js, t=0: (asked.append(js), json.dumps({"uri": "u", "name": "N", "by": "", "kind": "album"}) if "RootlistAPI" in js else True)[1]
    assert "Now playing N" in quiet(a.act, st, "play_music", {"what": 'x"); alert(1); ("', "kind": "track"})[0]
    assert json.dumps('x"); alert(1); ("') + ', kind = "song"' in asked[0], "a name can't become script"
    chat = a.chat
    for reply, tool, warned in (("Safe to remove.", "system_status", True), ("CPU is idle.", "system_status", False), ("Remove the comma.", None, False)):
        turns = [("", [{"function": {"name": tool, "arguments": {}}}])] if tool else []
        turns.append((reply, []))
        a.chat = lambda *_: turns.pop(0)
        _, out = quiet(a.run, {"instruction": "x", "model": "m"})
        assert any(a.DELETE_WARNING in e.get("t", "") for e in out) == warned, reply
    a.chat = chat
    print("ok")


if __name__ == "__main__":
    main()
