#!/usr/bin/env python3
"""
Keeps a compile from using up this computer's memory. The installer, the in-app package updates and the
dictation setup all build through this:

  build_limit.py jobs              how many compile jobs fit in the memory that is free now
  build_limit.py run <command...>  run a build under the limits below; exits with the command's own code

- as many jobs as fit: about 1 GB each (the engine's largest files take 0.8 GB), with 1 GB left for everything
  else, or 2 GB when there is no swap
- a hard cap on the memory all of it may hold together, through a systemd user scope, so a build that needs more
  is stopped by itself instead of the kernel picking the terminal or the session. Swap stays allowed. Without a
  systemd user session the build runs without the cap
- lowest processor and disk priority, so the desktop stays usable
- makepkg throws MAKEFLAGS from the environment away when its own config sets it, so it gets a config that loads
  the system's and the user's first and then sets the limits
- a build that ran out of memory is tried once more with a single job
"""

import os
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

GB = 1024 * 1024  # in kB, as /proc/meminfo counts
OUT_OF_MEMORY = 137

# Runs inside the scope: its own memory.events says whether the cap stopped anything.
WATCH = r'''
"$@"
rc=$?
if [ "$rc" != 0 ] && grep -qE '^oom_kill [1-9]' "/sys/fs/cgroup$(cut -d: -f3- /proc/self/cgroup)/memory.events" 2>/dev/null; then
    exit 137
fi
exit "$rc"
'''


def meminfo():
    """/proc/meminfo in kB, {} when it can't be read. PILLBASE_MEMINFO names another file, for tests."""
    try:
        with open(os.environ.get("PILLBASE_MEMINFO") or "/proc/meminfo") as f:
            return {l.split(":")[0]: int(l.split()[1]) for l in f if ":" in l}
    except (OSError, IndexError, ValueError):
        return {}


def jobs(mem=None):
    mem = meminfo() if mem is None else mem
    if "MemAvailable" not in mem:
        return 1
    reserve = GB if mem.get("SwapTotal") else 2 * GB
    return max(1, min(os.cpu_count() or 1, (mem["MemAvailable"] - reserve) // GB))


def cap_kb(mem=None):
    """The most a build may hold: what is free now less 1 GB, and never under 1 GB. 0 when unknown."""
    mem = meminfo() if mem is None else mem
    return max(GB, mem["MemAvailable"] - GB) if "MemAvailable" in mem else 0


def makepkg_conf(n, small):
    """
    makepkg settings on top of this computer's own. On a small one also no link-time optimization, which
    links everything in one go, and no build folder in /tmp, which is memory.
    """
    lines = [
        "source /etc/makepkg.conf",
        'for f in /etc/makepkg.conf.d/*.conf; do [[ -r $f ]] && source "$f"; done',
        'if [[ -r ${XDG_CONFIG_HOME:-$HOME/.config}/pacman/makepkg.conf ]]; then',
        '    source "${XDG_CONFIG_HOME:-$HOME/.config}/pacman/makepkg.conf"',
        'elif [[ -r $HOME/.makepkg.conf ]]; then',
        '    source "$HOME/.makepkg.conf"',
        "fi",
        f'MAKEFLAGS="-j{n}"',
        f'NINJAFLAGS="-j{n}"',
        f'LTOFLAGS="${{LTOFLAGS/-flto=auto/-flto={n}}}"',
    ]
    if small:
        lines += [
            'OPTIONS=("${OPTIONS[@]/#lto/!lto}")',
            'case ${BUILDDIR:-} in /tmp|/tmp/*|/dev/shm*|/run/*) unset BUILDDIR ;; esac',
        ]
    return "\n".join(lines) + "\n"


def build_env(n, small, folder):
    """The environment every kind of build here reads its limit from."""
    env = dict(os.environ, MAKEFLAGS=f"-j{n}", CMAKE_BUILD_PARALLEL_LEVEL=str(n), CARGO_BUILD_JOBS=str(n))
    if os.path.isfile("/etc/makepkg.conf"):
        conf = Path(folder) / "makepkg.conf"
        conf.write_text(makepkg_conf(n, small))
        env["MAKEPKG_CONF"] = str(conf)
        if small and env.get("BUILDDIR", "").startswith(("/tmp", "/dev/shm", "/run/")):
            del env["BUILDDIR"]
    return env


def small(mem=None):
    """Under 16 GB of memory."""
    mem = meminfo() if mem is None else mem
    return mem.get("MemTotal", 0) < 15 * GB


def wrap(argv, cap):
    """argv with low priority, inside a capped scope where systemd can give one. Returns (argv, capped)."""
    quiet = ["nice", "-n", "19"] + (["ionice", "-c", "3"] if shutil.which("ionice") else [])
    if cap and shutil.which("systemd-run"):
        scope = ["systemd-run", "--user", "--scope", "--quiet", "--collect", "-p", f"MemoryMax={cap}K",
                 "-p", "OOMPolicy=continue"]
        # it needs a user session: ssh into a box without one, or a chroot, has none. Since version 254 it also
        # replaces $words in the command unless told not to; older ones don't know the option and don't replace
        for extra in (["--expand-environment=no"], []):
            if subprocess.run([*scope, *extra, "true"], capture_output=True, check=False).returncode == 0:
                return [*scope, *extra, "sh", "-c", WATCH, "sh", *quiet, *argv], True
    return [*quiet, *argv], False


def run(argv, cwd=None, stdout=None, stderr=None, stdin=None, say=print):
    """Run one build; returns its exit code, OUT_OF_MEMORY when it still didn't fit with one job."""
    with tempfile.TemporaryDirectory(prefix="pillbase-build-") as folder:
        n = jobs()
        while True:
            mem = meminfo()
            cmd, capped = wrap(argv, cap_kb(mem))
            rc = subprocess.run(cmd, cwd=cwd, env=build_env(n, small(mem), folder), stdout=stdout, stderr=stderr,
                                stdin=stdin, check=False).returncode
            if rc < 0:
                rc = 128 - rc
            # without the cap nothing tells why a build failed, so a small computer gets the second try anyway
            if n == 1 or rc == 0 or not (rc == OUT_OF_MEMORY or (not capped and small(mem))):
                return rc
            n = 1
            say("Trying once more with a single job, which needs the least memory")


def shell_line(cmd):
    """A shell command line that runs cmd (itself shell) under the limits."""
    return f"{shlex.quote(sys.executable)} {shlex.quote(os.path.abspath(__file__))} run sh -c {shlex.quote(cmd)}"


def main(argv):
    if argv[1:] == ["jobs"]:
        print(jobs())
        return 0
    if len(argv) > 2 and argv[1] == "run":
        try:
            return run(argv[2:])
        except KeyboardInterrupt:
            return 130
        except OSError as exc:
            print(exc, file=sys.stderr)
            return 127
    print("usage: build_limit.py jobs | run <command...>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
