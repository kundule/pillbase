#!/usr/bin/env python3
"""Self-test for clip-pins.py with a made-up history; no real clipboard."""
import importlib.util
import struct
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("clip_pins", Path(__file__).resolve().parent / "clip-pins.py")
x = importlib.util.module_from_spec(spec)
spec.loader.exec_module(x)

PNG = b"\x89PNG\r\n\x1a\n" + b"\0\0\0\rIHDR" + struct.pack(">II", 20, 10) + b"rest"


def main():
    x.PINS = Path(tempfile.mkdtemp()) / "a" / "pins"
    hist, broken, full = {}, [False], [False]

    def cliphist(*args, data=None):
        if broken[0]:
            return None
        if args[-1] == "list":
            row = lambda d: "[[ binary data 1 KiB png 20x10 ]]" if x.kind(d) == "png" else x.preview(d)
            return "".join(f"{i}\t{row(d)}\n" for i, d in hist.items()).encode()
        if args[0] == "decode":
            return hist.get(data.decode())
        if not full[0]:
            hist[str(max(map(int, hist), default=0) + 1)] = data
        return b""
    x.cliphist = cliphist

    hist.update({"1": b"a  b\n\tc", "2": b"a b c", "3": PNG, "4": PNG + b"!"})
    assert x.state() == {"pins": [], "twins": [], "moved": ""}
    name = x.pin("1")
    s = x.state()
    assert s["pins"][0]["preview"] == "a b c" and s["twins"] == ["1"], "only the exact same text counts as the same"
    assert (x.PINS / name).read_bytes() == b"a  b\n\tc" and (x.PINS / name).stat().st_mode & 0o77 == 0 and x.PINS.stat().st_mode & 0o77 == 0
    assert x.pin("1") == name and len(x.files()) == 1, "pinned once"
    image = x.pin("3")
    s = x.state()
    assert [p["name"] for p in s["pins"]] == [image, name] and s["pins"][0]["label"] == "png 20×10" and set(s["twins"]) == {"1", "3"}
    assert x.unpin(image) == "3" and "3" in hist and len(hist) == 4, "already in the history: not stored twice"

    hist.clear()
    assert len(x.state()["pins"]) == 1, "a pin outlives the history"
    broken[0] = True
    assert x.unpin(name) == name and len(x.files()) == 1 and x.state()["twins"] is None, "a locked history loses nothing"
    broken[0], full[0] = False, True
    assert x.unpin(name) == name and len(x.files()) == 1, "nor does one that does not take it"
    full[0] = False
    back = x.unpin(name)
    assert hist[back] == b"a  b\n\tc" and not x.files(), "it goes back to the history"
    for bad in ("../x", "", "nope", "1; ls"):
        assert x.pin(bad) == "" and x.unpin(bad) == ""
    assert x.kind(b"BMW is a car") == "txt"
    print("ok")


if __name__ == "__main__":
    main()
