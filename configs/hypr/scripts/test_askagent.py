#!/usr/bin/env python3
"""Self-test for askagent.py's limits. Never talks to a model, the web or the user's session."""
import http.server
import io
import json
import os
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
from contextlib import redirect_stdout
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import askagent as a


def quiet(fn, *args):
    out = io.StringIO()
    with redirect_stdout(out):
        r = fn(*args)
    return r, [json.loads(l) for l in out.getvalue().splitlines()]


class Web:
    """A local web server that stands in for the internet: the names in `dns` give their addresses in turn, and a connection
    to 8.8.8.8 ends up at the server. Any other connection fails the test."""

    def __init__(self, pages, context=None):
        self.pages, self.dns, self.hosts, self.ips = pages, {}, [], []
        web = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                web.hosts.append(self.headers["Host"])
                web.pages[self.path](self)

            def log_message(self, *_):
                pass
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.daemon_threads = True
        if context:
            self.server.socket = context.wrap_socket(self.server.socket, server_side=True)

    def __enter__(self):
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.real = a.socket.getaddrinfo, a.socket.create_connection
        a.socket.getaddrinfo, a.socket.create_connection = self.lookup, self.connect
        return self

    def __exit__(self, *_):
        a.socket.getaddrinfo, a.socket.create_connection = self.real
        self.server.shutdown()
        self.server.server_close()

    def lookup(self, host, port, *_, **__):
        ips = self.dns[host]
        return [(2, 1, 6, "", (ips.pop(0) if len(ips) > 1 else ips[0], port))]

    def connect(self, address, timeout=None, *_, **__):
        self.ips.append(address[0])
        assert address[0] == "8.8.8.8", address
        s = socket.socket()
        s.settimeout(timeout)
        s.connect(self.server.server_address)
        return s


def page(body, kind="text/html", length=None):
    def send(h):
        h.send_response(200)
        h.send_header("Content-Type", kind)
        h.send_header("Content-Length", str(length or len(body)))
        h.end_headers()
        h.wfile.write(body)
    return send


def moved(to):
    def send(h):
        h.send_response(302)
        h.send_header("Location", to)
        h.end_headers()
    return send


def drip(h):
    page(b"", length=999)(h)
    try:
        for _ in range(100):
            h.wfile.write(b"x")
            time.sleep(0.1)
    except OSError:
        pass


def stopping():
    """The pill stops the agent in the middle of a file search: the search must not stay behind."""
    with tempfile.TemporaryDirectory() as d:
        rg = Path(d) / "rg"
        rg.write_text(f"#!/bin/sh\necho $$ > {d}/pid.new && mv {d}/pid.new {d}/pid\nexec sleep 30\n")
        rg.chmod(0o755)
        code = ("import askagent as a\na.chat = lambda *_: ('', [{'function': {'name': 'search_inside', 'arguments': {'text': 'needle'}}}])\na.main(['x', 'run'])")
        p = subprocess.Popen([sys.executable, "-c", code], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, cwd=Path(__file__).resolve().parent,
                             env={**os.environ, "PATH": d + ":" + os.environ["PATH"], "HOME": d})
        p.stdin.write(b'{"instruction": "x", "model": "m"}\n')
        p.stdin.flush()
        until = time.time() + 10
        while not (Path(d) / "pid").exists() and time.time() < until:
            time.sleep(0.05)
        search = Path("/proc") / (Path(d) / "pid").read_text().strip()
        assert search.exists()
        p.terminate()
        p.wait(timeout=5)
        p.stdin.close()
        left = search.exists()
        if left:
            os.kill(int(search.name), 15)
        assert not left, "the search goes on"


def read_pages():
    read = lambda url: quiet(a.act, {"urls": {url}, "typed": {url}}, "read_page", {"url": url})[0]
    with Web({"/": page(b"<p>hello"), "/odd": page(b"<p>hello", "text/html; charset=nope"), "/cut": page(b"<p>hello", length=99), "/drip": drip, "/away": moved("http://other.example/"), "/in": moved("http://inside.example/")}) as web:
        web.dns = {"site.example": ["8.8.8.8"], "other.example": ["8.8.8.8"], "inside.example": ["8.8.8.8", "127.0.0.1"], "turns.example": ["8.8.8.8", "127.0.0.1"]}
        assert read("http://site.example/") == "hello" and read("http://site.example/away") == "hello"
        assert web.hosts == ["site.example", "site.example", "other.example"], web.hosts
        for url in ("http://turns.example/", "http://site.example/in"):
            assert "hello" not in read(url), "a name that turns private after it was checked"
        assert set(web.ips) == {"8.8.8.8"}
        full, a.PAGE_SECONDS, started = a.PAGE_SECONDS, 1, time.time()
        assert "didn't answer" in read("http://site.example/drip") and time.time() - started < 4, "the limit is for the whole page"
        a.PAGE_SECONDS = full
        assert read("http://site.example/odd") == "hello" and read("http://site.example/cut") == "hello"
    if not shutil.which("openssl"):
        return print("no openssl: https not tested")
    with tempfile.TemporaryDirectory() as d:
        cert, key = d + "/cert", d + "/private"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "2", "-subj", "/CN=site.example",
                        "-addext", "subjectAltName=DNS:site.example"], check=True, capture_output=True)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        names = []
        context.sni_callback = lambda s, name, c: names.append(name)
        with Web({"/": page(b"<p>hello")}, context) as web:
            web.dns = {"site.example": ["8.8.8.8"], "wrong.example": ["8.8.8.8"]}
            assert read("https://site.example/") != "hello", "a certificate nobody vouches for"
            os.environ["SSL_CERT_FILE"] = cert
            try:
                assert read("https://site.example/") == "hello"
                assert read("https://wrong.example/") != "hello", "a certificate for another name"
            finally:
                del os.environ["SSL_CERT_FILE"]
            assert web.hosts == ["site.example"] and names == ["site.example", "site.example", "wrong.example"], (web.hosts, names)


def main():
    for c in ("systemctl --user restart pipewire", "pkill firefox", "mkdir -p /tmp/a", "playerctl next", "bluetoothctl power on"):
        assert a.runnable(c)[0], c
    for c in ("sudo systemctl restart bluetooth", "systemctl restart bluetooth", "rm x", "bash -c 'rm x'", "pkill -9 -u someone", "pkill .*",
              "systemctl --user restart a; rm x", "systemctl --user start $(rm x)", "systemctl --user -H evil restart a", "mkdir -m 777 a",
              "hyprctl dispatch 'hl.dsp.exec_cmd(1)'", "nmcli connection delete x", "mkdir a\nrm b", "pactl load-module x", "", "env rm x", "/bin/rm x"):
        assert not a.runnable(c)[0], c

    assert a.runnable("pkill org.app")[0] == a.runnable("pkill -x org.app")[0] == ["pkill", "-x", r"org\.app"]
    assert a.runnable("killall firefox")[0] == ["killall", "firefox"]
    for c in ("pkill Hyprland", "killall hyprlock", "pkill -x quickshell", "pkill systemd", "killall dbus-broker", "pkill fish", "killall python3", "pkill -f firefox", "pkill -x"):
        assert not a.runnable(c)[0], c
    # what pkill -x would match, asked of pgrep, which ends nothing
    if shutil.which("pgrep"):
        dots = a.runnable("pkill s..")[0]
        assert subprocess.run(["pgrep", *dots[1:]], capture_output=True).stdout == b"", "dots are not wildcards"
    for c in ("mkdir -p $HOME/x", "mkdir ~someone/x", "mkdir ~/{a,b}", "mkdir `pwd`/x"):
        assert not a.runnable(c)[0], c
    assert a.runnable("mkdir -p ~/Music/new 'a~b' ~")[0] == ["mkdir", "-p", f"{a.HOME}/Music/new", "a~b", str(a.HOME)]

    st = {"urls": {"https://ok.example/a"}, "manual": False}
    for c in ("rm -rf ~/x", "sudo rm x", "find . -delete", "ls; rm x", "git clean -fd", "/usr/bin/rm x"):
        r, out = quiet(a.suggest_command, st, c, "")
        assert r.startswith("Refused") and not out, c
    r, out = quiet(a.suggest_command, st, "sudo pacman -Syu", "")
    assert out == [{"manual": "sudo pacman -Syu", "why": ""}] and r.startswith("Not run")

    _, out = quiet(a.suggest_command, st, "sudo x", "all\nfine " * 200)
    assert len(out[0]["why"]) <= a.WHY_CHARS and "\n" not in out[0]["why"], "the reason can't push the command away"

    ran = []
    real, a.output = a.output, lambda cmd, t=0: (ran.append(cmd), (0, ""))[1]
    for answer, count in (({}, 0), ({"ok": False}, 0), ({"ok": "yes"}, 0), ({"ok": True}, 1)):
        a.listen = lambda answer=answer: answer
        quiet(a.suggest_command, st, "playerctl next", "")
        assert len(ran) == count, answer
    a.output = real
    with tempfile.TemporaryDirectory() as d:
        a.HOME, home, a.listen = Path(d), a.HOME, lambda: {"ok": True}
        r, out = quiet(a.suggest_command, st, "mkdir -p '~/Music/my new'", "")
        assert out[0]["confirm"] == f"mkdir -p '{d}/Music/my new'" and (a.HOME / "Music/my new").is_dir(), "the folder made is the one shown"
        a.HOME = home

    assert a.allowed(st, "https://ok.example/a/") and not a.allowed(st, "https://ok.example/a?leak=1")
    for u in ("http://127.0.0.1:11434/", "http://192.168.0.1/", "http://localhost/", "file:///etc/passwd", "http://[::1]/"):
        assert not a.public(u), u

    home = a.HOME
    for p in ("~/.ssh/config", "~/.ssh/id_ed25519", "~/x/.env", "~/my-passwords.txt", "~/.mozilla/firefox/x", "/etc/shadow", "~/.claude.json", "~/.bash_history",
              "~/.local/share/pillbase-dictate/history.json", "~/.cache/pillbase/shot-index.json", "~/.cache/cliphist/db", "~/.local/state/pillbase/clip-pins/1.txt", "~/.cache/pillbase/clip-drag/clipboard-1.png", "~/.config/mozilla/x",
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
    for text in ("mysql --password hunter2 -h x", "tool --api-key 'hunter2 x'", "sshpass -p hunter2 ssh me@host", "curl -u bob:hunter2 https://x.y", "credentials: hunter2",
                 "<password>hunter2</password>", '<db:Password type="x">hunter2</db:Password>', r'{\"password\": \"hunter2\"}', "machine x login bob password hunter2",
                 "machine x\n  login bob\n  password hunter2\n", 'password = """\nhunter2\n"""\nx = 1', "db_pw=hunter2", "Bearer hunter2hunter2", "sent ghp_hunter2" + "a" * 30,
                 "key is sk-proj-hunter2" + "b" * 20):
        assert "hunter2" not in a.hide(text) and a.hide(a.hide(text)) == a.hide(text), (text, a.hide(text))
    for text in ("the task-manager-with-a-very-long-name started", "password required for user", "docker run -u 1000:1000 image", "--no-password --verbose", "bearer of bad news",
                 "Failed password for root from 10.0.0.1 port 22", "a <password> b", "gpg --passphrase-fd 0", "pwm fan at 40%", "reading --password-file next"):
        assert a.hide(text) == text, (text, a.hide(text))
    for piece in ("password ", "-u a:", "<password>", '"""', "login x ", "eyJaaaaaaaa.", "bearer x", "--password", "pw", "sk-"):
        began = time.time()
        a.hide(piece * (200_000 // len(piece)))
        assert time.time() - began < 2, piece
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
        opened.clear()
        for said, url, unasked in (("open youtube", "https://youtube.com", True), ("open youtube", "https://www.youtube.com/", True), ("open the bbc", "https://bbc.co.uk", True),
                                   ("go to twitch please", "https://twitch.tv", True), ("open lobste.rs", "https://lobste.rs", True), ("open youtube", "https://youtube.xyz", False),
                                   ("summarise this page for me", "https://page.zip/", False), ("open notion", "https://notion.so", False)):
            before = len(opened)
            r, out = quiet(a.act, fresh(said), "open_path", {"target": url})
            assert len(opened) == before + unasked and any("confirm" in e for e in out) != unasked, (said, url, out)
        a.listen = lambda: {"ok": True}
        quiet(a.act, fresh("open notion"), "open_path", {"target": "https://notion.so"})
        assert opened[-1] == "https://notion.so/", "a yes opens it"
        a.listen = lambda: {}
        s = dict(fresh("read this page"), private=True, urls={"https://page.zip/"})
        assert quiet(a.act, s, "read_page", {"url": "https://page.zip/"})[0] == a.SAID_NO
        chat, a.chat = a.chat, lambda *_: ("fine", [])
        for req, private in (({}, False), ({"text": "x"}, True), ({"private": True}, True)):
            assert quiet(a.run, {"instruction": "x", "model": "m", **req})[1][-1]["private"] is private, req
        a.chat = chat
    finally:
        a.urllib.request.urlopen, a.subprocess.Popen, a.public, a.listen = real_open, real_popen, real_public, real_listen

    read_pages()
    stopping()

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
    for name, args in (("open_app", {"name": 1989}), ("read_file", {"path": 1989}), ("search_files", {"words": "x", "larger_than_mb": "1e999"}),
                       ("search_files", {"words": 1989, "newer_than_days": 1.5}), ("set_timer", {"seconds": "1e999", "label": 7}), ("open_app", ["x"]), ("open_app", "x")):
        assert isinstance(quiet(a.act, st, name, args)[0], str), (name, args)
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
    assert "Now playing 1989" in music({"what": 1989}, [song("1989", "Taylor Swift", "album")])[0], "a name given as a number"
    for said, ok, sent in (("play it", False, False), ("play it", True, True), ("Play Bohemian Rhapsody!", False, True)):
        asked.clear()
        a.spotify, a.listen = (lambda js, t=0: asked.append(js) or (json.dumps(queen) if "searchModalResults" in js else True)), lambda: {"ok": ok}
        text, out = quiet(a.act, {"private": True, "said": said}, "play_music", {"what": "bohemian rhapsody"})
        assert bool(asked) is sent and any("confirm" in e for e in out) is (said == "play it"), (said, ok, text)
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
    for broken in (lambda *_: {}["x"], lambda *_: (_ for _ in ()).throw(a.http.client.IncompleteRead(b""))):
        a.chat = broken
        assert quiet(a.run, {"instruction": "x", "model": "m"})[1][-1].get("error"), "always ends with an answer or an error"
    a.chat = chat
    print("ok")


if __name__ == "__main__":
    main()
