#!/usr/bin/env bash
#
# Self-check for the lock's Caps Lock hint: the real Content.qml offscreen, with a fake hyprctl
# whose answer is a file. The hint must be right when the lock appears, follow the key (also while
# a password is being checked) and never show when Caps does something else or Hyprland gives no answer.
# Nothing here touches the real session, its lock or its keyboard.

set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
command -v quickshell >/dev/null || { echo "skipped, no quickshell"; exit 0; }
[ -d /usr/lib/qt6/qml/QtTest ] || [ -d /usr/lib64/qt6/qml/QtTest ] || { echo "skipped, no QtTest"; exit 0; }
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/run" "$t/home" "$t/lock"
chmod 700 "$t/run"
cp -r "$here/../../quickshell/lock/." "$t/lock/"

# <keyboard typed on last> <another one>
says() { printf '{"keyboards":[{"main":false,"capsLock":%s},{"main":true,"capsLock":%s}]}' "$2" "$1"; }
says true false >"$t/on"
says false true >"$t/off"
echo "no answer" >"$t/broken"
cp "$t/on" "$t/devices"
cat >"$t/bin/hyprctl" <<EOF
#!/bin/sh
[ "\$*" = "devices -j" ] && cat "$t/devices"
EOF
printf '#!/bin/sh\nexit 1\n' >"$t/bin/cava"
chmod +x "$t"/bin/*

cat >"$t/lock/shell.qml" <<'EOF'
import QtQuick
import QtTest
import Quickshell
import Quickshell.Io
import "Singletons"

ShellRoot {
    id: root
    property int n: -1
    // what Hyprland says from now on, the key pressed, whether a password is being checked, the hint wanted
    readonly property var steps: [
        ["on", 0, false, true],
        ["off", Qt.Key_CapsLock, false, false],
        ["on", Qt.Key_CapsLock, true, true],
        ["off", Qt.Key_CapsLock, true, false],
        ["off", Qt.Key_CapsLock, false, false],
        ["on", Qt.Key_A, false, true],
        ["broken", Qt.Key_CapsLock, false, false]
    ]
    function shown(item: Item): bool {
        return item.visible && (item.text === "Caps Lock is on" || Array.from(item.children).some(shown));
    }
    function next(): void {
        if (n >= 0)
            console.log("RESULT " + n + " " + (shown(content) === steps[n][3] ? "ok" : "wrong") + " typed=" + Pw.text.length);
        if (++n >= steps.length)
            return Qt.exit(0);
        const [says, key, checking] = steps[n];
        auth.authenticating = checking;
        if (key)
            keys.keyPress(key, Qt.NoModifier, -1);
        // Hyprland is only done with a key after it was passed on
        copy.command = ["cp", Quickshell.env("T") + "/" + says, Quickshell.env("T") + "/devices"];
        copy.running = true;
        if (key)
            keys.keyRelease(key, Qt.NoModifier, -1);
    }
    TestEvent { id: keys }
    Process { id: copy }
    Timer { interval: 700; running: true; repeat: true; onTriggered: root.next() }
    QtObject {
        id: auth
        property bool authenticating: false
        property string lastError: ""
        signal failed
        signal succeeded
    }
    FloatingWindow {
        implicitWidth: 1280
        implicitHeight: 720
        Content { id: content; anchors.fill: parent; auth: auth }
    }
}
EOF

env -u WAYLAND_DISPLAY -u DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE \
    T="$t" PATH="$t/bin:$PATH" HOME="$t/home" XDG_RUNTIME_DIR="$t/run" XDG_CONFIG_HOME="$t/home/.config" \
    XDG_STATE_HOME="$t/home/.local/state" XDG_CACHE_HOME="$t/home/.cache" XDG_DATA_HOME="$t/home/.local/share" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$t/no-bus" QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software \
    timeout 20 quickshell -p "$t/lock" --no-color >"$t/log" 2>&1 || true

got="$(grep -o 'RESULT.*' "$t/log" || true)"
want="RESULT 0 ok typed=0
RESULT 1 ok typed=0
RESULT 2 ok typed=0
RESULT 3 ok typed=0
RESULT 4 ok typed=0
RESULT 5 ok typed=1
RESULT 6 ok typed=1"
[ "$got" = "$want" ] || { echo "FAIL, got:" >&2; echo "$got" >&2; tail -n 20 "$t/log" >&2; exit 1; }
echo ok
