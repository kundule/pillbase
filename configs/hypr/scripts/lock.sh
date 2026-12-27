#!/bin/sh
umask 077
dir="${XDG_RUNTIME_DIR:-/tmp}"

# Grab every monitor first so the desktop is captured while it is still live and
# on screen, then lock. The lock surface reveals onto these grabs, so they must
# exist before it mounts; showing the live desktop during the grab reads as the
# desktop simply blurring into the lock, with no flash.
for out in $(hyprctl monitors -j | jq -r '.[].name'); do
    [ -n "$out" ] || continue
    rm -f "$dir/pillbase-lock-$out.png"
    # A screen that is already off may never answer; a missing or half-written grab only costs the reveal, never the lock.
    { timeout -k 1 3 grim -o "$out" "$dir/pillbase-lock-$out.png" 2>/dev/null || rm -f "$dir/pillbase-lock-$out.png"; } &
done
wait

# Poke the lock daemon through its file watch instead of spawning a whole qs client,
# which shaves the Qt client startup off the lock delay.
date +%s%N > "$dir/pillbase-lock-trigger"

# Confirm the lock; a down or still-starting daemon (deaf for 800 ms) gets started and asked over IPC.
locked() {
    i=0
    while [ "$i" -lt "$1" ]; do
        [ -s "$dir/pillbase-locked" ] && return 0
        sleep 0.1
        i=$((i + 1))
    done
    return 1
}
locked 20 && exit 0
pgrep -f "qs -c lock$" >/dev/null || setsid -f "$HOME/.config/hypr/scripts/watchdog.sh" lock >/dev/null 2>&1

# A hung daemon never answers, and one the watchdog restarts (after 6 to 9 s) knows nothing of this request, so keep
# asking for 20 s. The flag is watched all the while: once it was locked nothing may ask again, the user may have unlocked.
n=0
while [ "$n" -lt 10 ]; do
    timeout -k 1 2 sh -c 'until qs -c lock ipc call lock lock; do sleep 0.2; done' >/dev/null 2>&1 &
    ask=$!
    if locked 20; then
        kill "$ask" 2>/dev/null
        exit 0
    fi
    n=$((n + 1))
done

# Said once, however many requests fail together.
{
    flock -n 8 || exit
    timeout 5 notify-send -u critical -a Pillbase "The screen is not locked" \
        "The lock screen does not answer. Try again, or log out before you leave the computer."
    sleep 30
} 8>"$dir/pillbase-lock-failed" >/dev/null 2>&1 &
exit 1
