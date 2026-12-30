#!/bin/sh
#
# Pillbase dictation setup (from Lumen by Aprameyan Srinivasa Raghavan, MIT; see
# LICENSE-lumen): everything the hold-to-talk service needs, in one folder,
# without root. Safe to run again: finished steps are skipped, and your
# vocabulary (vocab.json) and history (history.json) are never touched.
#
#   sh ~/.config/hypr/scripts/dictate/setup.sh
#
# What it does:
#   1. venv/        Python environment with sherpa-onnx, numpy and dbus-fast
#                   (the tray icon) (~130 MB)
#   2. models/      Parakeet TDT 0.6B v2, English, int8 (~630 MB): the CPU engine
#   3. whisper/     whisper.cpp server built for your GPU (Vulkan) and
#      models/      Whisper large-v3, q5_0 (~1.1 GB), linked as "Whisper Large.bin",
#                   the file the service loads: the default, most accurate engine
#   4. common-words.txt   top ~10k English words, used to flag vocabulary
#                         forms that would rewrite normal speech
#   5. icons/       the tray icon (microphone, and slashed when unloaded)
#
# Everything fetched is a fixed version: pip packages by number, git repos by
# commit, and the models and word list by revision and sha256, so a changed or
# damaged download is refused. When moving to a newer one, change both. (Only on
# a Python too old or new for those pip packages does pip pick the version.)
#
# Needs: python, curl, plus pipewire-audio (pw-record), wtype,
# wl-clipboard, libpulse (pactl), cava and zenity for the shell side. Whisper
# also needs git, a C++ compiler, shaderc (glslc), vulkan-icd-loader and your
# GPU's Vulkan driver (vulkan-intel, vulkan-radeon or nvidia-utils). Without
# them step 3 is skipped and dictation uses Parakeet. The tray icon is drawn
# with rsvg-convert (librsvg) and magick (imagemagick).
# To remove it all: rm -rf ~/.local/share/pillbase-dictate

set -eu

DIR="${PILLBASE_DICTATE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/pillbase-dictate}"
MODEL="sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8"
# The sherpa-onnx author's own copy at a fixed revision. Not the archive on their
# GitHub releases: that one is replaced in place, with other files in it.
MODEL_URL="https://huggingface.co/csukuangfj/$MODEL/resolve/84b478d541cdbf0c296a7ab5f1e20a6f8f998114"
# <sha256> <file>, the big one last so the progress shown is mostly its own
MODEL_FILES="ec182b70dd42113aff6c5372c75cac58c952443eb22322f57bbd7f53977d497d tokens.txt
77a29f3e5ac7d37074e0af465391b80f314015d5b97f0f90c6c7767f1d56f428 joiner.int8.onnx
4d097bae3bac5c96018d5293ba39f1b657296102b142affda40378f38b020f41 decoder.int8.onnx
92a10bd9c23936ea0566c29f963bc57c2a5df4261b6a8921c39abea66557ca8b encoder.int8.onnx"
# A tested whisper.cpp commit (after v1.9.5; adds the unix-socket server the
# service talks to, so Whisper never opens a network port).
WHISPER_REF="5eaee0cc9024eb9e9a99469199920c8b7f5cb9ec"
# The headers it is built with (Vulkan 1.4.370). They don't have to match the
# installed Vulkan loader: the server only links calls that every loader since
# Vulkan 1.1 has, and looks up the rest while running.
VULKAN_HEADERS_REF="4112c5f61af56e5327e9088b46d9643f44247cd5"
SPIRV_HEADERS_REF="fb1379425b16e58dcbdda7be0f8604a7f5cdce78"
BUILD_TOOLS="cmake==4.5.1 ninja==1.13.2"
WHISPER_MODEL="ggml-large-v3-q5_0.bin"
# The service loads this name; point it at another model file to switch
# (e.g. ln -sf ggml-large-v3-turbo-q8_0.bin "Whisper Large.bin").
WHISPER_LINK="Whisper Large.bin"
WHISPER_MODEL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/$WHISPER_MODEL"
WHISPER_MODEL_SHA="d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1"
WORDS_URL="https://raw.githubusercontent.com/first20hours/google-10000-english/bdf4c221bc120b0b7f6c3f1eff1cc1abb975f8d8/google-10000-english-no-swears.txt"
WORDS_SHA="d6b3e04f1ac30be6525d41474166c0bff28486ecd8c48dcb0ab9c7c9cc05ed86"

# --cpu-only: skip step 3 (Whisper build and its 1.1 GB model): Parakeet on the
# CPU only, for machines with little RAM or no Vulkan driver.
CPU_ONLY=0
for a in "$@"; do [ "$a" = "--cpu-only" ] && CPU_ONLY=1; done

# Compiles run under this: as many jobs as fit in the free memory, and a cap on
# all of them together, so a small laptop doesn't run out building the shaders.
LIMIT="$(cd "$(dirname "$0")/.." && pwd)/build_limit.py"

say() { printf '  · %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*" >&2; }
die() { printf '  ! %s\n' "$*" >&2; exit 1; }

for c in python3 curl sha256sum; do
    command -v "$c" >/dev/null 2>&1 || die "$c not found"
done

mkdir -p "$DIR/models"

# room for <GB> more on the disk, or stop before a download that can't finish
room() {
    free=$(df -Pk "$DIR" | awk 'NR == 2 {print int($4 / 1048576)}')
    [ "${free:-99}" -ge "$1" ] || die "$2 needs about $1 GB of free disk space, and there is $free GB"
}

# download <url> <file> <sha256> <name>: picks up where an interrupted one stopped.
# The file only gets its name once it is complete and is the expected one.
download() {
    if ! is_file "$2.part" "$3"; then
        rc=0
        code=$(curl -fL --retry 3 -C - --progress-bar -w '%{http_code}' -o "$2.part" "$1") || rc=$?
        # A server that can't resume (33), or nothing left to add to a wrong file (416): start over
        case "$rc $code" in
            33*|"22 416") rm -f "$2.part"; rc=0; curl -fL --retry 3 --progress-bar -o "$2.part" "$1" || rc=$? ;;
        esac
        [ "$rc" = 0 ] || die "The download of $4 stopped early (curl error $rc). Run the setup again to continue"
        is_file "$2.part" "$3" || {
            rm -f "$2.part"
            die "The download of $4 is damaged or not the expected file, so it was deleted. Run the setup again to fetch it once more"
        }
    fi
    mv "$2.part" "$2"
}

# is_file <file> <sha256>
is_file() { [ -f "$1" ] && [ "$(sha256sum < "$1")" = "$2  -" ]; }

# checkout <folder> <url> <commit>: just that commit
checkout() {
    git init -q "$1"
    git -C "$1" fetch -q --depth 1 "$2" "$3"
    git -C "$1" -c advice.detachedHead=false checkout -q FETCH_HEAD
}

# The tested versions for a Python <version>, with ready-made x86_64 and aarch64
# packages. On any other Python pip picks, rather than having none that fits.
packages() {
    case $1 in
        3.12|3.13|3.14|3.15) echo "sherpa-onnx==2.0.4 numpy==2.5.5 dbus-fast==5.2.0" ;;
        3.11) echo "sherpa-onnx==2.0.4 numpy==2.4.6 dbus-fast==5.2.0" ;;
        3.10) echo "sherpa-onnx==2.0.4 numpy==2.2.6 dbus-fast==5.0.24" ;;
        *) echo "sherpa-onnx numpy dbus-fast" ;;
    esac
}

# ── 1. Python environment ──
if [ -x "$DIR/venv/bin/python" ] && "$DIR/venv/bin/python" -c "import sherpa_onnx, numpy, dbus_fast" 2>/dev/null; then
    say "Python environment already set up"
else
    say "Setting up the Python environment"
    [ -x "$DIR/venv/bin/python" ] || python3 -m venv "$DIR/venv"
    py=$("$DIR/venv/bin/python" -c 'import sys; print("%d.%d" % sys.version_info[:2])')
    # shellcheck disable=SC2046  # one word per package
    "$DIR/venv/bin/pip" install --quiet --no-cache-dir --disable-pip-version-check $(packages "$py")
fi

# ── 2. Parakeet ──
if [ -f "$DIR/models/$MODEL/encoder.int8.onnx" ]; then
    say "Parakeet model already downloaded"
else
    say "Downloading the Parakeet model (~630 MB)"
    room 1 "The Parakeet model"
    # gathered beside its final place, so an interrupted download never looks finished
    tmp="$DIR/models/.parakeet"
    mkdir -p "$tmp"
    echo "$MODEL_FILES" | while read -r sha f; do
        [ -f "$tmp/$f" ] || download "$MODEL_URL/$f" "$tmp/$f" "$sha" "the Parakeet model"
    done
    rm -rf "${DIR:?}/models/$MODEL"
    mv "$tmp" "$DIR/models/$MODEL"
    # what an interrupted older setup left
    rm -rf "$DIR/models/.unpack" "$DIR/models/.download.tar.bz2" "$DIR/models/.download.tar.bz2.part"
fi

# ── 3. Whisper (GPU) ──
whisper_deps() {
    [ "$CPU_ONLY" = 0 ] || { say "Whisper skipped (--cpu-only)"; return 1; }
    for c in git cc c++ glslc; do
        command -v "$c" >/dev/null 2>&1 || { warn "Whisper skipped: $c not found"; return 1; }
    done
    [ -e /usr/lib/libvulkan.so ] || [ -e /usr/lib/libvulkan.so.1 ] || { warn "Whisper skipped: vulkan-icd-loader not installed"; return 1; }
    ls /usr/share/vulkan/icd.d/*.json >/dev/null 2>&1 || { warn "Whisper skipped: no Vulkan GPU driver installed"; return 1; }
}

if [ -x "$DIR/whisper/whisper-server" ]; then
    say "Whisper server already built"
elif whisper_deps; then
    say "Building the Whisper server for your GPU (a few minutes)"
    B="$DIR/.build"
    rm -rf "$B"
    mkdir -p "$B"
    python3 -m venv "$B/tools"
    # shellcheck disable=SC2086  # one word per package
    "$B/tools/bin/pip" install --quiet --no-cache-dir --disable-pip-version-check $BUILD_TOOLS
    checkout "$B/whisper.cpp" https://github.com/ggml-org/whisper.cpp.git "$WHISPER_REF"
    checkout "$B/Vulkan-Headers" https://github.com/KhronosGroup/Vulkan-Headers.git "$VULKAN_HEADERS_REF"
    checkout "$B/SPIRV-Headers" https://github.com/KhronosGroup/SPIRV-Headers.git "$SPIRV_HEADERS_REF"
    PATH="$B/tools/bin:$PATH"
    cmake -S "$B/SPIRV-Headers" -B "$B/SPIRV-Headers/build" -G Ninja -Wno-deprecated -DCMAKE_INSTALL_PREFIX="$B/prefix" \
        -DSPIRV_HEADERS_ENABLE_TESTS=OFF >/dev/null
    cmake --install "$B/SPIRV-Headers/build" >/dev/null
    libvk=/usr/lib/libvulkan.so
    [ -e "$libvk" ] || libvk=/usr/lib/libvulkan.so.1
    cmake -S "$B/whisper.cpp" -B "$B/whisper.cpp/build" -G Ninja -Wno-deprecated -DCMAKE_BUILD_TYPE=Release \
        -DBUILD_SHARED_LIBS=OFF -DGGML_VULKAN=ON -DGGML_CCACHE=OFF -DWHISPER_BUILD_TESTS=OFF \
        -DCMAKE_PREFIX_PATH="$B/prefix" -DCMAKE_CXX_FLAGS="-I$B/prefix/include" \
        -DVulkan_INCLUDE_DIR="$B/Vulkan-Headers/include" -DVulkan_LIBRARY="$libvk" \
        -DVulkan_GLSLC_EXECUTABLE="$(command -v glslc)" >/dev/null
    if python3 "$LIMIT" run cmake --build "$B/whisper.cpp/build" --target whisper-server >"$B/build.log" 2>&1; then
        mkdir -p "$DIR/whisper"
        install -m755 "$B/whisper.cpp/build/bin/whisper-server" "$DIR/whisper/whisper-server"
        rm -rf "$B"
    else
        warn "Whisper build failed, see $B/build.log (dictation will use Parakeet)"
    fi
fi

if [ -x "$DIR/whisper/whisper-server" ]; then
    if [ -s "$DIR/models/$WHISPER_MODEL" ]; then
        say "Whisper model already downloaded"
    else
        say "Downloading the Whisper model (~1.1 GB)"
        room 2 "The Whisper model"
        download "$WHISPER_MODEL_URL" "$DIR/models/$WHISPER_MODEL" "$WHISPER_MODEL_SHA" "the Whisper model"
    fi
    # Left alone if it exists, so a model you linked yourself is kept.
    if [ -e "$DIR/models/$WHISPER_LINK" ]; then
        say "Whisper model link already set"
    else
        ln -s "$WHISPER_MODEL" "$DIR/models/$WHISPER_LINK"
        say "Linked $WHISPER_MODEL as \"$WHISPER_LINK\""
    fi
fi

# ── 4. Word list ──
if [ -s "$DIR/common-words.txt" ]; then
    say "Word list already downloaded"
else
    say "Downloading the common-words list"
    download "$WORDS_URL" "$DIR/common-words.txt" "$WORDS_SHA" "the common-words list"
fi

# ── 5. Tray icon ──
icons="$DIR/icons/hicolor/scalable/status"
if [ -s "$icons/pillbase-dictation-loaded.svg" ] && [ -s "$icons/pillbase-dictation-unloaded.svg" ]; then
    say "Tray icons already in place"
else
    say "Writing the tray icons"
    mkdir -p "$icons"
    mic='<path d="M8 1.5a2.5 2.5 0 0 0-2.5 2.5v4a2.5 2.5 0 0 0 5 0V4A2.5 2.5 0 0 0 8 1.5z"/><path d="M3.75 7.5a.75.75 0 0 1 .75.75 3.5 3.5 0 0 0 7 0 .75.75 0 0 1 1.5 0 5 5 0 0 1-4.25 4.94V14.5h1.75a.75.75 0 0 1 0 1.5h-5a.75.75 0 0 1 0-1.5h1.75v-1.31A5 5 0 0 1 3 8.25a.75.75 0 0 1 .75-.75z"/>'
    c='#a1a1aa'
    printf '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16"><g fill="%s">%s</g></svg>\n' \
        "$c" "$mic" > "$icons/pillbase-dictation-loaded.svg"
    printf '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16"><defs><mask id="m"><rect width="16" height="16" fill="#fff"/><path d="M1.75 1.75L14.25 14.25" stroke="#000" stroke-width="3.6" stroke-linecap="round"/></mask></defs><g fill="%s" mask="url(#m)">%s</g><path d="M2.25 2.25L13.75 13.75" stroke="%s" stroke-width="1.5" stroke-linecap="round"/></svg>\n' \
        "$c" "$mic" "$c" > "$icons/pillbase-dictation-unloaded.svg"
fi
for c in rsvg-convert magick; do
    command -v "$c" >/dev/null 2>&1 || warn "$c not found: the tray icon will be blank (install librsvg and imagemagick)"
done

say "Done. Turn it on in Settings → Dictation, then hold Right Alt and talk."
