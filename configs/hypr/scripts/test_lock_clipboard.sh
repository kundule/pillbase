#!/usr/bin/env bash
#
# Self-check that the lock's password field and the clipboard never meet: the real Content.qml offscreen, with a
# clipboard of its own. No key pastes into the field, copies out of it or brings a deleted password back, a double
# click selects nothing, and plain typing and editing still work. A middle click can't be tried here: offscreen has no
# primary selection. Nothing here touches the real session, its lock or its clipboard.

set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
command -v quickshell >/dev/null || { echo "skipped, no quickshell"; exit 0; }
[ -d /usr/lib/qt6/qml/QtTest ] || [ -d /usr/lib64/qt6/qml/QtTest ] || { echo "skipped, no QtTest"; exit 0; }
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/run" "$t/home" "$t/lock"
chmod 700 "$t/run"
cp -r "$here/../../quickshell/lock/." "$t/lock/"
printf '#!/bin/sh\nexit 1\n' | tee "$t/bin/hyprctl" >"$t/bin/cava"
chmod +x "$t"/bin/*

cat >"$t/lock/shell.qml" <<'EOF'
import QtQuick
import QtTest
import Quickshell
import "Singletons"

ShellRoot {
    id: root
    property var field: null
    readonly property int ctrl: Qt.ControlModifier
    readonly property int shift: Qt.ShiftModifier

    function find(item: Item): Item {
        if (item.echoMode !== undefined)
            return item;
        for (const kid of item.children) {
            const hit = find(kid);
            if (hit)
                return hit;
        }
        return null;
    }
    function check(ok: bool, what: string): void {
        console.log("RESULT " + (ok ? "ok" : "WRONG") + " " + what + (content.reveal ? ", shown" : ""));
    }
    function press(key: int, mods: int): void {
        events.keyPress(key, mods, -1);
        events.keyRelease(key, mods, -1);
    }
    function type(text: string): void {
        for (const c of text)
            events.keyClickChar(c, Qt.NoModifier, -1);
    }
    function start(text: string): void {
        field.text = "";
        type(text);
    }
    function clipboard(text: string): void {
        other.text = text;
        other.selectAll();
        other.copy();
    }
    function copied(): string {
        other.text = "";
        other.paste();
        return other.text;
    }

    function run(): void {
        const into = [["Ctrl+V", Qt.Key_V, ctrl], ["Ctrl+Shift+V", Qt.Key_V, ctrl | shift], ["Shift+Insert", Qt.Key_Insert, shift],
            ["Ctrl+Shift+Insert", Qt.Key_Insert, ctrl | shift], ["Paste", Qt.Key_Paste, 0]];
        for (const [name, key, mods] of into) {
            clipboard("CLIP");
            start("ab");
            press(key, mods);
            check(field.text === "ab", name + " pastes nothing");
        }
        const out = [["Ctrl+C", Qt.Key_C, ctrl], ["Ctrl+Insert", Qt.Key_Insert, ctrl], ["Copy", Qt.Key_Copy, 0], ["Ctrl+X", Qt.Key_X, ctrl],
            ["Shift+Delete", Qt.Key_Delete, shift], ["Cut", Qt.Key_Cut, 0], ["Ctrl+U", Qt.Key_U, ctrl], ["Ctrl+K", Qt.Key_K, ctrl]];
        for (const [name, key, mods] of out) {
            clipboard("CLIP");
            start("secret");
            field.selectAll();
            press(key, mods);
            check(copied() === "CLIP", name + " copies nothing");
        }
        for (const [name, key, mods] of [["Ctrl+Z", Qt.Key_Z, ctrl], ["Undo", Qt.Key_Undo, 0], ["Ctrl+Shift+Z", Qt.Key_Z, ctrl | shift]]) {
            start("ab");
            press(Qt.Key_Backspace, 0);
            press(Qt.Key_Backspace, 0);
            press(key, mods);
            check(field.text === "", name + " brings nothing back");
        }
        start("secret");
        press(Qt.Key_A, ctrl);
        check(field.selectedText === "", "Ctrl+A selects nothing");

        outside.forceActiveFocus();
        events.mouseClick(field, field.width / 2, field.height / 2, Qt.LeftButton, Qt.NoModifier, -1);
        check(field.activeFocus, "a click focuses the field");
        start("abc");
        press(Qt.Key_Left, 0);
        press(Qt.Key_Backspace, 0);
        type("X");
        press(Qt.Key_Home, 0);
        type("Y");
        press(Qt.Key_End, 0);
        type("Z");
        check(field.text === "YaXcZ", "typing and editing");
        press(Qt.Key_Backspace, ctrl);
        check(field.text === "", "Ctrl+Backspace");
        // AltGr as some layouts send it
        events.keyClickChar("@", ctrl | Qt.AltModifier, -1);
        check(field.text === "@", "AltGr");
        start("abc");
        press(Qt.Key_U, ctrl);
        check(field.text === "", "Ctrl+U empties the field");
        start("secret");
        events.mouseDoubleClickSequence(field, field.width / 2, field.height / 2, Qt.LeftButton, Qt.NoModifier, -1);
        check(field.selectedText === "", "a double click selects nothing");
    }

    TestEvent { id: events }
    Timer {
        interval: 500
        running: true
        onTriggered: {
            root.field = root.find(content);
            root.run();
            content.reveal = true;
            root.run();
            console.log("RESULT done");
            Qt.exit(0);
        }
    }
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
        TextInput { id: other }
        Item { id: outside }
        Content { id: content; anchors.fill: parent; auth: auth }
    }
}
EOF

env -u WAYLAND_DISPLAY -u DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE \
    PATH="$t/bin:$PATH" HOME="$t/home" XDG_RUNTIME_DIR="$t/run" XDG_CONFIG_HOME="$t/home/.config" \
    XDG_STATE_HOME="$t/home/.local/state" XDG_CACHE_HOME="$t/home/.cache" XDG_DATA_HOME="$t/home/.local/share" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$t/no-bus" QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software \
    timeout 20 quickshell -p "$t/lock" --no-color >"$t/log" 2>&1 || true

if ! grep -q "RESULT done" "$t/log" || grep -q "RESULT WRONG" "$t/log"; then
    echo "FAIL" >&2
    grep "RESULT WRONG" "$t/log" >&2 || tail -n 20 "$t/log" >&2
    exit 1
fi
echo ok
