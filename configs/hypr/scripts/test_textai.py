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


def main():
    m = t.messages({"action": "fix", "text": "helo"})
    assert m[1]["content"].index("helo") < m[1]["content"].index(t.ACTIONS["fix"]), "the task comes after the text"
    assert t.ACTIONS["gist"] in t.messages({"action": "summarise", "text": "short"})[1]["content"]
    assert t.ACTIONS["summarise"] in t.messages({"action": "summarise", "text": "long " * 200})[1]["content"]
    assert "make it rhyme" in t.messages({"action": "custom", "instruction": "make it rhyme", "text": "x"})[1]["content"]
    assert t.messages({"action": "custom", "instruction": "hi?", "text": ""})[1]["content"] == "hi?"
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
        for name in ("claude-old", "claude-open", "claude-new"):
            (folder / name).mkdir()
            (folder / name / "request.md").write_text("x")
            if name != "claude-new":
                os.utime(folder / name, (1, 1))
        (folder / "shot.png").write_text("x")
        reader = subprocess.Popen([sys.executable, "-c", "input()", str(folder / "claude-open")], stdin=subprocess.PIPE)
        subprocess.run(run("forget"), env=env, check=True)
        assert sorted(p.name for p in folder.iterdir()) == ["claude-new", "claude-open"], "all but what Claude is reading"
        reader.communicate(b"\n")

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
