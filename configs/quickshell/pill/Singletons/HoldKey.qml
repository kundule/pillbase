pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "../lib/binds.js" as Binds
import "../lib/keychord.js" as Chord

/** The key held to bring the pill up: the `reveal` line in binds.lua, so a change on the Keybinds page counts too. */
Singleton {
    id: root

    /** As stored, "Control_L"; empty when binds.lua has no such line. */
    property string combo: ""
    readonly property string label: combo.length > 0 ? Chord.pretty(combo) : "a key"
    /** The modifiers down while it is held. */
    readonly property string mods: Chord.heldMods(combo)

    signal saved()
    signal failed()

    function read() {
        const now = Binds.holdLines(file.text(), "reveal");
        root.combo = now.length > 0 ? now[0].combo : "";
    }

    /** What else runs on this combo, or null. */
    function taken(combo) {
        const c = combo.toLowerCase();
        return Binds.parse(file.text()).find(b => b.combo.toLowerCase() === c && b.action.indexOf('"quickshell:reveal"') < 0) || null;
    }

    function set(combo) {
        if (combo !== root.combo)
            writer.setText(Binds.setHold(file.text(), "reveal", combo, "Show a hidden pill (hold)"));
    }

    /** Read at once: the first use would otherwise find it empty. */
    Component.onCompleted: read()

    FileView {
        id: file
        path: Quickshell.env("HOME") + "/.config/hypr/modules/binds.lua"
        blockLoading: true
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.read()
    }

    FileView {
        id: writer
        path: file.path
        atomicWrites: true
        printErrors: false
        onSaved: {
            HyprReload.request();
            file.reload();
            root.read();
            root.saved();
        }
        onSaveFailed: root.failed()
    }
}
