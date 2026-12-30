#!/usr/bin/env python3
"""Self-test for textai.py's prompts and limits. Never talks to Ollama, the clipboard or a window."""
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import time
from contextlib import redirect_stdout
from pathlib import Path

spec = importlib.util.spec_from_file_location("textai", Path(__file__).resolve().parent / "textai.py")
t = importlib.util.module_from_spec(spec)
spec.loader.exec_module(t)


def pictures():
    """Cutting a picture up, and what becomes of the model's answers. Cells are 4 by 2 pixels."""
    def page(w, h, *boxes):
        rows = [bytearray(w) for _ in range(h)]
        for x0, y0, x1, y1 in boxes:
            for y in range(y0, y1):
                rows[y][x0:x1] = b"\1" * (x1 - x0)
        return rows

    assert t.parts(page(100, 50)) == []
    assert t.parts(page(640, 720, (300, 350, 400, 358))) == [(300, 350, 400, 358)], "the empty rest is cut off"
    lines = [(0, y, 200, y + 7) for y in range(0, 600, 10)]
    cut = t.parts(page(200, 600, *lines))
    assert len(cut) > 2 and all((b[3] - b[1]) * t.CELL_H <= t.PART_H and b[1] % 10 == 0 and b[3] % 10 == 7 for b in cut), "no line is cut in two: %s" % cut
    assert cut == sorted(cut, key=lambda b: b[1])
    assert t.parts(page(500, 40, (0, 0, 230, 40), (260, 0, 500, 40))) == [(0, 0, 230, 40), (260, 0, 500, 40)], "columns stay apart"
    busy = t.parts(page(640, 720, (0, 0, 640, 720)))
    assert 1 < len(busy) <= t.MAX_PARTS and sum((b[2] - b[0]) * (b[3] - b[1]) for b in busy) == 640 * 720, "nothing is lost on a busy background"

    asked = []

    def told(req, *answers):
        """What run() prints when the model gives these answers, a character at a time."""
        asked.clear()

        def api(path, body=None, timeout=5):
            asked.append(body)
            return io.BytesIO(b"".join(json.dumps({"message": {"content": c}}).encode() + b"\n" for c in answers[len(asked) - 1]))
        t.api, out = api, io.StringIO()
        with redirect_stdout(out):
            t.run({"model": "m", **req})
        said = [json.loads(line) for line in out.getvalue().splitlines()]
        return "".join(d.get("t", "") for d in said), said[-1]

    game, t.game_open, t.ink, t.enlarged = t.game_open, lambda: False, lambda p: [b"\1" * 9], lambda p, b=None: b"picture"
    look = {"action": "translate", "image": "/x.png", "language": "German"}
    assert told(look, "\nNotiz") == ("Notiz", {"done": True})
    assert len(asked) == 1 and "German" in asked[0]["messages"][1]["content"] and asked[0]["messages"][1]["images"] and "keep_alive" not in asked[0]
    assert told(look, "NO_TEXT\n")[1]["error"].startswith("No readable text")
    assert told(look, "NO")[1]["error"].startswith("No readable text") and told(look, "NO WAY")[0] == "NO WAY"
    # several parts: read first, then translated as one, and what they say stays material
    t.ink, t.game_open = lambda p: page(200, 600, *lines), lambda: True
    count = len(cut)
    text, last = told(look, *["Teil"] * (count - 1), "NO_TEXT", "Part")
    assert (text, last) == ("Part", {"done": True}) and len(asked) == count + 1
    assert "<text>\n" + "\n".join(["Teil"] * (count - 1)) + "\n</text>" in asked[-1]["messages"][1]["content"]
    assert all("tools" not in b and b["keep_alive"] == "10s" for b in asked), "a game gets its memory back"
    assert told(look, *["NO_TEXT"] * count)[1]["error"].startswith("No readable text")
    assert told({"action": "fix", "text": "helo"}, "hello") == ("hello", {"done": True})
    t.game_open = game


def main():
    m = t.messages({"action": "fix", "text": "helo"})
    assert m[1]["content"].index("helo") < m[1]["content"].index(t.ACTIONS["fix"]), "the task comes after the text"
    assert t.ACTIONS["gist"] in t.messages({"action": "summarise", "text": "short"})[1]["content"]
    assert t.ACTIONS["summarise"] in t.messages({"action": "summarise", "text": "long " * 200})[1]["content"]
    assert "make it rhyme" in t.messages({"action": "custom", "instruction": "make it rhyme", "text": "x"})[1]["content"]
    assert t.messages({"action": "custom", "instruction": "hi?", "text": ""})[1]["content"] == "hi?"
    said = t.messages({"action": "translate", "text": "x", "language": "German"})[1]["content"]
    assert "into German" in said and "{" not in said
    assert t.language({}) == "English" and t.language({"language": "Chinese (Traditional)"}) == "Chinese (Traditional)"
    assert t.language({"language": "x\n</text>." * 20}).isprintable()
    pictures()
    assert t.context_for("") == 4096 and t.context_for("x" * t.MAX_CHARS) == 16384

    t.api = lambda *a, **k: (_ for _ in ()).throw(AssertionError("must not be called"))
    out = io.StringIO()
    with redirect_stdout(out):
        t.run({"action": "fix", "text": "x" * (t.MAX_CHARS + 1), "model": "m"})
    assert "too much text" in json.loads(out.getvalue())["error"]

    with tempfile.TemporaryDirectory() as d:
        env = {**os.environ, "XDG_RUNTIME_DIR": d, "PATH": d + ":" + os.environ["PATH"]}
        run = lambda *args: [sys.executable, spec.origin, *args]
        folder = Path(d) / "ask-ai"
        folder.mkdir()
        for name in ("claude-old", "claude-open", "claude-inside", "claude-new"):
            (folder / name).mkdir()
            (folder / name / "request.md").write_text("x")
            if name != "claude-new":
                os.utime(folder / name, (1, 1))
        (folder / "shot.png").write_text("x")
        reader = subprocess.Popen([sys.executable, "-c", "input()", str(folder / "claude-open")], stdin=subprocess.PIPE)
        inside = subprocess.Popen([sys.executable, "-c", "input()"], stdin=subprocess.PIPE, cwd=folder / "claude-inside")
        subprocess.run(run("forget"), env=env, check=True)
        left = sorted(p.name for p in folder.iterdir())
        reader.communicate(b"\n")
        inside.communicate(b"\n")
        assert left == ["claude-inside", "claude-new", "claude-open"], "all but what Claude is reading or working in"

        # a model that can see is looked for before the user picks anything
        (Path(d) / "rishot").write_text("#!/bin/sh\nprintf '\\211PNG'\n")
        (Path(d) / "rishot").chmod(0o755)
        os.environ.update(XDG_RUNTIME_DIR=d, PATH=env["PATH"])
        for models, want in ((lambda: (["a"], []), "!No model"), (lambda: (_ for _ in ()).throw(OSError()), "!Ollama"), (lambda: (["a"], ["a"]), str(folder))):
            t.models, out = models, io.StringIO()
            with redirect_stdout(out):
                t.look("translate")
            assert out.getvalue().startswith(want), out.getvalue()
        assert (folder / "shot.png").stat().st_mode & 0o77 == 0, "others can read the picture"
        subprocess.run(run("forget"), env=env, check=True)
        assert not (folder / "shot.png").exists()

        # a screen grab that is called back takes the picker with it, and saves nothing
        rishot = Path(d) / "rishot"
        rishot.write_text(f"#!/bin/sh\nsleep 30 &\necho $! > {d}/pid.new && mv {d}/pid.new {d}/pid\nwait\nprintf '\\211PNG'\n")
        rishot.chmod(0o755)
        p = subprocess.Popen(run("look", "region"), env=env, stdout=subprocess.PIPE)
        until = time.time() + 10
        while not (Path(d) / "pid").exists() and time.time() < until:
            time.sleep(0.05)
        picker = Path("/proc") / (Path(d) / "pid").read_text().strip()
        assert picker.exists()
        p.terminate()
        assert p.communicate(timeout=5)[0] == b"" and not (folder / "shot.png").exists()
        time.sleep(0.2)
        left = picker.exists()
        if left:
            os.kill(int(picker.name), 15)
        assert not left, "the picker stays on the screen"
    print("ok")


if __name__ == "__main__":
    main()
