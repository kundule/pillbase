pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "../lib/games.js" as Games

/**
 * Hands the graphics memory to a game: when a game window opens, the models Ollama holds and dictation's Whisper are
 * unloaded. Both load again by themselves the next time they are used, so there is nothing to put back afterwards.
 * Games are told as in window_rules.lua: by class (Proton's steam_app_<id>, and gamescope) or by content type.
 */
Singleton {
    id: root

    /** Reading this from the shell creates the singleton, which is lazy otherwise. */
    readonly property bool watching: true
    /** Addresses of the games that already had the memory freed for them. */
    property var handled: ({})

    function isGame(win) {
        return Games.isGame(win);
    }

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event.name !== "openwindow")
                return;
            if (Games.opened(root.handled, event.data))
                root.free();
            lateLook.restart();
        }
        function onActiveToplevelChanged() {
            lateLook.restart();
        }
    }

    /** The content type is only in the window list, so each window is looked at whenever a list brings news of it. */
    Instantiator {
        model: Hyprland.toplevels
        delegate: Connections {
            required property var modelData
            target: modelData
            function look() {
                if (Games.isNew(root.handled, modelData.address, modelData.lastIpcObject))
                    root.free();
            }
            function onLastIpcObjectChanged() {
                look();
            }
            Component.onCompleted: look()
        }
    }

    /**
     * shell.qml reads the list when a window opens or goes fullscreen. A game may set its content type after that, which
     * Hyprland doesn't tell, so the list is read once more when the focus has settled.
     */
    Timer {
        id: lateLook
        interval: 2000
        onTriggered: Hyprland.refreshToplevels()
    }

    function free() {
        Dictate.unloadModel();
        ollama.running = true;
    }

    /** keep_alive 0 unloads a model as soon as it has finished the answer it is on. Quiet when Ollama isn't running. */
    Process {
        id: ollama
        command: ["python3", "-c", `
import json, urllib.request
base = "http://127.0.0.1:11434/api/"
try:
    models = json.load(urllib.request.urlopen(base + "ps", timeout=3))["models"] or []
    for m in models:
        body = json.dumps({"model": m["name"], "keep_alive": 0}).encode()
        urllib.request.urlopen(urllib.request.Request(base + "generate", body, {"Content-Type": "application/json"}), timeout=60).read()
except (OSError, ValueError, KeyError):
    pass
`]
    }
}
