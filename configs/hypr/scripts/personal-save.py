#!/usr/bin/env python3
"""
Save this machine's settings back to the private pillbase-personal repo, the reverse of the
installer's "Restore my settings" extra. Settings > Updates drives it.

  personal-save.py status   JSON: which of the saved files differ from what the repo holds
  personal-save.py save     pull, copy them in, commit and push; JSON result

What it saves, at the paths the installer restores from:
  ~/.local/state/pillbase/flags.json    -> state/pillbase/flags.json
  ~/.local/state/pillbase/presets.json  -> state/pillbase/presets.json
  ~/.config/hypr/modules/monitors.lua  -> hosts/<hostname>/config/hypr/modules/monitors.lua

The repo lives in ~/.local/share/pillbase-personal, the same clone the installer uses; it is
cloned on the first save if it is missing. The repo is $PILLBASE_PERSONAL, else
<your GitHub user>/pillbase-personal. Pushing uses your own git credentials (gh auth setup-git).
A commit that could not be pushed stays in the clone and goes out with the next save.
Nothing is pushed unless GitHub says, right before, that the repo is private.
"""

import json
import os
import re
import shutil
import socket
import subprocess
import sys
from pathlib import Path

HOME = Path.home()
DATA = Path(os.environ.get("XDG_DATA_HOME") or (HOME / ".local" / "share"))
STATE = Path(os.environ.get("XDG_STATE_HOME") or (HOME / ".local" / "state"))
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or (HOME / ".config"))
CLONE = Path(os.environ.get("PILLBASE_PERSONAL_DIR") or (DATA / "pillbase-personal"))
GIT_ENV = dict(os.environ, GIT_TERMINAL_PROMPT="0", GIT_ASKPASS="true", SSH_ASKPASS="true",
               GIT_SSH_COMMAND=os.environ.get("GIT_SSH_COMMAND", "ssh -o BatchMode=yes"))


def host():
    try:
        return Path("/etc/hostname").read_text().strip() or socket.gethostname()
    except OSError:
        return socket.gethostname()


def items():
    """(key, label, local file, path in the repo) for everything a save writes."""
    h = host()
    return [
        ("flags", "Pill flags", STATE / "pillbase" / "flags.json", "state/pillbase/flags.json"),
        ("presets", "Presets", STATE / "pillbase" / "presets.json", "state/pillbase/presets.json"),
        ("monitors", "Monitor layout", CONFIG / "hypr" / "modules" / "monitors.lua",
         f"hosts/{h}/config/hypr/modules/monitors.lua"),
    ]


def git(*args, timeout=60):
    try:
        r = subprocess.run(["git", "-C", str(CLONE), *args], capture_output=True, text=True,
                           env=GIT_ENV, timeout=timeout)
    except subprocess.TimeoutExpired:
        return False, "git " + args[0] + " timed out"
    except OSError as exc:
        return False, str(exc)
    out = (r.stdout.strip() if r.returncode == 0 else (r.stderr.strip() or r.stdout.strip()))
    return r.returncode == 0, out


def repo_url():
    """$PILLBASE_PERSONAL, else <gh user>/pillbase-personal; "" when neither is known."""
    url = os.environ.get("PILLBASE_PERSONAL", "")
    if url or not shutil.which("gh"):
        return url
    try:
        user = subprocess.run(["gh", "api", "user", "--jq", ".login"], capture_output=True,
                              text=True, timeout=15).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        user = ""
    return f"https://github.com/{user}/pillbase-personal.git" if user else ""


GITHUB_URL = re.compile(r"(?:https://(?:[^/@]+@)?github\.com/|(?:ssh://)?git@github\.com[:/])([\w.-]+)/([\w.-]+?)(?:\.git)?/?")


def not_private(remote):
    """Why nothing may be pushed to this remote, "" once GitHub says that every address it pushes to is private."""
    ok, out = git("remote", "get-url", "--push", "--all", remote)
    if not ok or not out:
        return "The clone has no address to push to."
    for url in out.splitlines():
        m = GITHUB_URL.fullmatch(url)
        if not m:
            return "The settings repo isn't on github.com, so there is no telling whether it is private."
        try:  # follows a renamed repo, as the push does
            r = subprocess.run(["gh", "api", "--hostname", "github.com", f"repos/{m[1]}/{m[2]}", "--jq", ".visibility"],
                               capture_output=True, text=True, timeout=20)
        except (OSError, subprocess.TimeoutExpired):
            r = None
        seen = r.stdout.strip() if r and r.returncode == 0 else ""
        if seen in ("public", "internal"):
            return f"{m[1]}/{m[2]} is {seen} on GitHub. Make it private first."
        if seen != "private":
            return "Couldn't check with gh that the settings repo is private."
    return ""


def push():
    """To the remote that was checked, by name: pushRemote and pushDefault could send a plain push elsewhere."""
    branch = git("symbolic-ref", "-q", "--short", "HEAD")[1]
    follows = has_upstream()
    remote = git("config", f"branch.{branch}.remote")[1] if follows else "origin"
    target = git("config", f"branch.{branch}.merge")[1] if follows else f"refs/heads/{branch}"
    why = not_private(remote)
    if why:
        return False, why
    return git("push", "-q", *([] if follows else ["-u"]), remote, f"HEAD:{target}", timeout=120)


def has_clone():
    return (CLONE / ".git").exists()


def read(path):
    try:
        return path.read_bytes()
    except OSError:
        return None


def compare():
    """Per item: same (repo matches), changed, new (repo has none yet) or missing (nothing here to save)."""
    rows = []
    for key, label, local, rel in items():
        mine = read(local)
        theirs = read(CLONE / rel) if has_clone() else None
        if mine is None:
            state = "missing"
        elif theirs is None:
            state = "new"
        elif mine == theirs:
            state = "same"
        else:
            state = "changed"
        rows.append({"key": key, "label": label, "path": rel, "state": state})
    return rows


def has_upstream():
    """False while the branch has nothing on GitHub to follow, as in a brand-new empty repo."""
    return git("rev-parse", "-q", "--verify", "@{u}")[0]


def unpushed():
    ok, out = git("rev-list", "--count", "@{u}..HEAD" if has_upstream() else "HEAD")
    try:
        return int(out) if ok else 0
    except ValueError:
        return 0


def last_saved():
    ok, out = git("log", "-1", "--format=%ct", "--", *[rel for _, _, _, rel in items()])
    try:
        return int(out) if ok and out else 0
    except ValueError:
        return 0


def report(status, **extra):
    rows = compare()
    data = {
        "status": status,
        "host": host(),
        "clone": has_clone(),
        "files": rows,
        "changed": sum(1 for r in rows if r["state"] in ("changed", "new")),
        "unpushed": unpushed() if has_clone() else 0,
        "lastSaved": last_saved() if has_clone() else 0,
    }
    data.update(extra)
    return data


def ensure_clone():
    if has_clone():
        return True, ""
    url = repo_url()
    if not url:
        return False, "No pillbase-personal repo found. Sign in with gh, or set PILLBASE_PERSONAL to its URL."
    CLONE.parent.mkdir(parents=True, exist_ok=True)
    try:
        r = subprocess.run(["git", "clone", "-q", url, str(CLONE)], capture_output=True, text=True,
                           env=GIT_ENV, timeout=120)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return False, f"Couldn't clone {url}: {exc}"
    if r.returncode != 0:
        return False, f"Couldn't clone {url}: {r.stderr.strip()}"
    return True, ""


def ensure_identity():
    """Commit as the user's git identity; a machine with none set gets a local one for this repo only."""
    ok, email = git("config", "user.email")
    if ok and email:
        return
    user = os.environ.get("USER") or "pillbase"
    git("config", "user.name", user)
    git("config", "user.email", f"{user}@{host()}")


OLD, NEW = "state/ricelin", "state/pillbase"


def unstick():
    """
    Undo what an earlier version left behind: it staged the move below without committing it, and once another machine had
    saved too, that ended in a conflict no later save could get past. What this machine saves is written again from its live
    files, and git keeps the other changes in the clone in its stash.
    """
    git("rebase", "--abort")
    if git("ls-files", "--unmerged")[1]:
        git("reset", "-q", "--hard")
    elif not git("diff", "--cached", "--quiet", "--", OLD)[0]:
        for folder in (OLD, NEW):  # one by one, as a name git doesn't know fails the whole call
            git("restore", "--staged", "--worktree", "--", folder)


def move_old_folder():
    """
    The folder's name before the rename. In a commit of its own, as the one for the settings names only their files. A
    machine from before the rename may still save to the old folder, so what the new one already has stays where it is.
    """
    moved = False
    for f in git("ls-files", "--", OLD)[1].splitlines():
        dest = NEW + f[len(OLD):]
        if (CLONE / dest).exists():
            continue
        (CLONE / dest).parent.mkdir(parents=True, exist_ok=True)
        ok, out = git("mv", f, dest)
        if not ok:
            return False, out
        moved = True
    if not moved:
        return True, ""
    ensure_identity()
    return git("commit", "-q", "-m", f"Move {OLD} to {NEW}", "--", OLD, NEW)


def save():
    ok, err = ensure_clone()
    if not ok:
        return report("error", error=err)
    unstick()

    ok, out = (True, "") if has_upstream() else git("ls-remote", "--heads", "origin")
    if has_upstream() or not ok or out:  # an empty repo has nothing to pull yet
        ok, out = git("pull", "-q", "--rebase", "--autostash", timeout=120)
    if not ok:
        git("rebase", "--abort")
        tail = out.splitlines()[-1] if out else ""
        return report("error", error=("Couldn't pull the latest copy first. " + tail).strip())

    ok, out = move_old_folder()
    if not ok:
        return report("error", error=f"Couldn't rename {OLD} in the repo: {out}")

    paths = []
    for _, _, local, rel in items():
        data = read(local)
        if data is None:
            continue
        dest = CLONE / rel
        try:
            dest.parent.mkdir(parents=True, exist_ok=True)
            if read(dest) != data:
                tmp = dest.with_name(dest.name + ".saving")
                tmp.write_bytes(data)
                os.replace(tmp, dest)
        except OSError as exc:
            return report("error", error=f"Couldn't write {rel}: {exc}")
        paths.append(rel)
    if not paths:
        return report("error", error="Nothing to save on this machine yet.")

    ok, out = git("add", "--", *paths)
    if not ok:
        return report("error", error="git add failed: " + out)

    committed = False
    if not git("diff", "--cached", "--quiet", "--", *paths)[0]:
        ensure_identity()
        _, changed = git("diff", "--cached", "--name-only", "--", *paths)
        changed = set(changed.splitlines())
        names = [label for _, label, _, rel in items() if rel in changed] or ["settings"]
        names = [n.lower() for n in names]
        what = names[0] if len(names) == 1 else ", ".join(names[:-1]) + " and " + names[-1]
        msg = f"Save {what} from {host()}"
        ok, out = git("commit", "-q", "-m", msg, "--", *paths)
        if not ok:
            return report("error", error="Commit failed: " + out)
        committed = True

    if unpushed() == 0:
        return report("saved" if committed else "same")
    ok, out = push()
    if not ok:
        tail = out.splitlines()[-1] if out else ""
        return report("unpushed", error="Saved here but couldn't push. It goes out with the next save. " + tail)
    return report("saved")


def main():
    verb = sys.argv[1] if len(sys.argv) > 1 else "status"
    if verb == "status":
        data = report("ok")
    elif verb == "save":
        data = save()
    else:
        print(__doc__, file=sys.stderr)
        return 2
    print(json.dumps(data))
    return 0


if __name__ == "__main__":
    sys.exit(main())
