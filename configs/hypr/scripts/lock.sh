#!/bin/sh
umask 077
dir="${XDG_RUNTIME_DIR:-/tmp}"

# Grab every monitor first so the desktop is captured while it is still live and
# on screen, then lock. The lock surface reveals onto these grabs, so they must
# exist before it mounts; showing the live desktop during the grab reads as the
# desktop simply blurring into the lock, with no flash.
# Not when it is locked already: the picture would be of the lock itself, with the password in it if the eye is on.
for out in $([ -s "$dir/pillbase-locked" ] || hyprctl monitors -j | jq -r '.[].name'); do
    [ -n "$out" ] || continue
    rm -f "$dir/pillbase-lock-$out.png"
    # A screen that is already off may never answer; a missing or half-written grab only costs the reveal, never the lock.
    { timeout -k 1 3 grim -o "$out" "$dir/pillbase-lock-$out.png" 2>/dev/null || rm -f "$dir/pillbase-lock-$out.png"; } &
done
wait

# Poke the lock daemon through its file watch instead of spawning a whole qs client,
# which shaves the Qt client startup off the lock delay.
date +%s%N > "$dir/pillbase-lock-trigger"

# The lock writes the time to its heartbeat every 2 s. The watchdog needs 6 to 9 s to be sure of a hang, and a suspend
# doesn't wait that long, so with a request open one missed beat is enough: end it, and wake the watchdog to start another.
unhang() {
    beat=""
    read -r beat 2>/dev/null <"$dir/pillbase-lock-alive"
    case "$beat" in ""|*[!0-9]*) return ;; esac
    [ $(($(date +%s%3N) - beat)) -ge 3000 ] || return
    [ "$(timeout 1 hyprctl locked)" != true ] || return
    for pid in $(pgrep -u "$(id -u)" -f "qs -c lock$"); do
        dog=$(ps -o ppid= -p "$pid" | tr -d ' ')
        tr '\0' ' ' <"/proc/$dog/cmdline" 2>/dev/null | grep -q "watchdog.sh lock" || continue
        # the pause lets the watchdog collect the dead process, or it would still count as running
        kill -9 "$pid" && sleep 0.1 && pkill -P "$dog" -x sleep
        kicked=1
    done
}
kicked=""

# Confirm the lock; a down or still-starting daemon (deaf for 800 ms) gets started and asked over IPC.
locked() {
    i=0
    while [ "$i" -lt "$1" ]; do
        [ -s "$dir/pillbase-locked" ] && return 0
        # a healthy lock is there by now
        [ "$i" -lt 10 ] || [ -n "$kicked" ] || unhang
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
