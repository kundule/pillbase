#!/usr/bin/env python3
"""
Pinned clipboard entries for the clipboard panel (SUPER+V): copies that outlive the history and "clear history".

  clip-pins.py list          what is pinned
  clip-pins.py pin <id>      keep a copy of a history entry
  clip-pins.py unpin <name>  let it go; it returns to the history if it is no longer there, so nothing is lost

Every call prints the state after it:
  {"pins": [{"name", "isImage", "preview", "label", "sizeLabel"}], "twins": [<history id>] or null, "moved": "<id or name>"}
Twins are history entries with exactly the content of a pin, so the panel can list them once; null means the history
could not be read. Each pin is one file in ~/.local/state/pillbase/clip-pins, readable by this user only.
"""

import hashlib
import json
import os
import re
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

PINS = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "pillbase" / "clip-pins"
NAME = re.compile(r"\d{20}-[0-9a-f]{16}\.(txt|png|jpeg|gif|bmp|webp)")
WIDTH = 5000  # of a preview, the same as the panel's own `cliphist list`


def cliphist(*args, data=None):
    """What cliphist printed, or None when it failed."""
    try:
        r = subprocess.run(["cliphist", *args], input=data, capture_output=True, check=False, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


def kind(data):
    for magic, ext in ((b"\x89PNG\r\n\x1a\n", "png"), (b"\xff\xd8\xff", "jpeg"), (b"GIF8", "gif"), (b"BM", "bmp")):
        if data.startswith(magic) and (ext != "bmp" or b"\0" in data[:32]):
            return ext
    return "webp" if data[:4] == b"RIFF" and data[8:12] == b"WEBP" else "txt"


def preview(data):
    """A text the way cliphist lists it."""
    text = " ".join(data.decode("utf-8", "replace").split())
    return text if len(text) <= WIDTH else text[:WIDTH] + "…"


def size(n):
    return f"{n} B" if n < 1024 else f"{n // 1024} KiB" if n < 1024 ** 2 else f"{n // 1024 ** 2} MiB"


def history():
    """{id: preview}, or None when it could not be read."""
    out = cliphist("-preview-width", str(WIDTH), "list")
    if out is None:
        return None
    return dict(line.split("\t", 1) for line in out.decode("utf-8", "replace").split("\n") if re.match(r"\d+\t", line))


def twins(data, hist):
    """The history ids that hold exactly this; previews only narrow down which entries to compare."""
    ext = kind(data)
    if ext == "txt":
        want = preview(data)
        near = [i for i, p in hist.items() if p == want]
    else:
        near = [i for i, p in hist.items() if p.startswith("[[ binary data ") and f" {ext} " in p]
        if ext == "png":
            near = [i for i in near if hist[i].endswith(" %dx%d ]]" % struct.unpack(">II", data[16:24]))]
    return [i for i in near if cliphist("decode", data=i.encode()) == data]


def files():
    try:
        return sorted((f for f in PINS.iterdir() if NAME.fullmatch(f.name)), reverse=True)
    except OSError:
        return []


def pin(cid):
    data = cliphist("decode", data=cid.encode()) if cid.isdecimal() else None
    if not data:
        return ""
    digest = hashlib.sha256(data).hexdigest()[:16]
    for f in files():
        if f.name.split("-")[1].startswith(digest):
            return f.name
    PINS.mkdir(parents=True, exist_ok=True, mode=0o700)
    PINS.chmod(0o700)
    name = f"{time.time_ns():020d}-{digest}.{kind(data)}"
    fd, tmp = tempfile.mkstemp(dir=PINS, prefix=".new-")  # mkstemp files are 0600
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, PINS / name)
    except OSError:
        os.unlink(tmp)
        raise
    return name


def unpin(name):
    f = PINS / name
    if not NAME.fullmatch(name) or not f.is_file():
        return ""
    data = f.read_bytes()
    hist = history()
    if hist is None:
        return name
    back = twins(data, hist)
    if not back:
        if cliphist("store", data=data) is None:
            return name
        back = twins(data, history() or {})
        if not back:  # not taken in: keep the only copy
            return name
    f.unlink()
    return back[0]


def state(moved=""):
    hist = history()
    pins, same = [], []
    for f in files():
        try:
            data = f.read_bytes()
        except OSError:
            continue
        ext = f.suffix[1:]
        label = ext
        if ext == "png" and len(data) >= 24:
            label = "png %d×%d" % struct.unpack(">II", data[16:24])
        image = ext != "txt"
        pins.append({"name": f.name, "isImage": image, "preview": "" if image else preview(data),
                     "label": label if image else "", "sizeLabel": size(len(data)) if image else ""})
        if hist:
            same += twins(data, hist)
    return {"pins": pins, "twins": None if hist is None else same, "moved": moved}


def main(args):
    moved = ""
    if args[:1] == ["pin"] and len(args) == 2:
        moved = pin(args[1])
    elif args[:1] == ["unpin"] and len(args) == 2:
        moved = unpin(args[1])
    elif args != ["list"]:
        sys.exit(__doc__.strip())
    print(json.dumps(state(moved)))


if __name__ == "__main__":
    main(sys.argv[1:])
