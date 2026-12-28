pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

/**
 * State files that can't be read, after a slip while editing or a crash: kept as <name>.broken before anything is written over
 * them, and said once the pill is there to show it.
 */
Singleton {
    id: root

    property var notes: []

    /** `file` is the FileView that has just read it, `what` the thing it holds, for the message. */
    function keep(file, what) {
        const bytes = file.data();
        const name = String(file.path).replace(/^.*\//, "") + ".broken";
        let kept = false;
        if (bytes && bytes.byteLength > 0) {
            const copy = copier.createObject(root, { path: String(file.path) + ".broken" });
            copy.setData(bytes);
            kept = !copy.lost;
            copy.destroy();
        }
        notes = notes.concat([[what + " could not be read", "The file was " + (bytes && bytes.byteLength > 0 ? "damaged" : "empty")
            + ", so the pill starts without it." + (kept ? " It is kept as " + name + " in ~/.local/state/pillbase." : "")]]);
    }

    Component {
        id: copier
        FileView {
            property bool lost: false
            preload: false
            blockWrites: true
            printErrors: false
            onSaveFailed: lost = true
        }
    }

    /** Long enough for the pill to take notifications. */
    Timer {
        interval: 4000
        running: root.notes.length > 0
        onTriggered: {
            for (const n of root.notes)
                Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "notify-send", "-u", "critical", "-a", "Pillbase", "-i", "dialog-warning", "--", n[0], n[1]]);
            root.notes = [];
        }
    }
}
