#!/usr/bin/env python3
"""
Self-test for personal-save.py against a throwaway bare repo in a temp dir. No network, no
touching the user's real settings: HOME and the XDG dirs point into the temp dir. GitHub is a
stand-in ssh that opens the repos in that dir, and a stand-in gh that says who may see them.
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


def on_github(repo):
    return f"git@github.com:t/{repo}"


def main():
    tmp = Path(tempfile.mkdtemp())
    write(tmp / "bin/ssh", """#!/bin/sh
for last; do :; done
echo "$last" >>"$FAKE/ssh.log"
name=${last#*/}
exec "${last%% *}" "$FAKE/${name%\\'}"
""")
    write(tmp / "bin/gh", """#!/bin/sh
echo "$*" >>"$FAKE/gh.log"
[ -s "$FAKE/seen" ] || { echo "HTTP 404" >&2; exit 1; }
cat "$FAKE/seen"
""")
    for name in ("ssh", "gh"):
        (tmp / "bin" / name).chmod(0o755)
    write(tmp / "seen", "private\n")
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
               PILLBASE_PERSONAL=on_github("remote.git"), PILLBASE_PERSONAL_DIR="", FAKE=str(tmp),
               PATH=f"{tmp}/bin:{os.environ['PATH']}", GIT_SSH_COMMAND=str(tmp / "bin/ssh"), GIT_SSH_VARIANT="ssh",
               GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_SYSTEM="/dev/null")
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

    # Only a repo that GitHub calls private gets anything, on every save anew; what was refused goes out once it is.
    clone = home / ".local/share/pillbase-personal"
    head = git("--git-dir", str(remote), "rev-parse", "main")
    write(state / "presets.json", '{"user": ["mine"]}\n')

    def refused(words, url=None, seen="private\n"):
        write(tmp / "seen", seen)
        git("config", "--replace-all", "remote.origin.pushurl", url or on_github("remote.git"), cwd=clone)
        d = run(env, "save")
        assert git("--git-dir", str(remote), "rev-parse", "main") == head, ("pushed anyway", words)
        assert d["status"] == "unpushed" and words in d["error"], (words, d)
    refused("t/remote is public on GitHub", seen="public\n")
    refused("is internal on GitHub", seen="internal\n")
    for unclear in ("", "null\n", "private\npublic\n"):
        refused("Couldn't check", seen=unclear)
    for elsewhere in (str(remote), "https://gitlab.com/t/remote.git", "https://github.com.evil.org/t/remote.git",
                      "https://evil.org/github.com/t/remote.git", "git@evil.org:t/remote.git", "http://github.com/t/remote.git"):
        refused("isn't on github.com", url=elsewhere)
    git("config", "url.https://gitlab.com/.pushInsteadOf", "git@github.com:", cwd=clone)
    git("config", "--unset-all", "remote.origin.pushurl", cwd=clone)
    d = run(env, "save")
    assert d["status"] == "unpushed" and "isn't on github.com" in d["error"], ("a rewritten address", d)
    git("config", "--remove-section", "url.https://gitlab.com/", cwd=clone)
    git("config", "--add", "remote.origin.pushurl", on_github("remote.git"), cwd=clone)
    git("config", "--add", "remote.origin.pushurl", "https://gitlab.com/t/second.git", cwd=clone)
    d = run(env, "save")
    assert d["status"] == "unpushed" and "isn't on github.com" in d["error"], ("a second address", d)
    git("config", "--unset-all", "remote.origin.pushurl", cwd=clone)

    # A push address or default remote of its own: that one is asked about, and the push goes nowhere else.
    aside = tmp / "aside.git"
    git("init", "-q", "--bare", "-b", "main", str(aside))
    git("remote", "add", "aside", on_github("aside.git"), cwd=clone)
    git("config", "remote.pushDefault", "aside", cwd=clone)
    (tmp / "gh.log").unlink()
    d = run(env, "save")
    assert d["status"] == "saved" and d["unpushed"] == 0, d
    assert git("--git-dir", str(remote), "show", "main:state/pillbase/presets.json") == '{"user": ["mine"]}'
    assert not git("--git-dir", str(aside), "for-each-ref"), "pushed to a remote nobody asked about"
    asked = (tmp / "gh.log").read_text().splitlines()
    assert asked == ["api --hostname github.com repos/t/remote --jq .visibility"], asked

    write(state / "presets.json", '{"user": [1]}\n')

    # A brand-new repo with no commits: a refused push is kept, the next save fills the repo.
    empty = tmp / "empty.git"
    git("init", "-q", "--bare", "-b", "main", str(empty))
    env.update(PILLBASE_PERSONAL=on_github("empty.git"), PILLBASE_PERSONAL_DIR=str(tmp / "empty-clone"))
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

    # The folder from before the rename, with a machine that still saves there. `half` is a clone an earlier version left
    # with the move staged but never committed; `stuck` is one where that already ended in a conflict.
    for case in ("clean", "half", "stuck"):
        bare, old, clone = tmp / f"{case}.git", tmp / f"{case}-old", tmp / f"{case}-clone"
        git("init", "-q", "--bare", "-b", "main", str(bare))
        git("clone", "-q", str(bare), str(old))
        write(old / "state/ricelin/flags.json", "old\n")
        write(old / "state/ricelin/mine.json", "only in the repo\n")

        def old_saves(content):
            if content != "old\n":
                git("pull", "-q", "--rebase", "origin", "main", cwd=old)
            write(old / "state/ricelin/flags.json", content)
            git("add", "-A", cwd=old)
            git("commit", "-qm", "old machine", cwd=old)
            git("push", "-q", "origin", "HEAD:main", cwd=old)
        old_saves("old\n")
        env.update(PILLBASE_PERSONAL=on_github(f"{case}.git"), PILLBASE_PERSONAL_DIR=str(clone))
        if case != "clean":
            git("clone", "-q", str(bare), str(clone))
            git("mv", "state/ricelin", "state/pillbase", cwd=clone)
            write(clone / "state/pillbase/flags.json", "first save\n")
            git("add", "state/pillbase/flags.json", cwd=clone)
            git("commit", "-qm", "Save", "--", "state/pillbase/flags.json", cwd=clone)
            git("push", "-q", cwd=clone)
        if case == "stuck":
            old_saves("changed on the old machine\n")
            subprocess.run(["git", "pull", "-q", "--rebase", "--autostash"], cwd=clone, capture_output=True, env=dict(os.environ, **GIT_ID))
            assert git("ls-files", "--unmerged", cwd=clone), "the clone is stuck as it was for real"
        if case != "clean":
            git("remote", "set-url", "origin", on_github(f"{case}.git"), cwd=clone)
        for n in range(3):
            write(state / "flags.json", f"{case} {n}\n")
            d = run(env, "save")
            assert d["status"] == "saved" and d["unpushed"] == 0, (case, n, d)
            assert not git("status", "--porcelain", cwd=clone), (case, n, git("status", "--porcelain", cwd=clone))
            show = lambda path: git("--git-dir", str(bare), "show", f"main:{path}")
            assert show("state/pillbase/flags.json") == f"{case} {n}"
            assert show("state/pillbase/mine.json") == "only in the repo"
            old_saves(f"old machine {n}\n")

    print("personal-save: all checks passed")


if __name__ == "__main__":
    main()
