import QtQuick
import Quickshell
import Quickshell.Io
import "Singletons"

/**
 * Carries a clipboard entry out of the panel into another app: text as text, an image as a file and as a picture. It is read
 * once the pointer starts to move, so a plain click costs nothing.
 */
Item {
    id: root

    /** The drag is on its way: the panel should get out of the way. */
    signal started()

    property bool held: false
    /** The press has turned into a drag, so its release is not a click. */
    property bool pulled: false
    property point from
    property var entry: null
    property Item row: null
    property bool loaded: false
    property var grab: null
    property var mime: ({})
    readonly property bool busy: source.Drag.active

    function press(entry, row, x, y) {
        held = true;
        pulled = false;
        from = Qt.point(x, y);
        root.entry = entry;
        root.row = row;
    }

    function move(x, y) {
        if (!held || source.Drag.active)
            return;
        const far = Math.hypot(x - from.x, y - from.y);
        if (!pulled && far >= Application.styleHints.startDragDistance) {
            pulled = true;
            load();
        }
    }

    function release() {
        held = false;
    }

    function load() {
        const e = entry;
        loaded = false;
        grab = null;
        mime = {};
        if (!e || Cliphist.dragging || text.running || fetch.running || (!e.isImage && !e.pin && (!/^\d+$/.test(String(e.id)) || e.preview.startsWith("[[ binary data "))))
            return;
        row.grabToImage(result => {
            grab = result;
            begin();
        });
        if (e.isImage) {
            fetch.command = ["python3", Quickshell.env("HOME") + "/.config/hypr/scripts/clip-drag.py", e.path || e.file || String(e.id)];
            fetch.running = true;
        } else {
            text.command = e.file ? ["cat", "--", e.file] : ["sh", "-c", 'printf %s "$1" | cliphist decode', "_", String(e.id)];
            text.running = true;
        }
    }

    Process {
        id: text
        stdout: StdioCollector { id: words }
        onExited: (exitCode) => {
            if (exitCode !== 0 || !words.text.length)
                return;
            root.mime = { "text/plain;charset=utf-8": words.text, "text/plain": words.text };
            root.loaded = true;
            root.begin();
        }
    }

    Process {
        id: fetch
        stdout: SplitParser {
            onRead: (line) => {
                let d;
                try {
                    d = JSON.parse(line);
                } catch (e) {
                    return;
                }
                const m = { "text/uri-list": ["file://" + d.path.split("/").map(encodeURIComponent).join("/")] };
                picture.path = d.path;
                m[d.mime] = picture.data();
                picture.path = "";
                root.mime = m;
                root.loaded = true;
                root.begin();
            }
        }
    }

    FileView {
        id: picture
        blockLoading: true
        printErrors: false
    }

    /** Both the data and the picture under the pointer are there, and the button is still down. */
    function begin() {
        if (!held || !loaded || !grab || source.Drag.active)
            return;
        Cliphist.dragging = true;
        source.Drag.imageSource = grab.url;
        source.Drag.mimeData = mime;
        // Only asks for it: the drag starts from the event loop and `dragFinished` ends it, so nothing may be cleared before that.
        source.Drag.active = true;
    }

    function finish() {
        held = false;
        Cliphist.dragging = false;
        source.Drag.mimeData = {};
        source.Drag.imageSource = "";
        mime = {};
        grab = null;
    }

    Item {
        id: source
        Drag.dragType: Drag.Automatic
        Drag.supportedActions: Qt.CopyAction
        Drag.proposedAction: Qt.CopyAction
        Drag.onDragStarted: Qt.callLater(root.started)
        Drag.onDragFinished: root.finish()
        Drag.hotSpot: Qt.point(24, 14)
    }
}
