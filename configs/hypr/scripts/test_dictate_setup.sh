#!/usr/bin/env bash
#
# Self-check for dictate/setup.sh: small made-up files from a web server on this machine, into a throwaway
# folder. Good, altered and cut-off downloads, a server that can't resume, a finished install, and which
# Python packages are asked for. Nothing is fetched from the internet, built or installed.

set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"
server=
trap '[ -z "$server" ] || kill "$server" 2>/dev/null || true; rm -rf "$t"' EXIT
fail() { echo "FAILED: $1" >&2; [ ! -f "$t/out" ] || sed 's/^/    /' "$t/out" >&2; exit 1; }

# The files, at the paths the real ones have: <kind>/<name>. $t/mode says how the server hands them out:
# ok, cut (half of it, then the line drops), plain (no resuming) or refuse (an error).
mkdir -p "$t/www"
for f in tokens.txt joiner.int8.onnx decoder.int8.onnx encoder.int8.onnx ggml-large-v3-q5_0.bin google-10000-english-no-swears.txt; do
	python3 -c 'import random, sys; sys.stdout.buffer.write(random.Random(sys.argv[1]).randbytes(50000))' "$f" >"$t/www/$f"
done
cat >"$t/server.py" <<'E'
import http.server, os, sys
top = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        name = os.path.basename(self.path)
        mode = open(top + "/mode").read().strip()
        rng = self.headers.get("Range")
        with open(top + "/requests", "a") as f:
            f.write(f"{self.path} {rng or 'whole'}\n")
        data = open(f"{top}/www/{name}", "rb").read()
        if mode == "refuse":
            self.send_error(403)
            return
        start = int(rng.split("=")[1].split("-")[0]) if rng and mode != "plain" else 0
        if start and start >= len(data):
            self.send_error(416)
            return
        self.send_response(206 if start else 200)
        if start:
            self.send_header("Content-Range", f"bytes {start}-{len(data) - 1}/{len(data)}")
        self.send_header("Content-Length", str(len(data) - start))
        self.end_headers()
        self.wfile.write(data[start:len(data) // 2 if mode == "cut" else None])
    def log_message(self, *a):
        pass
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(top + "/port.new", "w") as f:
    f.write(str(s.server_address[1]))
os.rename(top + "/port.new", top + "/port")
s.serve_forever()
E
echo ok >"$t/mode"
python3 -I "$t/server.py" "$t" & server=$!
for _ in $(seq 100); do [ -f "$t/port" ] && break; sleep 0.05; done
url="http://127.0.0.1:$(cat "$t/port")"

# The same script, with the server's address and the made-up files' checksums in place of the real ones.
sum() { sha256sum <"$t/www/$1" | cut -d' ' -f1; }
mkdir -p "$t/scripts/dictate"
sed -E -e "s#https://(huggingface\.co|github\.com|raw\.githubusercontent\.com)#$url#" \
	-e "s#^WHISPER_MODEL_SHA=.*#WHISPER_MODEL_SHA=$(sum ggml-large-v3-q5_0.bin)#" \
	-e "s#^WORDS_SHA=.*#WORDS_SHA=$(sum google-10000-english-no-swears.txt)#" \
	-e "s#[0-9a-f]{64} tokens.txt#$(sum tokens.txt) tokens.txt#" \
	-e "s#[0-9a-f]{64} joiner#$(sum joiner.int8.onnx) joiner#" \
	-e "s#[0-9a-f]{64} decoder#$(sum decoder.int8.onnx) decoder#" \
	-e "s#[0-9a-f]{64} encoder#$(sum encoder.int8.onnx) encoder#" \
	"$here/dictate/setup.sh" >"$t/scripts/dictate/setup.sh"
export no_proxy=127.0.0.1 NO_PROXY=127.0.0.1

d="$t/data" parakeet="$t/data/models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8"
setup() { PILLBASE_DICTATE_DIR="$d" sh "$t/scripts/dictate/setup.sh" "$@" >"$t/out" 2>&1; }
# fresh: only the Python environment and the Whisper server are there (stand-ins), so every download is still to do
fresh() {
	rm -rf "$d"; mkdir -p "$d/venv/bin" "$d/whisper"
	printf '#!/bin/sh\nexit 0\n' | tee "$d/venv/bin/python" >"$d/whisper/whisper-server"
	chmod +x "$d/venv/bin/python" "$d/whisper/whisper-server"
	: >"$t/requests"
}
same() { cmp -s "$t/www/$1" "$2" || fail "$3"; }
complete() {
	for f in tokens.txt joiner.int8.onnx decoder.int8.onnx encoder.int8.onnx; do same "$f" "$parakeet/$f" "$1: $f"; done
	same ggml-large-v3-q5_0.bin "$d/models/ggml-large-v3-q5_0.bin" "$1: Whisper model"
	same google-10000-english-no-swears.txt "$d/common-words.txt" "$1: word list"
	[ -z "$(find "$d" -name '*.part' -o -name '.parakeet' -o -name '.download*')" ] || fail "$1: leftovers"
}

# Good files, all from a fixed revision.
fresh
setup || fail "a good download was refused"
complete "good files"
[ "$(readlink "$d/models/Whisper Large.bin")" = ggml-large-v3-q5_0.bin ] || fail "the Whisper link"
if grep -E '/(main|master|latest)/' "$t/requests"; then fail "a file comes from a branch"; fi

# A finished install is left alone, a model the user linked too, and files other than today's are not fetched again.
echo "another model" >"$d/models/mine.bin"; ln -sfn mine.bin "$d/models/Whisper Large.bin"
echo older >"$d/models/ggml-large-v3-q5_0.bin"; echo older >"$parakeet/encoder.int8.onnx"; echo older >"$d/common-words.txt"
: >"$t/requests"
setup || fail "a rerun on a finished install"
[ ! -s "$t/requests" ] || fail "a finished install was downloaded again"
[ "$(readlink "$d/models/Whisper Large.bin")" = mine.bin ] || fail "the user's own model link was replaced"
[ "$(cat "$d/models/ggml-large-v3-q5_0.bin" "$parakeet/encoder.int8.onnx" "$d/common-words.txt" | sort -u)" = older ] || fail "a rerun changed a finished install"

# An altered file is refused, says so, leaves nothing behind, and the next run fetches it from the start.
altered() { # <file on the server> <its final place>
	fresh
	cp "$t/www/$1" "$t/kept"; printf 'X' | dd of="$t/www/$1" bs=1 seek=30000 conv=notrunc 2>/dev/null
	if setup; then fail "an altered $1 was accepted"; fi
	tail -n1 "$t/out" | grep -q "not the expected file" || fail "no clear message for an altered $1"
	[ ! -e "$2" ] || fail "an altered $1 got its final name"
	[ -z "$(find "$d" -name '*.part')" ] || fail "an altered $1 was left behind"
	mv "$t/kept" "$t/www/$1"; : >"$t/requests"
	setup || fail "the run after an altered $1"
	grep -q "/$1.* whole" "$t/requests" || fail "$1 was not fetched from the start"
	complete "after an altered $1"
}
altered encoder.int8.onnx "$parakeet"
if grep -q "/decoder" "$t/requests"; then fail "a checked Parakeet file was fetched twice"; fi
altered ggml-large-v3-q5_0.bin "$d/models/ggml-large-v3-q5_0.bin"
altered google-10000-english-no-swears.txt "$d/common-words.txt"

# cut_off <name>: the line drops halfway through the Whisper model
cut_off() {
	fresh
	setup || fail "$1: first download"
	rm "$d/models/ggml-large-v3-q5_0.bin"; echo cut >"$t/mode"
	if setup; then fail "$1: half a file was accepted"; fi
	tail -n1 "$t/out" | grep -q "stopped early" || fail "$1: no clear message"
	[ ! -e "$d/models/ggml-large-v3-q5_0.bin" ] || fail "$1: half a file got its final name"
	[ "$(stat -c %s "$d/models/ggml-large-v3-q5_0.bin.part")" = 25000 ] || fail "$1: the first half was not kept"
	echo ok >"$t/mode"; : >"$t/requests"
}
cut_off "cut off"
echo refuse >"$t/mode"
if setup; then fail "an error page was accepted"; fi
[ "$(stat -c %s "$d/models/ggml-large-v3-q5_0.bin.part")" = 25000 ] || fail "a server error threw the first half away"
echo ok >"$t/mode"
setup || fail "resuming"
grep -q "bytes=25000-" "$t/requests" || fail "it started over instead of resuming"
complete "resumed"

cut_off "cut off, no resuming"
echo plain >"$t/mode"
setup || fail "a server that can't resume"
echo ok >"$t/mode"
complete "started over"

# The first half came from another file: refused once, right on the next run.
cut_off "wrong first half"
printf 'X' | dd of="$d/models/ggml-large-v3-q5_0.bin.part" bs=1 seek=100 conv=notrunc 2>/dev/null
if setup; then fail "a wrong first half was accepted"; fi
setup || fail "the run after a wrong first half"
complete "after a wrong first half"

# More than the whole file, so the server has nothing to add: right by the next run at the latest
# (curl versions differ on whether that is an error).
cut_off "too long"
head -c 60000 /dev/zero >"$d/models/ggml-large-v3-q5_0.bin.part"
setup || setup || fail "a .part that is too long"
complete "a .part that is too long"

# Stopped between the last byte and the rename: nothing to fetch.
mv "$d/models/ggml-large-v3-q5_0.bin" "$d/models/ggml-large-v3-q5_0.bin.part"; : >"$t/requests"
setup || fail "a complete .part"
[ ! -s "$t/requests" ] || fail "a complete .part was fetched again"
complete "a complete .part"

# What an interrupted older setup left is cleared once Parakeet is in place.
fresh; mkdir -p "$d/models/.unpack"; touch "$d/models/.download.tar.bz2.part"
setup || fail "older leftovers"
complete "older leftovers"
[ ! -e "$d/models/.unpack" ] || fail "older leftovers"

# Python packages: fixed versions where ready-made ones exist, pip's own choice on any other Python.
mkdir "$t/bin"
cat >"$t/bin/python3" <<'E'
#!/bin/sh
[ "$1 $2" = "-m venv" ] || exit 1
mkdir -p "$3/bin"
printf '#!/bin/sh\ncase "$2" in import\\ sherpa*) exit 1 ;; esac\necho "$PY"\n' >"$3/bin/python"
printf '#!/bin/sh\necho "$@" >"$PIP_ARGS"\n' >"$3/bin/pip"
chmod +x "$3/bin/python" "$3/bin/pip"
E
chmod +x "$t/bin/python3"
asks() { # <python version> <packages>
	rm -rf "$d/venv"
	PY="$1" PIP_ARGS="$t/pip" PATH="$t/bin:$PATH" setup || fail "setup on Python $1"
	grep -q -- " $2\$" "$t/pip" || fail "Python $1 asks for: $(cat "$t/pip")"
}
asks 3.10 "sherpa-onnx==2.0.4 numpy==2.2.6 dbus-fast==5.0.24"
asks 3.11 "sherpa-onnx==2.0.4 numpy==2.4.6 dbus-fast==5.2.0"
asks 3.14 "sherpa-onnx==2.0.4 numpy==2.5.5 dbus-fast==5.2.0"
asks 3.16 "sherpa-onnx numpy dbus-fast"

echo "ok"
