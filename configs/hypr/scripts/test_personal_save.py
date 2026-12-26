#!/usr/bin/env python3
"""
Self-test for personal-save.py against a throwaway bare repo in a temp dir. No network, no
touching the user's real settings: HOME and the XDG dirs point into the temp dir.
"""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "personal-save.py"
GIT_ID = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
          "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}


def git(*args, cwd=None):
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True,
                          env=dict(os.environ, **GIT_ID)).stdout.strip()


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def run(env, verb):
    r = subprocess.run([sys.executable, str(SCRIPT), verb], capture_output=True, text=True, env=env)
    assert r.returncode == 0, r.stderr
    return json.loads(r.stdout)


def states(data):
    return {f["key"]: f["state"] for f in data["files"]}


def main():
    tmp = Path(tempfile.mkdtemp())
    remote = tmp / "remote.git"
    git("init", "-q", "--bare", "-b", "main", str(remote))
    seed = tmp / "seed"
    git("clone", "-q", str(remote), str(seed))
    write(seed / "state/pillbase/flags.json", '{"a": 1}\n')
    write(seed / "README.md", "personal\n")
    git("add", "-A", cwd=seed)
    git("commit", "-qm", "seed", cwd=seed)
    git("push", "-q", "origin", "HEAD:main", cwd=seed)

    home = tmp / "home"
    env = dict(os.environ, HOME=str(home), XDG_STATE_HOME="", XDG_CONFIG_HOME="", XDG_DATA_HOME="",
               PILLBASE_PERSONAL=str(remote), PILLBASE_PERSONAL_DIR="")
    for k in GIT_ID:
        env.pop(k, None)
    state = home / ".local/state/pillbase"
    write(state / "flags.json", '{"a": 1}\n')
    write(state / "presets.json", '{"user": []}\n')
    write(home / ".config/hypr/modules/monitors.lua", "hl.monitor({})\n")

    # Before any clone: everything reads as new, nothing is written.
    d = run(env, "status")
    assert d["clone"] is False and d["changed"] == 3, d

    # First save clones, commits what differs and pushes it.
    d = run(env, "save")
    assert d["status"] == "saved", d
    assert set(states(d).values()) == {"same"}, d
    host = d["host"]
    assert git("--git-dir", str(remote), "show", f"main:hosts/{host}/config/hypr/modules/monitors.lua") \
        == "hl.monitor({})"
    msg = git("--git-dir", str(remote), "log", "-1", "--format=%s", "main")
    assert msg == f"Save presets and monitor layout from {host}", msg

    # Nothing changed: no new commit.
    head = git("--git-dir", str(remote), "rev-parse", "main")
    assert run(env, "save")["status"] == "same"
    assert git("--git-dir", str(remote), "rev-parse", "main") == head

    # Another machine pushed meanwhile; a local change still lands on top of it.
    write(seed / "hosts/other/config/hypr/modules/monitors.lua", "other\n")
    git("pull", "-q", "origin", "main", cwd=seed)
    git("add", "-A", cwd=seed)
    git("commit", "-qm", "other host", cwd=seed)
    git("push", "-q", "origin", "HEAD:main", cwd=seed)
    write(state / "flags.json", '{"a": 2}\n')
    assert states(run(env, "status"))["flags"] == "changed"
    d = run(env, "save")
    assert d["status"] == "saved", d
    assert git("--git-dir", str(remote), "log", "-1", "--format=%s", "main") == f"Save pill flags from {host}"
    assert git("--git-dir", str(remote), "show", "main:hosts/other/config/hypr/modules/monitors.lua") == "other"

    # Push refused: the commit is kept and reported, and the next save sends it.
    hook = remote / "hooks/pre-receive"
    write(hook, "#!/bin/sh\nexit 1\n")
    hook.chmod(0o755)
    write(state / "presets.json", '{"user": [1]}\n')
    d = run(env, "save")
    assert d["status"] == "unpushed" and d["unpushed"] == 1, d
    hook.unlink()
    d = run(env, "save")
    assert d["status"] == "saved" and d["unpushed"] == 0, d
    assert git("--git-dir", str(remote), "show", "main:state/pillbase/presets.json") == '{"user": [1]}'

    # A brand-new repo with no commits: a refused push is kept, the next save fills the repo.
    empty = tmp / "empty.git"
    git("init", "-q", "--bare", "-b", "main", str(empty))
    env.update(PILLBASE_PERSONAL=str(empty), PILLBASE_PERSONAL_DIR=str(tmp / "empty-clone"))
    hook = empty / "hooks/pre-receive"
    write(hook, "#!/bin/sh\nexit 1\n")
    hook.chmod(0o755)
    d = run(env, "save")
    assert d["status"] == "unpushed" and d["unpushed"] == 1, d
    hook.unlink()
    d = run(env, "save")
    assert d["status"] == "saved" and d["unpushed"] == 0, d
    assert git("--git-dir", str(empty), "show", "main:state/pillbase/presets.json") == '{"user": [1]}'
    write(state / "presets.json", '{"user": [2]}\n')
    d = run(env, "save")
    assert d["status"] == "saved" and d["unpushed"] == 0, d

    print("personal-save: all checks passed")


if __name__ == "__main__":
    main()
