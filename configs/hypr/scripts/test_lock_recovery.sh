#!/usr/bin/env bash
#
# Self-check for the lock's crash recovery: runs the real lock shell offscreen with
# a stand-in for the compositor's lock (a file) and a fake hyprctl that reads it.
# A lock killed while locked must lock again, covered from the first frame; a flag
# left over from an earlier login must not lock; a lock that keeps dying must stop.
# Nothing here reaches the real session, its lock or the session bus.

set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
command -v quickshell >/dev/null || { echo "skipped, no quickshell"; exit 0; }
t="$(mktemp -d)"
pid=""
trap '[ -z "$pid" ] || kill -9 "$pid" 2>/dev/null || true; rm -rf "$t"' EXIT

mkdir -p "$t/bin" "$t/run" "$t/home" "$t/lock"
chmod 700 "$t/run"
cp -r "$here/../../quickshell/lock/." "$t/lock/"
sed -i '/^import Quickshell.Wayland$/d' "$t/lock/shell.qml"

cat >"$t/lock/WlSessionLock.qml" <<'EOF'
import QtQuick
import Quickshell
import Quickshell.Io

/** Stand-in: the file `compositor` is what the compositor would hold, and it outlives this process. */
QtObject {
    id: lock
    default property Component surface
    property bool locked: false
    property bool secure: false
    signal secureStateChanged()
    property Item shown: null
    property FileView held: FileView {
        path: Quickshell.env("FAKE_COMPOSITOR")
        blockWrites: true
        printErrors: false
    }
    property Timer settle: Timer {
        interval: 50
        onTriggered: {
            lock.held.setText("true");
            console.log("LOCKED mask=" + lock.shown.data[0].maskP);
            lock.secure = true;
            lock.secureStateChanged();
        }
    }
    onLockedChanged: {
        if (locked) {
            shown = surface.createObject(null);
            settle.restart();
        } else {
            shown.destroy();
            held.setText("false");
            secure = false;
            secureStateChanged();
        }
    }
}
EOF
cat >"$t/lock/WlSessionLockSurface.qml" <<'EOF'
import QtQuick

Item {
    property color color
    property var screen: null
}
EOF
cat >"$t/bin/hyprctl" <<EOF
#!/bin/sh
[ "\$1" = locked ] || exit 0
[ -e "$t/deaf" ] && { rm "$t/deaf"; exit 1; }
cat "$t/compositor"
exit 0
EOF
printf '#!/bin/sh\nexit 1\n' >"$t/bin/cava"
chmod +x "$t/bin/hyprctl" "$t/bin/cava"

start() {
    env -u WAYLAND_DISPLAY -u DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE \
        PATH="$t/bin:$PATH" HOME="$t/home" XDG_RUNTIME_DIR="$t/run" XDG_CONFIG_HOME="$t/home/.config" \
        XDG_STATE_HOME="$t/home/.local/state" XDG_CACHE_HOME="$t/home/.cache" XDG_DATA_HOME="$t/home/.local/share" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=$t/no-bus" QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software \
        FAKE_COMPOSITOR="$t/compositor" quickshell -p "$t/lock" --no-color >"$t/log" 2>&1 &
    pid=$!
}
crash() {
    kill -9 "$pid"
    wait "$pid" 2>/dev/null || true
    pid=""
}
flag() { cat "$t/run/pillbase-locked" 2>/dev/null || true; }
# until_true <what> <command...>: 6 s for a state to arrive
until_true() {
    local what="$1" i
    shift
    for ((i = 0; i < 60; i++)); do "$@" && return 0; sleep 0.1; done
    echo "FAIL $what (flag '$(flag)', compositor '$(cat "$t/compositor")')" >&2
    grep -v '^ *$' "$t/log" | tail -n 20 >&2
    exit 1
}
up() { [ -s "$t/run/pillbase-lock-alive" ]; }
locked() { grep -q "LOCKED" "$t/log"; }
flag_is() { [ "$(flag)" = "$1" ]; }
never_locks() {
    sleep 2
    ! locked || { echo "FAIL $1 locked the session" >&2; exit 1; }
}

# first start: nothing left over, nothing locks
echo false >"$t/compositor"
start
until_true "the shell starts" up
never_locks "a first start"
crash

# a flag from an earlier login or before a reboot: Hyprland says unlocked, so it is only cleared
printf 1 >"$t/run/pillbase-locked"
start
until_true "a stale flag is cleared" flag_is ""
never_locks "a stale flag"

# lock.sh locks; that run opens on the pill's shape
sleep 1
date +%s%N >"$t/run/pillbase-lock-trigger"
until_true "lock.sh locks" flag_is 1
grep -q "LOCKED mask=0$" "$t/log"

# crashing (or killed by the watchdog) while locked: locks again by itself, three times, already covered
for n in 2 3 4; do
    crash
    [ "$(cat "$t/compositor")" = true ]
    start
    until_true "crash $((n - 1)) locks again" flag_is "$n"
    until_true "crash $((n - 1)) locks again" locked
    grep -q "LOCKED mask=1$" "$t/log"
done

# a fourth in a row waits for the user instead, and the session stays locked
crash
rm -f "$t/run/pillbase-lock-alive"
start
until_true "the shell starts" up
until_true "it gives up after three" flag_is ""
never_locks "a crash loop"
[ "$(cat "$t/compositor")" = true ]

# the lock died before the compositor's answer reached the flag, and Hyprland is too busy for the first question
crash
rm -f "$t/run/pillbase-locked"
touch "$t/deaf"
start
until_true "an unconfirmed lock is taken over" locked
[ ! -e "$t/deaf" ]
grep -q "LOCKED mask=1$" "$t/log"

# and after a crash loop lock.sh still works
crash
printf 4 >"$t/run/pillbase-locked"
start
until_true "it gives up after three" flag_is ""
sleep 1
date +%s%N >"$t/run/pillbase-lock-trigger"
until_true "lock.sh locks after a crash loop" flag_is 1

echo ok
