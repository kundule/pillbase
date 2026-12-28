#!/usr/bin/env python3
"""
File search for the launcher's Files tab.

  file-search.py serve         a JSON string per line on stdin, what is typed so far; prints a JSON line per answer:
                                 {"q", "total", "more", "rows": [{"ref", "name", "dir", "kind"}]}
  file-search.py open <ref>    opens it, or shows it in the file manager when opening would run it
  file-search.py show <ref>    shows it in the file manager
  file-search.py copy <ref>    copies its path

serve runs only while the tab is open. It lists the home folder once, with fd or else find, and keeps the names in memory,
so typing never touches the disk again; an answer may come before the list is complete ("more") and is then repeated. Only
the last thing typed is answered. Nothing typed gives the recent files that apps noted down.

A file name can be any bytes, so names are told apart by NUL and a ref is the path percent-encoded. Hidden folders,
caches and network drives are left out, and with them ~/.ssh and the keyrings.
"""

import heapq
import importlib.util
import json
import os
import re
import select
import selectors
import shlex
import shutil
import signal
import stat
import subprocess
import sys
import time
import unicodedata
import xml.etree.ElementTree
from pathlib import Path
from urllib.parse import quote, unquote_to_bytes

HOME = os.path.realpath(os.fsencode(Path.home()))
RECENT = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "recently-used.xbel"
SKIP = ("node_modules", "__pycache__", "cache", "Cache", "caches", "Caches", "lost+found", "keyrings", "*.kdbx", "*.kdb", "*.keyring")
SKIPPED = re.compile(rb"/(\.|(node_modules|__pycache__|[cC]aches?|lost\+found|keyrings)(/|$)|[^/]*\.(kdbx?|keyring)(/|$))")
NETWORK = re.compile(r"(nfs\d*|cifs|smb\w*|9p|afs|ceph|coda|ncpfs|lustre|gfs2?|ocfs2|autofs|davfs|fuse|(fuse\.)?glusterfs|fuse\..*)$")
ROWS = 60
MOST = 200_000_000  # bytes of names
BUDGET = 0.2  # seconds for one answer
KINDS = {ending: kind for kind, endings in {
    "photo": "png jpg jpeg gif webp avif heic heif bmp tif tiff svg xcf psd kra jxl ico raw cr2 nef arw dng",
    "video": "mp4 mkv webm mov avi wmv m4v mpg mpeg ogv flv ts",
    "music": "mp3 flac ogg oga opus m4a aac wav wma mid midi aiff",
    "archive": "zip tar gz tgz bz2 xz zst 7z rar iso img deb rpm jar",
    "terminal": "sh bash zsh fish py js mjs ts tsx jsx c h cc cpp hpp rs go java kt rb pl lua php qml css html xml json yaml yml toml ini conf nix appimage exe bat cmd ps1 desktop",
    "file-text": "txt md pdf doc docx odt rtf epub tex log csv tsv xls xlsx ods ppt pptx odp",
}.items() for ending in endings.split()}
# What is a program whatever its contents say, or can start one.
PROGRAM = re.compile(r"\.(desktop|appimage|sh|bash|zsh|fish|csh|ksh|run|bin|exe|com|scr|pif|msi|msix|bat|cmd|ps1|vb[se]?|wsf|hta|cpl|reg|lnk|url|jar|jnlp|flatpakref|command|service)$", re.I)
PROGRAM_KIND = re.compile(r"application/(x-(desktop|executable|pie-executable|sharedlib|elf|appimage|iso9660-appimage|shellscript|ms-dos-executable|msdos-program|dosexec|msdownload|msi|bat"
                          r"|ms-shortcut|mswinurl|java-archive|java-jnlp-file)|vnd\.(appimage|microsoft\.portable-executable|flatpak\.ref)|java-archive|bat)|text/x-(shellscript|msdos-batch)")


# --- the list of names --------------------------------------------------------------------------------------------

def network_drives(table="/proc/self/mountinfo"):
    """Mounted places below the home folder that may be slow or gone."""
    found = []
    try:
        lines = Path(table).read_bytes().split(b"\n")
    except OSError:
        return []
    for line in lines:
        mount, _, source = line.partition(b" - ")
        if not source:
            continue
        place = re.sub(rb"\\([0-7]{3})", lambda m: bytes([int(m[1], 8)]), mount.split(b" ")[4])
        if place.startswith(HOME + b"/") and NETWORK.match(os.fsdecode(source.split(b" ")[0])):
            found.append(place)
    return found


def lister(away):
    """The command that prints every path as ./folder/name, folders with a slash at the end, each followed by NUL."""
    inside = [re.sub(rb"([\\*?\[\]{}!])", rb"\\\1", p[len(HOME):]) for p in away]
    fd = shutil.which("fd") or shutil.which("fdfind")
    if fd:
        cmd = [fd, "--print0", "--no-ignore", "--color", "never", "--type", "f", "--type", "d", "--type", "l"]
        for p in (*SKIP, *inside):
            cmd += ["--exclude", p]
        return cmd
    cmd = ["find", ".", "-mindepth", "1", "(", "-name", ".*"]
    for p in SKIP:
        cmd += ["-o", "-name", p]
    for p in inside:
        cmd += ["-o", "-path", b"." + p]
    return cmd + [")", "-prune", "-o", "-type", "d", "-printf", "%p/\\0", "-o", "(", "-type", "f", "-o", "-type", "l", ")", "-printf", "%p\\0"]


# --- searching ----------------------------------------------------------------------------------------------------

class Word:
    """One typed word, in small letters. Only ASCII has small letters in bytes, so other letters are looked for in every form."""

    def __init__(self, text):
        self.plain = text.encode("utf-8", "surrogateescape")
        self.ascii = text.isascii()
        if not self.ascii:
            self.re = re.compile(b"".join(self.forms(c) for c in unicodedata.normalize("NFC", text)))

    @staticmethod
    def forms(c):
        if c.isascii():
            return re.escape(c.encode())
        both = {unicodedata.normalize(n, v) for v in (c, c.upper()) for n in ("NFC", "NFD")}
        # the name was put in small letters where it is ASCII
        return b"(?:" + b"|".join(sorted(re.escape(v.encode("utf-8", "surrogateescape").lower()) for v in both)) + b")"

    def find(self, names, start=0, end=sys.maxsize):
        if self.ascii:
            return names.find(self.plain, start, end)
        m = self.re.search(names, start, min(end, len(names)))
        return m.start() if m else -1


def words_of(query):
    text = query.strip()
    home = os.fsdecode(HOME)
    for lead in (home, home[1:], "~"):  # a pasted path
        if text == lead or text.startswith(lead + "/"):
            text = text[len(lead):]
            break
    return re.findall(r"[^\s/]+", text.lower())


def rate(low, start, end, words, phrase):
    """How well an entry fits, less is better, or None: every word somewhere in the path and at least one in the name."""
    stop = end - 1 if low[end - 1] == 47 else end
    name = low.rfind(b"/", start, stop) + 1
    best, elsewhere = 9, 0
    for w in words:
        at = w.find(low, name, stop)
        if at < 0:
            if w.find(low, start, name) < 0:
                return None
            elsewhere += 1
        elif at == name:
            best = min(best, 1)
        elif not (97 <= low[at - 1] <= 122 or 48 <= low[at - 1] <= 57 or low[at - 1] > 127):
            best = min(best, 2)
        else:
            best = min(best, 3)
    if best == 9:
        return None
    if low.startswith(phrase, name) and (name + len(phrase) == stop or low[name + len(phrase)] == 46):
        best = 0
    return best + 4 * elsewhere, low.count(b"/", start, stop), stop - name


def search(low, query, recent=(), stale=lambda: False):
    """([(start, end)] of the best entries, how many fit, whether time ran out). None once more was typed meanwhile."""
    typed = words_of(query)
    if not typed:
        return [], 0, False
    words = [Word(w) for w in typed]
    phrase = " ".join(typed).encode("utf-8", "surrogateescape")
    longest = max(words, key=lambda w: len(w.plain))
    found, late = {}, False
    until = time.monotonic() + BUDGET
    # names that begin with it come first, so that running out of time only costs lesser ones
    first = [Word("/" + typed[0])] if len(words) == 1 else []
    for w in (*first, longest):
        at, n = w.find(low), 0
        while at >= 0:
            start, end = low.rfind(b"\0", 0, at) + 1, low.find(b"\0", at)
            if start not in found:
                fit = rate(low, start, end, words, phrase)
                if fit:
                    found[start] = (fit[0], low[start:end] not in recent, *fit[1:], start, end)
            at, n = w.find(low, end), n + 1
            if n % 512 == 0:
                if stale():
                    return None
                if time.monotonic() > until:
                    late = True
                    break
        until = max(until, time.monotonic() + BUDGET / 2)
    best = heapq.nsmallest(ROWS, found.values())
    return [b[-2:] for b in best], len(found), late


# --- what the launcher shows --------------------------------------------------------------------------------------

def shown(raw):
    """A name as one safe line of text."""
    text = raw.decode("utf-8", "replace")[:300]
    return "".join(c if c.isprintable() or c == "\u200d" else "\ufffd" for c in text)


def below(path, places):
    return any(path == p or path.startswith(p + b"/") for p in places)


def is_folder(path, away):
    """Follows a link, but never onto a network drive."""
    try:
        if stat.S_ISLNK(os.lstat(path).st_mode) and below(os.path.normpath(os.path.join(os.path.dirname(path), os.readlink(path))), away):
            return False
    except OSError:
        return False
    return os.path.isdir(path)


def row(path, away):
    path = path.rstrip(b"/")
    folder, name = os.path.split(path)
    ending = name.rpartition(b".")[2].lower().decode("latin-1") if b"." in name else ""
    return {"ref": quote(path), "name": shown(name), "dir": "~" + shown(folder[len(HOME):]),
            "kind": "folder" if is_folder(path, away) else KINDS.get(ending, "file")}


def recent_files(away):
    """Newest first, from the list that GTK and KDE apps keep of what they opened."""
    found = {}
    try:
        for _, el in xml.etree.ElementTree.iterparse(RECENT):
            if el.tag != "bookmark":
                continue
            ref = el.get("href") or ""
            path = unquote_to_bytes(ref[7:]) if ref.startswith("file:///") else b""
            if path.startswith(HOME + b"/") and b"\0" not in path and b"/../" not in path and not SKIPPED.search(path[len(HOME):]) and not below(path, away):
                found[path] = max(el.get(k) or "" for k in ("added", "modified", "visited"))
            el.clear()
    except (OSError, ValueError, xml.etree.ElementTree.ParseError):
        pass
    out = []
    for path in sorted(found, key=found.get, reverse=True):
        if os.path.lexists(path):
            out.append(path)
            if len(out) == ROWS:
                break
    return out


def serve():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    away = network_drives()
    recent = recent_files(away)
    known = {b"." + p[len(HOME):].lower() for p in recent}
    walk = subprocess.Popen(lister(away), cwd=HOME, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    names, low, done = bytearray(), b"", False
    typed, query, answered = b"", None, 0.0

    def answer():
        nonlocal low, answered
        if words_of(query):
            if len(low) < len(names):
                low = bytes(names[:names.rfind(b"\0") + 1]).lower()
            got = search(low, query, known, lambda: bool(select.select([0], [], [], 0)[0]))
            if got is None:
                return
            best, total, late = got
            rows = [row(HOME + bytes(names[a + 1:b]), away) for a, b in best]
        else:
            rows, total, late = [row(p, away) for p in recent], len(recent), False
        print(json.dumps({"q": query, "total": total, "late": late, "more": not done and bool(words_of(query)), "rows": rows}), flush=True)
        answered = time.monotonic()

    wait = selectors.DefaultSelector()
    wait.register(0, selectors.EVENT_READ)
    wait.register(walk.stdout, selectors.EVENT_READ)
    try:
        while True:
            fresh = False
            for key, _ in wait.select():
                got = os.read(key.fd, 1 << 20)
                if key.fd == 0:
                    if not got:
                        return
                    *lines, typed = (typed + got).split(b"\n")
                    if lines:
                        query, fresh = json.loads(lines[-1]), True
                    continue
                names += got
                if not got or len(names) > MOST:
                    done = True
                    wait.unregister(walk.stdout)
                    walk.kill()
                    fresh = fresh or bool(query)
            if query is not None and (fresh or (not done and query and time.monotonic() - answered > 0.4)):
                answer()
    except BrokenPipeError:
        os.dup2(os.open(os.devnull, os.O_WRONLY), 1)
    finally:
        walk.kill()


# --- opening ------------------------------------------------------------------------------------------------------

def agent():
    """Ask AI's rules on which programs run what they are given."""
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    spec = importlib.util.spec_from_file_location("askagent", Path(__file__).resolve().parent / "askagent.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def said(*cmd):
    try:
        out = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, timeout=10, check=False).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return out.decode("utf-8", "replace").strip()


def start(cmd):
    subprocess.Popen(cmd, cwd=HOME, start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def is_program(path, kinds):
    if PROGRAM.search(os.fsdecode(path)) or any(PROGRAM_KIND.fullmatch(k) for k in kinds):
        return True
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as f:
        head = f.read(4096)
    return head[:2] in (b"#!", b"MZ") or head[:4] == b"\x7fELF" or b"[Desktop Entry]" in head


def entry(ident, folders):
    """(Exec split into words, whether it needs a terminal) of a desktop file, or None."""
    for f in (f for root in folders if root.is_dir() for f in root.rglob("*.desktop")):
        if f.name not in (ident, ident.partition("-")[2]):  # an id like kde-x.desktop may stand for kde/x.desktop
            continue
        try:
            main = f.read_text("utf-8", "replace").split("[Desktop Entry]", 1)[1].split("\n[", 1)[0]
            return shlex.split(re.search(r"^Exec\s*=\s*(.*)$", main, re.M)[1]), bool(re.search(r"^Terminal\s*=\s*true\s*$", main, re.M))
        except (OSError, IndexError, TypeError, ValueError):
            return None
    return None


def filled(words, path):
    out = []
    for w in words:
        if w in ("%f", "%F"):
            out.append(path)
        elif w in ("%u", "%U"):
            out.append("file://" + quote(path))
        elif not re.fullmatch("%[a-zA-Z]", w):
            out.append(w.replace("%%", "%"))
    return out


def open_file(path):
    """Opens a folder or a file the way its default app shows it; anything that would run goes to the file manager instead."""
    real = os.path.realpath(path)
    mode = os.stat(real).st_mode
    if stat.S_ISDIR(mode):
        return start(["xdg-open", real])
    if not stat.S_ISREG(mode):
        return show(path)
    kind = said("xdg-mime", "query", "filetype", real).partition(";")[0]
    if not kind or is_program(real, (kind, said("file", "--brief", "--mime-type", "--", real))):
        return show(path)
    if kind in ("inode/x-empty", "application/x-zerosize"):  # nothing in it yet, so an editor is what helps
        kind = "text/plain"
    ask = agent()
    ident = said("xdg-mime", "query", "default", kind)
    stand_in = not ident and kind.startswith("text/")
    if stand_in:  # Markdown and the like, when only plain text has an app
        kind = "text/plain"
        ident = said("xdg-mime", "query", "default", kind)
    if not ident or ask.runs_it(kind):
        return show(path)
    app = entry(ident, ask.app_folders())
    # xdg-open starts a terminal app without a terminal, so nothing would show
    if app and (app[1] or stand_in):
        cmd = filled(app[0], os.fsdecode(real))
        return start([os.environ.get("TERMINAL") or "ghostty", "-e", *cmd] if app[1] else cmd)
    start(["xdg-open", real])


def show(path):
    """The file manager on the folder, with the file picked where it can do that."""
    call = ["dbus-send", "--session", "--print-reply", "--reply-timeout=5000", "--dest=org.freedesktop.FileManager1", "/org/freedesktop/FileManager1",
            "org.freedesktop.FileManager1.ShowItems", "array:string:file://" + quote(path), "string:"]
    try:
        if subprocess.run(call, stdin=subprocess.DEVNULL, capture_output=True, timeout=8, check=False).returncode == 0:
            return
    except (OSError, subprocess.TimeoutExpired):
        pass
    start(["xdg-open", os.path.dirname(path)])


def copy(path):
    subprocess.run(["wl-copy", "--type", "text/plain"], input=path, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)


def main(args):
    if args == ["serve"]:
        return serve()
    act = {"open": open_file, "show": show, "copy": copy}.get(args[0]) if len(args) == 2 else None
    path = unquote_to_bytes(args[1]) if act else b""
    if not path.startswith(b"/") or b"\0" in path:
        sys.exit(__doc__.strip())
    if act is not copy and not os.path.exists(path):
        path, act = os.path.dirname(path), show  # gone, or a link to nowhere
        if not os.path.isdir(path):
            sys.exit(1)
    act(path)


if __name__ == "__main__":
    main(sys.argv[1:])
