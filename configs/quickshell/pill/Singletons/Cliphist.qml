pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

/**
 * In-memory cliphist history snapshot, refreshed only at startup and when the clipboard surface opens, so a copy with the surface closed costs nothing.
 */
Singleton {
    id: root

    property var entries: []

    /** Kept by clip-pins.py, newest first; `twins` are the history ids that hold the same as a pin. */
    property var pins: []
    property var twins: []
    /** What the panel lists: pins first, then the rest of the history. */
    readonly property var items: pins.concat(entries.filter(e => twins.indexOf(e.id) === -1))
    readonly property int count: items.length
    /** An entry is being dragged into an app; the pill does not take it for a file to install. */
    property bool dragging: false
    /** An entry was pinned or unpinned and now has this id. */
    signal moved(string id)

    property bool pending: false

    /**
     * False until one `cliphist list` succeeded, to tell an empty history from a failed early-boot read that hit the store write lock.
     */
    property bool loaded: false

    readonly property string thumbDir: (Quickshell.env("XDG_CACHE_HOME") || (Quickshell.env("HOME") + "/.cache")) + "/cliphist-thumbs/"
    readonly property string thumbScript: Quickshell.env("HOME") + "/.config/hypr/scripts/cliphist-thumbs.sh"

    function refresh() {
        if (thumbProc.running || listProc.running || delProc.running || delQueue.length) {
            pending = true;
            return;
        }
        thumbProc.running = true;
    }

    /** Words read out of the images by shot-index.py: by history id, and screenshots that are not in the history. */
    property var imageText: ({})
    property var shots: []
    /** The same for pinned images, by file name. */
    property var pinText: ({})

    function wordsIn(entry) {
        return (entry.path ? entry.text : entry.pin ? pinText[entry.pin] : imageText[entry.id]) || "";
    }

    readonly property string pinDir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/pillbase/clip-pins/"
    property var pinQueue: []

    function togglePin(entry) {
        if (entry.path)
            return;
        runPins(entry.pin ? ["unpin", entry.pin] : ["pin", entry.id]);
    }

    function runPins(args) {
        pinQueue.push(args);
        pumpPins();
    }

    function pumpPins() {
        if (pinProc.running || !pinQueue.length)
            return;
        pinProc.command = ["python3", Quickshell.env("HOME") + "/.config/hypr/scripts/clip-pins.py"].concat(pinQueue.shift());
        pinProc.running = true;
    }

    Process {
        id: pinProc
        stdout: StdioCollector { id: pinState }
        onExited: (exitCode) => {
            if (exitCode === 0)
                root.applyPins(pinState.text);
            else
                console.warn("clip-pins.py failed with exit code " + exitCode);
            root.pumpPins();
        }
    }

    function applyPins(text) {
        let d;
        try {
            d = JSON.parse(text);
        } catch (e) {
            console.warn("clip-pins.py said something unreadable");
            return;
        }
        if (d.twins)
            twins = d.twins;
        pins = d.pins.map(p => ({ id: "pin:" + p.name, pin: p.name, file: pinDir + p.name, preview: p.preview, isImage: p.isImage,
            label: p.label, sizeLabel: p.sizeLabel, thumb: p.isImage ? pinDir + p.name : "" }));
        if (d.moved.length) {
            moved(/^\d+$/.test(d.moved) ? d.moved : "pin:" + d.moved);
            refresh();
        }
    }

    Process {
        id: indexProc
        command: ["python3", Quickshell.env("HOME") + "/.config/hypr/scripts/shot-index.py"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(this.text);
                    root.imageText = d.clip;
                    root.pinText = d.pins;
                    root.shots = d.shots.map(f => ({ id: "", path: f.path, preview: "", isImage: true, label: f.name,
                        text: f.text, sizeLabel: "saved", thumb: f.path }));
                } catch (e) {}
            }
        }
    }

    function copy(entry) {
        if (entry.path) {
            Quickshell.execDetached(["sh", "-c", 'wl-copy --type "$(file -b --mime-type -- "$1")" < "$1"', "_", entry.path]);
            return;
        }
        if (entry.file) {
            Quickshell.execDetached(["sh", "-c", 'wl-copy < "$1"', "_", entry.file]);
            return;
        }
        if (!/^\d+$/.test(String(entry.id)))
            return;
        Quickshell.execDetached(["sh", "-c", "printf '%s' \"$1\" | cliphist decode | wl-copy", "_", String(entry.id)]);
    }

    function wipe() {
        entries = [];
        lastList = "";
        wipeProc.running = true;
    }

    /**
     * Deletes run through a tracked queue that holds refreshes back, since a delete racing an in-flight `cliphist list` resurrected the entry.
     */
    property var delQueue: []

    function remove(entry) {
        var id = String(entry.id);
        if (!/^\d+$/.test(id))
            return;
        var kept = [];
        for (var i = 0; i < entries.length; i++)
            if (entries[i].id !== id)
                kept.push(entries[i]);
        entries = kept;
        lastList = "";
        delQueue.push(id);
        pumpDeletes();
    }

    function pumpDeletes() {
        if (delProc.running || !delQueue.length)
            return;
        var id = delQueue.shift();
        delProc.command = ["sh", "-c", "printf '%s' \"$1\" | cliphist delete", "_", id];
        delProc.running = true;
    }

    Process {
        id: delProc
        onExited: {
            if (root.delQueue.length)
                root.pumpDeletes();
            else
                root.refresh();
        }
    }

    Process {
        id: wipeProc
        command: ["cliphist", "wipe"]
        onExited: root.refresh()
    }

    Process {
        id: thumbProc
        command: ["sh", root.thumbScript]
        onExited: listProc.running = true
    }

    /**
     * A failed read (boot-time store lock) keeps the last good snapshot and gets one quiet retry instead of a loop.
     */
    property bool retried: false
    property string lastList: ""

    Timer {
        id: listRetry
        interval: 2000
        onTriggered: root.refresh()
    }

    function applyList(text) {
        var lines = text.split("\n");
        var out = [];
        var metaRe = /^\[\[ binary data (.*) \]\]$/;
        var imgRe = /\b(png|jpg|jpeg|gif|bmp|webp)\b/;
        var splitRe = /^(\S+ \S+) (\w+) (\d+)x(\d+)$/;
        for (var i = 0; i < lines.length; i++) {
            var line = lines[i];
            var tab = line.indexOf("\t");
            if (tab < 1)
                continue;
            var id = line.substring(0, tab);
            if (!/^\d+$/.test(id))
                continue;
            var preview = line.substring(tab + 1);
            var m = metaRe.exec(preview);
            var isImage = m !== null && imgRe.test(m[1]);
            var label = "";
            var sizeLabel = "";
            if (isImage) {
                var p = splitRe.exec(m[1]);
                label = p ? p[2] + " " + p[3] + "×" + p[4] : m[1];
                sizeLabel = p ? p[1] : "";
            }
            out.push({
                id: id,
                preview: preview,
                isImage: isImage,
                label: label,
                sizeLabel: sizeLabel,
                thumb: isImage ? root.thumbDir + id + ".png" : ""
            });
        }
        root.entries = out;
        root.loaded = true;
    }

    Process {
        id: listProc
        /** The default of 100 characters is also all a search would see. */
        command: ["cliphist", "-preview-width", "5000", "list"]
        stdout: StdioCollector { id: collected }
        onExited: (exitCode) => {
            if (exitCode !== 0) {
                root.pending = false;
                if (!root.retried) {
                    console.warn("cliphist list failed with exit code " + exitCode + ", retrying once");
                    root.retried = true;
                    listRetry.restart();
                }
                return;
            }
            root.retried = false;
            indexProc.running = true;
            root.runPins(["list"]);
            if (!root.loaded || collected.text !== root.lastList) {
                root.lastList = collected.text;
                root.applyList(collected.text);
            }
            if (root.pending) {
                root.pending = false;
                Qt.callLater(root.refresh);
            }
        }
    }

    Component.onCompleted: refresh()
}
