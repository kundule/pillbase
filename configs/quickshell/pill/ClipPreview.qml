import QtQuick
import Quickshell
import Quickshell.Io
import "Singletons"

/**
 * The whole of one clipboard entry beside the list: its text with line breaks, or the image. Loaded only while shown, once the selection rests on it.
 */
Item {
    id: root

    property real s: 1
    property var entry
    property bool on: false

    readonly property string key: on && entry ? String(entry.id || entry.path) : ""
    /** What is on show, which trails `key` until the new entry is read. */
    property string shownKey: ""
    property string body: ""
    property string picture: ""
    property string note: ""

    readonly property int most: 20000
    readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || ""
    readonly property string scratch: runtimeDir + "/pillbase-clip"
    property bool scratchUsed: false

    function page(dir) {
        flick.contentY = Math.max(0, Math.min(Math.max(0, flick.contentHeight - flick.height), flick.contentY + dir * flick.height * 0.8));
    }

    function url(path) {
        return "file://" + path.split("/").map(encodeURIComponent).join("/");
    }

    function show(text, image, about) {
        shownKey = key;
        body = text;
        picture = image;
        note = about;
        flick.contentY = 0;
    }

    onKeyChanged: {
        if (key.length) {
            settle.restart();
            return;
        }
        settle.stop();
        show("", "", "");
        if (scratchUsed && !reader.running)
            clean();
    }

    function clean() {
        scratchUsed = false;
        Quickshell.execDetached(["rm", "-rf", "--", scratch]);
    }

    /** Holding an arrow key passes many rows; only the one it stops at is worth reading. */
    Timer {
        id: settle
        interval: 70
        onTriggered: root.load()
    }

    function load() {
        if (reader.running || !key.length)
            return;
        const e = entry;
        const known = [e.label, e.sizeLabel].filter(t => t && t.length).join("  ·  ");
        if (e.isImage && (e.path || e.file)) {
            show("", url(e.path || e.file), known);
            return;
        }
        const id = String(e.id);
        if (!e.file && (!/^\d+$/.test(id) || (!e.isImage && e.preview.startsWith("[[ binary data ")))) {
            show(e.preview, "", "");
            return;
        }
        reader.key = key;
        reader.image = e.isImage;
        reader.about = known;
        if (e.file) {
            reader.command = ["head", "-c", String(most + 1), "--", e.file];
        } else if (!e.isImage) {
            reader.command = ["sh", "-c", 'printf %s "$1" | cliphist decode | head -c "$2"', "_", id, String(most + 1)];
        } else {
            if (!runtimeDir.length) {
                show("", url(e.thumb), known);
                return;
            }
            scratchUsed = true;
            reader.command = ["sh", "-c", 'umask 077; mkdir -p "$1" && rm -f "$1"/* && printf %s "$2" | cliphist decode > "$1/$2"', "_", scratch, id];
        }
        reader.running = true;
    }

    Process {
        id: reader
        property string key: ""
        property bool image: false
        property string about: ""
        stdout: StdioCollector { id: read }
        onExited: (exitCode) => {
            if (root.key !== key) {
                if (root.key.length)
                    root.load();
                else if (root.scratchUsed)
                    root.clean();
                return;
            }
            if (exitCode !== 0) {
                root.show("", "", "Could not be read");
            } else if (image) {
                root.show("", root.url(root.scratch + "/" + key), about);
            } else {
                const cut = read.data.byteLength > root.most;
                const text = cut ? read.text.replace(/\uFFFD+$/, "") : read.text;
                const lines = text.replace(/\n$/, "").split("\n").length;
                root.show(text, "", cut ? "The first " + root.most.toLocaleString(Qt.locale(), "f", 0) + " characters"
                    : text.length.toLocaleString(Qt.locale(), "f", 0) + (text.length === 1 ? " character" : " characters") + "  ·  " + lines + (lines === 1 ? " line" : " lines"));
            }
        }
    }

    Component.onDestruction: if (scratchUsed) clean()

    Flickable {
        id: flick
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: footer.top
        anchors.bottomMargin: 8 * root.s
        visible: root.body.length > 0
        contentWidth: width
        contentHeight: words.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        Text {
            id: words
            objectName: "clipPreviewText"
            width: flick.width
            text: root.body
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            color: Theme.subtle
            font.family: Theme.font
            font.pixelSize: Theme.fs.body * root.s
            lineHeight: 1.2
        }
    }

    WheelScroller {
        anchors.fill: flick
        s: root.s
        flick: flick
    }

    Image {
        objectName: "clipPreviewImage"
        anchors.fill: flick
        visible: root.picture.length > 0
        source: root.picture
        sourceSize: Qt.size(640 * root.s, 640 * root.s)
        fillMode: status === Image.Ready && implicitWidth <= width && implicitHeight <= height ? Image.Pad : Image.PreserveAspectFit
        asynchronous: true
        cache: false
        smooth: true
        mipmap: true
    }

    Text {
        id: footer
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        text: root.note
        textFormat: Text.PlainText
        elide: Text.ElideMiddle
        color: Theme.textFaint
        font.family: Theme.font
        font.pixelSize: Theme.fs.meta * root.s
        font.features: { "tnum": 1 }
    }
}
