#!/usr/bin/env bash
#
# Self-check for lock.sh: fakes hyprctl, grim and qs on PATH, then asserts that a
# screenshot that never finishes delays the lock but never stops it.

set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
fake="$(mktemp -d)"
trap 'rm -rf "$fake"' EXIT
mkdir "$fake/bin" "$fake/run"

cat >"$fake/bin/hyprctl" <<'EOF'
#!/bin/sh
echo '[{"name":"DP-1"},{"name":"DP-2"}]'
EOF
# DP-2 is a screen that is off: it writes half a picture and hangs.
cat >"$fake/bin/grim" <<'EOF'
#!/bin/sh
echo picture >"$3"
[ "$2" = DP-1 ] || exec sleep 60
EOF
cat >"$fake/bin/qs" <<EOF
#!/bin/sh
echo "\$@" >>"$fake/qs.args"
EOF
chmod +x "$fake"/bin/*
export PATH="$fake/bin:$PATH" XDG_RUNTIME_DIR="$fake/run"

# The lock daemon's side: answer the trigger file with the locked flag.
( for _ in $(seq 100); do
    [ -s "$fake/run/pillbase-lock-trigger" ] && { echo 1 >"$fake/run/pillbase-locked"; exit; }
    sleep 0.1
done ) &

SECONDS=0
"$here/lock.sh"
[ "$SECONDS" -lt 10 ]
[ -s "$fake/run/pillbase-locked" ]
[ -s "$fake/run/pillbase-lock-DP-1.png" ]
[ ! -e "$fake/run/pillbase-lock-DP-2.png" ]
[ ! -e "$fake/qs.args" ]

echo ok
