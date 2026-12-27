#!/usr/bin/env python3
"""Self-test for shot-index.py with a made-up history and folder; no real clipboard, cache or OCR."""
import importlib.util
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("shot_index", Path(__file__).resolve().parent / "shot-index.py")
x = importlib.util.module_from_spec(spec)
spec.loader.exec_module(x)


def main():
    tmp = Path(tempfile.mkdtemp())
    x.CACHE, x.SHOTS, x.PINS = tmp / "c" / "i.json", tmp / "shots", tmp / "pins"
    x.SHOTS.mkdir()
    (x.SHOTS / "a.png").write_bytes(b"same")
    (x.SHOTS / "b.png").write_bytes(b"other")
    (x.SHOTS / "notes.txt").write_bytes(b"no")
    reads = []
    x.shutil.which = lambda n: "/usr/bin/" + n
    x.langs = lambda: "eng"
    x.read_text = lambda data, lang: reads.append(data) or "words " + data.decode()
    clips = {"now": {"7 [[ png ]]": "7"}}
    x.clip_images = lambda: clips["now"]
    x.clip_bytes = lambda cid: b"same"

    r = x.index()
    assert r["clip"] == {"7": "words same"}
    assert [s["name"] for s in r["shots"]] == ["b.png"], "a shot that is in the history is listed once"
    assert x.CACHE.stat().st_mode & 0o77 == 0, "only this user can read the text"
    n = len(reads)
    x.index()
    assert len(reads) == n, "an image is read once"
    clips["now"] = None
    assert x.index()["clip"] == {"7": "words same"}, "a locked history keeps what was known"
    clips["now"] = {}
    r = x.index()
    assert r["clip"] == {} and len(r["shots"]) == 2
    assert "7 [[ png ]]" not in x.CACHE.read_text(), "text goes when its entry goes"
    x.PINS.mkdir()
    (x.PINS / "1-a.png").write_bytes(b"other")
    r = x.index()
    assert r["pins"] == {"1-a.png": "words other"} and [s["name"] for s in r["shots"]] == ["a.png"], "a pinned shot is listed once"
    m = x.IMAGE.match("20\t[[ binary data 7 KiB png 202x105 ]]")
    assert m and m.group(1) == "20" and not x.IMAGE.match("3\tplain png text")
    print("ok")


if __name__ == "__main__":
    main()
