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
    for p in ("~/.ssh/config", "~/.ssh/id_ed25519", "~/x/.env", "~/my-passwords.txt", "~/.mozilla/firefox/x", "/etc/shadow", "~/.claude.json", "~/.bash_history",
              "~/.local/share/pillbase-dictate/history.json", "~/.cache/pillbase/shot-index.json", "~/.cache/cliphist/db", "~/.config/mozilla/x",
              "~/.config/zen/x", "~/.config/google-chrome-beta/x", "~/.thunderbird/x", "~/.var/app/org.mozilla.firefox/x"):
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

    with tempfile.TemporaryDirectory() as d:
        a.HOME, home = Path(d).resolve(), a.HOME
        for name in ("Backup 12:30/secrets/keys.txt", "Backup 12:30/ok.txt"):
            (a.HOME / name).parent.mkdir(parents=True, exist_ok=True)
            (a.HOME / name).write_text("needle")
        inside, _ = quiet(a.act, st, "search_inside", {"text": "needle"})
        assert "ok.txt" in inside and "keys.txt" not in inside, "a colon in a folder name hides nothing"
        a.HOME = home

    # passwords stay hidden in all the ways they are written, and ordinary text stays readable
    for text in ("DB_PASS=hunter2", "dbpass=hunter2", "pwd: hunter2", "psk=hunter2", "aws_access_key=hunter2", "password: fake hunter2 staple",
                 "password = fake hunter2 staple", 'password="fake hunter2"', r'"password": "a\"hunter2"', "password: 'hunter2", "password:\n  hunter2",
                 "api key: hunter2", "token: a,hunter2", "Authorization: Bearer hunter2", "session_id=hunter2", "'password' => 'hunter2'",
                 "postgres://u:hunter2@h/db", "postgres://u:p@hunter2@h", "redis://:hunter2@h", "https://ghp_hunter2hunter2hunter2@github.com/x",
                 "-----BEGIN OPENSSH PRIVATE KEY-----\nhunter2\n-----END OPENSSH PRIVATE KEY-----", "-----BEGIN PRIVATE KEY-----\nhunter2",
                 "hunter2\n-----END RSA PRIVATE KEY-----"):
        assert "hunter2" not in a.hide(text) and "[hidden]" in a.hide(text) and a.hide(a.hide(text)) == a.hide(text), (text, a.hide(text))
    for text in ("sudo[1]: u : TTY=pts/1 ; PWD=/home/u ; USER=root ; COMMAND=/usr/bin/pacman -Syu", "bypass: enabled", "Author: Jane Doe",
                 "SyntaxError: Unexpected token: foo at line 5", "prompt tokens: 512, 3.1 s", "https://example.com:8080/a@b", "ssh://git@github.com/x",
                 "pam_unix(sudo:auth): authentication failure; logname= uid=1000", "authentication: failed for u", "wpa_supplicant: key-mgmt=wpa-psk",
                 "Dec 26 12:00:01 pc kernel: usb 1-2: device descriptor read/64, error -71", "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----",
                 "DB_PASS=\nHOST=example"):
        assert a.hide(text) in (text, "DB_PASS=\nHOST=example"), (text, a.hide(text))
    assert a.hide("level=info token=abc msg=started") == "level=info token=[hidden] msg=started"
    assert a.hide('{"token": "abc", "user": "x"}') == '{"token": [hidden], "user": "x"}'

    with tempfile.TemporaryDirectory() as d:
        a.HOME, home = Path(d).resolve(), a.HOME
        f = a.HOME / "app.conf"
        read = lambda: quiet(a.act, st, "read_file", {"path": str(f)})[0]
        inside = lambda text: quiet(a.act, st, "search_inside", {"text": text})[0]
        f.write_text("x\n" * 500 + "password=" + "s3cret " * 1300)
        assert "s3cret" not in read(), "the name is before the part that is shown"
        f.write_text("password=" + "s3cret " * 40000 + "\nthe end")
        assert "s3cret" not in read() and read().endswith("the end"), "and before the part that is read"
        f.write_text("s3cret " * 40000)
        assert "s3cret" not in read()
        f.write_text("API_KEY=hidhunter2\nport=8080\n" + "y" * 300 + " needle\n" + "Ab1+" * 16 + "\n")
        for guess in ("API_KEY=h", "hid", "API_KEY=z", "hunter", "Ab1+Ab"):
            assert inside(guess) == "No text file has that.", guess
        assert "port=8080" in inside("port=80") and "API_KEY=[hidden]" in inside("api_key") and "app.conf" in inside("needle")
        a.HOME = home

    # what may leave the computer
    sent, opened, real_open, real_popen, real_public, real_listen = [], [], a.urllib.request.urlopen, a.subprocess.Popen, a.public, a.listen

    class Reply(io.BytesIO):
        pass

    def fake_open(req, timeout=0):
        sent.append(json.loads(req.data)["params"]["arguments"]["query"])
        text = "Title: A\nURL: https://found.example/a\nText: hello\nURL: http://192.168.0.1/reboot"
        return Reply(json.dumps({"result": {"content": [{"text": text}]}}).encode())
    a.urllib.request.urlopen, a.subprocess.Popen = fake_open, lambda cmd, **_: opened.append(cmd[1])
    try:
        fresh = lambda said="": {"said": said, "typed": a.typed_addresses(said), "urls": a.typed_addresses(said), "manual": False, "private": False}
        s = fresh()
        a.listen = lambda: 1 / 0
        _, out = quiet(a.act, s, "web_search", {"query": "kernel news"})
        assert sent == ["kernel news"] and not any("confirm" in e for e in out), "nothing private: no question"
        assert a.act(s, "open_path", {"target": "http://192.168.0.1/reboot"}).startswith("Refused") and not opened, "planted home address"
        quiet(a.act, s, "read_log", {"service": "no such name"})
        assert s["private"]
        for answer, count in (({}, 1), ({"ok": False}, 1), ({"ok": "yes"}, 1), ({"ok": True}, 2)):
            a.listen = lambda answer=answer: answer
            r, out = quiet(a.act, s, "web_search", {"query": "my secret"})
            assert len(sent) == count and out[0]["confirm"] == "my secret" and out[0]["go"] == "Search", (answer, out)
            assert (r == a.SAID_NO) == (count == 1)
        a.public, a.listen = lambda u: True, lambda: {}
        assert quiet(a.act, s, "open_path", {"target": "https://found.example/a"})[0] == a.SAID_NO and not opened
        assert quiet(a.act, s, "read_page", {"url": "https://found.example/a"})[0] == a.SAID_NO
        s = dict(fresh("open youtube and http://192.168.0.5/x"), private=True)
        quiet(a.act, s, "open_path", {"target": "HTTP://192.168.0.5/x//"})
        quiet(a.act, s, "open_path", {"target": "https://YouTuBe.com"})
        assert opened == ["http://192.168.0.5/x", "https://youtube.com/"], "the user's own address, in the user's spelling, unasked"
        chat, a.chat = a.chat, lambda *_: ("fine", [])
        for req, private in (({}, False), ({"text": "x"}, True), ({"private": True}, True)):
            assert quiet(a.run, {"instruction": "x", "model": "m", **req})[1][-1]["private"] is private, req
        a.chat = chat
    finally:
        a.urllib.request.urlopen, a.subprocess.Popen, a.public, a.listen = real_open, real_popen, real_public, real_listen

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
    asked, listen = [], a.listen
    song = lambda name, by="", kind="song": {"uri": f"{kind}:{name}:{by}", "name": name, "by": by, "kind": kind}

    def music(args, *searches, reply=None):
        """What play_music says, prints, plays and leaves in its state, with Spotify answering these results."""
        left, st, played = list(searches), {}, []

        def spotify(js, t=0):
            asked.append(js)
            if "playUri" in js:
                played.append(js)
            return json.dumps(left.pop(0) if left else []) if "searchModalResults" in js else True
        a.spotify_ready, a.spotify, a.listen = lambda: True, spotify, lambda: reply or {}
        text, out = quiet(a.act, st, "play_music", args)
        return text, next((e["pick"] for e in out if "pick" in e), None), played, st

    evil = 'x"); alert(1); ("'
    text, pick, played, st = music({"what": evil, "kind": "track"})
    assert json.dumps(evil) in asked[0] and not played and st["misses"] == 1, "a name can't become script"
    queen = [song("Bohemian Rhapsody", "Queen"), song("Bohemian Rhapsody - Live Aid", "Queen"), song("Bohemian Rhapsody", "Pentatonix")]
    text, pick, played, st = music({"what": "bohemiam rapsodee"}, queen)
    assert "Now playing Bohemian Rhapsody by Queen" in text and pick is None, "misspelled, but clear"
    assert "by Pentatonix" in music({"what": "bohemian rapsody", "artist": "pentatonics"}, queen)[0], "the artist decides"
    hello = [song("Hello", "Cardi B"), song("Hello", "Adele"), song("Hello", "Lionel Richie")]
    text, pick, played, st = music({"what": "hello"}, hello, reply={"pick": 1})
    assert [p["by"] for p in pick] == ["Cardi B", "Adele", "Lionel Richie"] and "by Adele" in text, text
    for reply in ({"pick": -1}, {}, {"pick": 9}, {"pick": "1"}):
        text, pick, played, st = music({"what": "hello"}, hello, reply=reply)
        assert pick and not played and st["stop"], reply
    assert "the adele one" in music({"what": "hello"}, hello, reply={"text": "the adele one"})[0]
    text, pick, played, st = music({"what": "smels like ten spirt", "kind": "song"}, [song("Smells Like Teen Spirit", kind="playlist")],
                                   [song("Smells Like Teen Spirit", "Nirvana")])
    assert "by Nirvana" in text and "Smells Like Teen Spirit" in asked[-3], "searched again by the right name"
    text, pick, played, st = music({"what": "xqzvkjw blorptt"}, [song("Siaka", "Mejja"), song("Mboka", "Mejja")])
    assert not played and not pick and "Nothing" in text, "a random song is worse than none"
    assert a.act(st, "play_music", {"what": "xqzvkjw"}) and st["stop"], "no third search"
    a.listen = listen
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
