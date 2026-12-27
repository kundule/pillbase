#!/usr/bin/env bash
#
# Self-check for lock.sh: fakes hyprctl, grim, qs, pgrep and notify-send on PATH, then
# asserts that a screenshot that never finishes delays the lock but never stops it, that
# a hung lock daemon is asked again once the watchdog has replaced it, that nothing asks
# again after the lock came, and that a lock that never comes is reported.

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

# Asked again while locked: no new picture, which would show the lock with whatever its password field shows.
rm "$fake/run/pillbase-lock-DP-1.png"
"$here/lock.sh"
[ ! -e "$fake/run/pillbase-lock-DP-1.png" ] || { echo "FAIL it takes pictures of the lock itself" >&2; exit 1; }

# From here on the daemon hangs: it is deaf to the trigger, and a call to it never comes back until $fake/up is there.
printf '#!/bin/sh\necho picture >"$3"\n' >"$fake/bin/grim"
cat >"$fake/bin/qs" <<EOF
#!/bin/sh
[ -e "$fake/up" ] || exec sleep 60
echo 1 >"$fake/run/pillbase-locked"
EOF
# its process is there, so lock.sh has no watchdog to start
printf '#!/bin/sh\nexit 0\n' >"$fake/bin/pgrep"
printf '#!/bin/sh\necho "$*" >>"%s/told"\n' "$fake" >"$fake/bin/notify-send"
chmod +x "$fake"/bin/*
export HOME="$fake"

# Three requests while it hangs, and the watchdog's fresh one after 9 s. It locks, every request sees that, and none
# locks again when the user unlocks right after.
: >"$fake/run/pillbase-locked"
( sleep 9; touch "$fake/up" ) &
asks=()
for _ in 1 2 3; do "$here/lock.sh" & asks+=($!); done
for _ in $(seq 180); do [ ! -s "$fake/run/pillbase-locked" ] || break; sleep 0.1; done
[ -s "$fake/run/pillbase-locked" ] || { echo "FAIL a hung daemon loses the request" >&2; exit 1; }
sleep 0.5
: >"$fake/run/pillbase-locked"
for ask in "${asks[@]}"; do wait "$ask"; done
sleep 2.5
[ ! -s "$fake/run/pillbase-locked" ] || { echo "FAIL it locked again after an unlock" >&2; exit 1; }
[ ! -e "$fake/told" ]

# It never comes back: two requests both fail in reasonable time, and the user is told once.
rm "$fake/up"
SECONDS=0
asks=()
for _ in 1 2; do "$here/lock.sh" & asks+=($!); done
for ask in "${asks[@]}"; do
    ! wait "$ask" || { echo "FAIL a lock that never came counts as one" >&2; exit 1; }
done
[ "$SECONDS" -ge 15 ] && [ "$SECONDS" -lt 40 ]
sleep 0.5
[ "$(grep -c -- '-u critical' "$fake/told" 2>/dev/null)" = 1 ] || { echo "FAIL the user is not told exactly once" >&2; exit 1; }

# A daemon that missed its heartbeat is ended at once, not when the watchdog notices; one that still beats is left alone.
# The stand-in pgrep names only the stand-in daemon, so this never reaches the real lock.
mkdir "$fake/w"
cat >"$fake/w/watchdog.sh" <<'EOF'
sh -c 'exec sleep 77' &
echo $! >"$1.pid"
wait
EOF
cd "$fake/w"
sh "$fake/w/watchdog.sh" lock &
for _ in $(seq 20); do [ -s "$fake/w/lock.pid" ] && break; sleep 0.1; done
daemon="$(cat "$fake/w/lock.pid")"
printf '#!/bin/sh\necho %s\n' "$daemon" >"$fake/bin/pgrep"
date +%s%3N >"$fake/run/pillbase-lock-alive"
"$here/lock.sh" & ask=$!
sleep 2
kill -0 "$daemon" || { echo "FAIL a healthy daemon was killed" >&2; exit 1; }
for _ in $(seq 40); do kill -0 "$daemon" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$daemon" 2>/dev/null || { echo "FAIL a hung daemon is not ended" >&2; exit 1; }
echo 1 >"$fake/run/pillbase-locked"
wait "$ask"

echo ok
