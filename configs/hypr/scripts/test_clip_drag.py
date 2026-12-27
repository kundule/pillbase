#!/usr/bin/env python3
"""Self-test for clip-drag.py with a made-up history; no real clipboard or portal."""
import importlib.util
import os
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("clip_drag", Path(__file__).resolve().parent / "clip-drag.py")
x = importlib.util.module_from_spec(spec)
spec.loader.exec_module(x)

PNG = b"\x89PNG\r\n\x1a\nrest"


def main():
    tmp = Path(tempfile.mkdtemp())
    x.DIR, x.pins.PINS = tmp / "c" / "drag", tmp / "pins"
    x.pins.PINS.mkdir()
    x.pins.cliphist = lambda *a, data=None: {b"1": PNG, b"2": b"only text"}.get(data)
    path, mime = x.ready("1")
    assert path.read_bytes() == PNG and path.suffix == ".png" and mime == "image/png"
    assert path.stat().st_mode & 0o77 == 0 and x.DIR.stat().st_mode & 0o77 == 0, "only this user can read it"
    for bad in ("2", "3", "../1", "", str(tmp / "none.png")):
        assert x.ready(bad) is None, bad
    pin = x.pins.PINS / "0001-abc.jpeg"
    pin.write_bytes(b"\xff\xd8\xffx")
    out, mime = x.ready(str(pin))
    assert out.parent == x.DIR and out.name.startswith("clipboard-") and out.suffix == ".jpg", "a pin gets a plain name"
    shot = tmp / "2026-01-01.png"
    shot.write_bytes(PNG)
    assert x.ready(str(shot))[0] == shot, "a screenshot goes as it is"
    os.utime(path, (1, 1))
    x.ready(str(pin))
    assert not path.exists() and out.exists(), "yesterday's copies go"
    print("ok")


if __name__ == "__main__":
    main()
