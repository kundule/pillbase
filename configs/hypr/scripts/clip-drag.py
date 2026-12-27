#!/usr/bin/env python3
"""
Readies an image from the clipboard panel (SUPER+V) for dragging into another app.

  clip-drag.py <history id | file>

A drag hands over a file, so a history entry or a pin is first written to ~/.cache/pillbase/clip-drag, readable by this
user only and removed after a day: an app may read it long after the drop, a chat when the message is sent. A saved
screenshot goes as it is. Sandboxed apps (Flatpak) cannot open files by name: for them Qt passes the file through the
desktop portal by itself.

Prints {"path", "mime"}, or nothing when there is no image.
"""

import hashlib
import importlib.util
import json
import os
import sys
import time
from pathlib import Path

DIR = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "pillbase" / "clip-drag"
KEEP = 24 * 3600

spec = importlib.util.spec_from_file_location("clip_pins", Path(__file__).resolve().parent / "clip-pins.py")
pins = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pins)


def tidy():
    for f in DIR.glob("clipboard-*"):
        try:
            if time.time() - f.stat().st_mtime > KEEP:
                f.unlink()
        except OSError:
            pass


def ready(what):
    """(path, mime) of the image, or None."""
    src = Path(what)
    if src.is_absolute():
        try:
            data = src.read_bytes()
        except OSError:
            return None
    else:
        data = pins.cliphist("decode", data=what.encode()) if what.isdecimal() else None
    kind = pins.kind(data) if data else "txt"
    if kind == "txt":
        return None
    if src.is_absolute() and src.parent != pins.PINS:
        return src, "image/" + kind
    DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    DIR.chmod(0o700)
    tidy()
    out = DIR / f"clipboard-{hashlib.sha256(data).hexdigest()[:8]}.{'jpg' if kind == 'jpeg' else kind}"
    fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(data)
    return out, "image/" + kind


def main(args):
    if len(args) != 1:
        sys.exit(__doc__.strip())
    got = ready(args[0])
    if not got:
        sys.exit(1)
    print(json.dumps({"path": str(got[0]), "mime": got[1]}))


if __name__ == "__main__":
    main(sys.argv[1:])
