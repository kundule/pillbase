pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Whether Caps Lock is on, asked of Hyprland when the lock appears and after keys. Read, never counted: Caps may be
 * remapped, or switched on before the lock. No clear answer means off, and nothing waits for one.
 */
Singleton {
    id: root

    property bool on: false
    property bool again: false

    function read(): void {
        if (devices.running)
            root.again = true;
        else
            devices.running = true;
    }

    /** Any key can come from another keyboard, with a Caps Lock of its own, so the others get a read too, once typing pauses. */
    function keyed(key: int): void {
        if (key === Qt.Key_CapsLock)
            soon.restart();
        else
            later.restart();
    }
    /** Hyprland passes a key on before it updates its own Caps Lock state, and a read made at once would get the old one. */
    Timer {
        id: soon
        interval: 40
        onTriggered: root.read()
    }
    Timer {
        id: later
        interval: 300
        onTriggered: root.read()
    }

    /** The main keyboard is the one typed on last, and its Caps Lock is what the password field gets. */
    function parse(text: string): bool {
        try {
            const boards = JSON.parse(text).keyboards;
            const main = boards.filter(k => k.main);
            return (main.length > 0 ? main : boards).some(k => k.capsLock === true);
        } catch (e) {
            return false;
        }
    }

    /** Not over Quickshell's own Socket: Hyprland hangs up after every answer, and each time that puts a warning in the log. */
    Process {
        id: devices
        command: ["timeout", "3", "hyprctl", "devices", "-j"]
        stdout: StdioCollector {
            onStreamFinished: root.on = root.parse(this.text)
        }
        onRunningChanged: if (!running && root.again) {
            root.again = false;
            soon.restart();
        }
    }
}
