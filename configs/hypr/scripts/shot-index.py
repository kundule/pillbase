#!/usr/bin/env python3
"""
Words inside images, for the clipboard search (SUPER+V): reads the images in cliphist's history, the
pinned ones and the screenshots folder with tesseract and prints

  {"clip": {"<cliphist id>": "<text>"}, "pins": {"<file name>": "<text>"}, "shots": [{"path", "name", "text"}]}

Each image is read once; the text is kept in ~/.cache/pillbase/shot-index.json, readable by this user only, and
dropped when its clipboard entry or file goes away. A screenshot that is also in the clipboard history or
pinned is listed there only. Without tesseract the texts are empty.
"""

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

CACHE = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "pillbase" / "shot-index.json"
SHOTS = Path(os.environ.get("PILLBASE_SHOT_DIR")
             or Path(os.environ.get("XDG_PICTURES_DIR") or Path.home() / "Pictures") / "Screenshots")
PINS = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "pillbase" / "clip-pins"
IMAGE = re.compile(r"^(\d+)\t(\[\[ binary data .*\b(?:png|jpe?g|bmp|webp)\b.* \]\])$")
MAX_SHOTS = 2000


def langs():
    if os.environ.get("PILLBASE_OCR_LANG"):
        return os.environ["PILLBASE_OCR_LANG"]
    out = subprocess.run(["tesseract", "--list-langs"], capture_output=True, text=True, check=False).stdout
    return "+".join(l for l in out.split("\n")[1:] if l and l != "osd")


def read_text(data, lang):
    """The words in an image as one line; empty when there are none or it can't be read."""
    env = dict(os.environ, OMP_THREAD_LIMIT="1")
    try:
        r = subprocess.run(["nice", "tesseract", "-", "-", *(["-l", lang] if lang else [])],
                           input=data, capture_output=True, check=False, timeout=60, env=env)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return " ".join(r.stdout.decode("utf-8", "replace").split())


def clip_images():
    """{id + description: id} of the images in the history; the description guards against a reused id."""
    try:
        r = subprocess.run(["cliphist", "list"], capture_output=True, text=True, errors="replace", check=False, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if r.returncode != 0:
        return None
    return {m.group(1) + " " + m.group(2): m.group(1) for m in map(IMAGE.match, r.stdout.splitlines()) if m}


def clip_bytes(cid):
    return subprocess.run(["cliphist", "decode"], input=cid.encode(), capture_output=True, check=False, timeout=20).stdout


def image_files(folder):
    found = {}
    try:
        for f in folder.iterdir():
            if f.suffix.lower() in (".png", ".jpg", ".jpeg", ".bmp", ".webp") and f.is_file():
                st = f.stat()
                found[f"{f} {st.st_mtime_ns} {st.st_size}"] = (st.st_mtime, f)
    except OSError:
        pass
    newest = sorted(found.items(), key=lambda kv: kv[1][0], reverse=True)[:MAX_SHOTS]
    return {k: f for k, (_, f) in newest}


def load():
    try:
        return json.loads(CACHE.read_text())
    except (OSError, ValueError):
        return {}


def save(data):
    CACHE.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=CACHE.parent, prefix=".shot-index")  # mkstemp files are 0600
    with os.fdopen(fd, "w") as f:
        json.dump(data, f)
    os.replace(tmp, CACHE)


def index():
    old = load()
    old_clip, old_files, old_pins = old.get("clip", {}), old.get("files", {}), old.get("pins", {})
    clips, files, pins = clip_images(), image_files(SHOTS), image_files(PINS)
    ocr = bool(shutil.which("tesseract"))
    lang = langs() if ocr else ""

    def entry(get):
        data = get()
        return {"hash": hashlib.sha256(data).hexdigest(), "text": read_text(data, lang) if ocr else "", "ocr": ocr}

    def fresh(e):
        return e and (e.get("ocr") or not ocr)

    if clips is None:  # the store was locked: keep what is known
        clips = {k: k.split(" ", 1)[0] for k in old_clip}
    with ThreadPoolExecutor(max(1, min(4, (os.cpu_count() or 2) // 4))) as pool:
        new_clip = {k: old_clip[k] if fresh(old_clip.get(k)) else pool.submit(entry, lambda c=c: clip_bytes(c)) for k, c in clips.items()}
        new_files = {k: old_files[k] if fresh(old_files.get(k)) else pool.submit(entry, f.read_bytes) for k, f in files.items()}
        new_pins = {k: old_pins[k] if fresh(old_pins.get(k)) else pool.submit(entry, f.read_bytes) for k, f in pins.items()}
        for store in (new_clip, new_files, new_pins):
            for k, v in list(store.items()):
                if not isinstance(v, dict):
                    try:
                        store[k] = v.result()
                    except (OSError, subprocess.TimeoutExpired):
                        del store[k]
    data = {"clip": new_clip, "files": new_files, "pins": new_pins}
    if data != old:
        save(data)
    copied = {e["hash"] for e in (*new_clip.values(), *new_pins.values())}
    return {"clip": {clips[k]: e["text"] for k, e in new_clip.items()},
            "pins": {pins[k].name: e["text"] for k, e in new_pins.items()},
            "shots": [{"path": str(files[k]), "name": files[k].name, "text": e["text"]}
                      for k, e in new_files.items() if e["hash"] not in copied]}


if __name__ == "__main__":
    print(json.dumps(index()))
    sys.exit(0)
