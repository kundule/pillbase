#!/usr/bin/env python3
"""Self-test for how dictated.py hands over text and frees the model. Never records, types, copies or loads a model."""
import io
import json
import os
import sys
import tempfile
import time
import types
from contextlib import redirect_stdout
from pathlib import Path

for name in ("numpy", "sherpa_onnx"):  # only there in the service's own venv
    try:
        __import__(name)
    except ImportError:
        sys.modules[name] = types.ModuleType(name)
        sys.modules[name].ndarray = sys.modules[name].float32 = object
sys.path.insert(0, str(Path(__file__).resolve().parent / "dictate"))
import dictated as d

STAND_IN = """#!/bin/sh
printf '%s\\n' "$*" >> "$OUT/args"
case "$*" in "-"|*text/plain) cat >> "$OUT/stdin" ;; esac
[ "${0##*/}" = wl-copy ] && { sleep 20 & }
exit 0
"""


def main():
    text = "- naïve café 🎉\nsecond “line”, -n --clear"
    with tempfile.TemporaryDirectory() as tmp:
        for name in ("wl-copy", "wtype"):
            (Path(tmp) / name).write_text(STAND_IN)
            (Path(tmp) / name).chmod(0o755)
        path, os.environ["PATH"], os.environ["OUT"] = os.environ["PATH"], tmp + ":" + os.environ["PATH"], tmp
        read = lambda name: (Path(tmp) / name).read_text()
        started = time.time()
        d._copy(text)
        assert read("stdin") == text, "the text arrives unchanged"
        assert read("args") == "--type text/plain\n", "and can't be seen in the list of processes"
        assert time.time() - started < 3, "wl-copy stays behind, which is not waited for"
        for name in ("args", "stdin"):
            (Path(tmp) / name).unlink()
        d._type_out(text)
        assert read("stdin") == text.replace("\n", "") and read("args") == "-\n-M shift -k Return -m shift\n-\n--  \n", read("args")
        os.environ["PATH"] = path
    print("ok")


if __name__ == "__main__":
    main()
