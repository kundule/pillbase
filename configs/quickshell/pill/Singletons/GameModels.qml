pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

/**
 * Hands the graphics memory to a game: when a game window opens, the models Ollama holds and dictation's Whisper are
 * unloaded. Both load again by themselves the next time they are used, so there is nothing to put back afterwards.
 * Games are told by window class, as in window_rules.lua: Proton's steam_app_<id>, and gamescope.
 */
Singleton {
    id: root

    /** Reading this from the shell creates the singleton, which is lazy otherwise. */
    readonly property bool watching: true
    readonly property var gameClass: /^(steam_app_\d+|gamescope)$/

    /** The same test for a window as `hyprctl clients` describes it; native games may say so with their content type. */
    function isGame(win) {
        return gameClass.test(win.class || "") || win.contentType === "game";
    }

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            // openwindow: address,workspace,class,title
            if (event.name === "openwindow" && root.gameClass.test(event.data.split(",")[2] || ""))
                root.free();
        }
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
