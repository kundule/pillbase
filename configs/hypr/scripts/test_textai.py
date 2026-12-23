#!/usr/bin/env python3
"""Self-test for textai.py's prompts and limits. Never talks to Ollama, the clipboard or a window."""
import importlib.util
import io
import json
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
    print("ok")


if __name__ == "__main__":
    main()
