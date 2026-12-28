pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import "Singletons"

/**
 * The launcher's Files tab: files and folders of the home folder by name, the recent ones while nothing is typed.
 * hypr/scripts/file-search.py does the searching and the opening, and runs only while the tab is open. Paths stay percent-encoded
 * in here, since a name can be bytes that no string holds.
 */
Item {
    id: root

    property real s: 1
    property bool on: false
    property string query: ""

    signal finished()

    readonly property string script: Quickshell.env("HOME") + "/.config/hypr/scripts/file-search.py"

    /** The last answer, and what was typed when it was asked for: rows of an older one stay up until the next arrives. */
    property var rows: []
    property int total: 0
    property bool late: false
    property bool more: false
    property bool answered: false
    property string answeredQuery: ""
    property bool failed: false
    readonly property bool current: answered && answeredQuery === query

    property int selectedIndex: 0
    /** Enter came before the answer did: acts on it once it is complete. */
    property string pending: ""
    /** The file whose actions are listed instead of the results, null for none. */
    property var openRow: null
    readonly property var actions: [
        { act: "open", label: "Open", glyph: "return", keys: "↵" },
        { act: "show", label: "Show in folder", glyph: "folder", keys: "Ctrl ↵" },
        { act: "copy", label: "Copy path", glyph: "copy", keys: "Ctrl C" }
    ]
    readonly property int count: openRow ? actions.length : rows.length
    property string copiedRef: ""

    readonly property string counterText: openRow ? actions.length + " actions"
        : !answered || failed ? "" : query.trim().length === 0 ? "Recent" : total + (late || more ? "+" : "")

    onOnChanged: {
        rows = [];
        answered = false;
        more = false;
        failed = false;
        restart();
    }
    onQueryChanged: {
        restart();
        ask();
    }

    function restart() {
        openRow = null;
        selectedIndex = 0;
        pending = "";
        copiedRef = "";
        list.positionViewAtBeginning();
    }

    function ask() {
        if (proc.running)
            proc.write(JSON.stringify(root.query) + "\n");
    }

    function take(line) {
        let got;
        try {
            got = JSON.parse(line);
        } catch (e) {
            return;
        }
        if (got.q !== query)
            return;
        // the same search with more of the disk read: the selection stays on its file
        const held = answeredQuery === got.q && selectedIndex > 0 && rows[selectedIndex] && !openRow ? rows[selectedIndex].ref : "";
        rows = got.rows;
        total = got.total;
        late = got.late;
        more = got.more;
        answeredQuery = got.q;
        answered = true;
        if (!openRow)
            selectedIndex = held.length ? Math.max(0, rows.findIndex(r => r.ref === held)) : 0;
        if (pending.length && !more) {
            const act = pending;
            pending = "";
            run(act);
        }
    }

    function run(act) {
        if (!openRow && (!current || more && selectedIndex === 0)) {
            pending = act;
            return;
        }
        const row = openRow || rows[selectedIndex];
        if (!row)
            return;
        Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "python3", root.script, act, row.ref]);
        if (act === "copy")
            copiedRef = row.ref;
        else
            root.finished();
    }

    function activate() { run(openRow ? actions[selectedIndex].act : "open"); }

    function move(delta) {
        if (count === 0)
            return;
        pending = "";
        selectedIndex = Math.max(0, Math.min(count - 1, selectedIndex + delta));
        list.positionViewAtIndex(selectedIndex, ListView.Contain);
    }

    function openActions(index) {
        if (openRow || !current || !rows[index])
            return false;
        openRow = rows[index];
        selectedIndex = 0;
        list.positionViewAtBeginning();
        return true;
    }

    /** Back to the results, on the file the actions belong to. */
    function back() {
        if (!openRow)
            return false;
        const ref = openRow.ref;
        openRow = null;
        selectedIndex = Math.max(0, rows.findIndex(r => r.ref === ref));
        list.positionViewAtIndex(selectedIndex, ListView.Contain);
        return true;
    }

    Process {
        id: proc
        running: root.on
        command: ["python3", root.script, "serve"]
        stdinEnabled: true
        onStarted: root.ask()
        stdout: SplitParser { onRead: (line) => root.take(line) }
        onExited: if (root.on) root.failed = true
    }

    /** Last pointer position that moved the selection, so rows sliding under a still cursor never steal it. */
    property point lastPointer: Qt.point(-1, -1)

    readonly property real rowH: 38 * s
    readonly property real rowGap: 5 * s
    readonly property int rowsFit: Math.max(0, Math.floor(((hint.visible ? hint.y - Theme.sp.s * s : height) + rowGap) / (rowH + rowGap)))

    EmptyState {
        anchors.horizontalCenter: parent.horizontalCenter
        y: Theme.sp.l * root.s
        visible: root.count === 0 && (root.failed || root.current)
        s: root.s
        glyph: "folder"
        text: root.failed ? "File search stopped" : root.more ? "Looking…" : root.query.trim().length ? "No matches" : "Type the name of a file or folder"
    }

    ListView {
        id: list
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: root.rowsFit * root.rowH + Math.max(0, root.rowsFit - 1) * root.rowGap
        spacing: root.rowGap
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        snapMode: ListView.SnapToItem
        model: root.count

        delegate: Item {
            id: row
            required property int index
            width: list.width
            height: root.rowH

            readonly property var action: root.openRow ? root.actions[index] ?? null : null
            readonly property var file: root.openRow || root.rows[index] || null
            readonly property bool selected: index === root.selectedIndex
            readonly property bool copied: file !== null && root.copiedRef === file.ref && (action ? action.act === "copy" : selected)

            Rectangle {
                anchors.fill: parent
                radius: Theme.r.m * root.s
                visible: row.selected || rowArea.containsMouse
                color: rowArea.pressed ? Theme.hair : (row.selected ? Theme.frameBg : Qt.alpha(Theme.cream, 0.03))
                border.width: row.selected ? 1 : 0
                border.color: Theme.frameBorder
            }

            MouseArea {
                id: rowArea
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: (m) => {
                    const g = rowArea.mapToItem(null, m.x, m.y);
                    if (g.x !== root.lastPointer.x || g.y !== root.lastPointer.y) {
                        root.lastPointer = Qt.point(g.x, g.y);
                        root.selectedIndex = row.index;
                    }
                }
                onClicked: (m) => {
                    if (m.button === Qt.RightButton) {
                        if (!root.back())
                            root.openActions(row.index);
                        return;
                    }
                    root.selectedIndex = row.index;
                    root.activate();
                }
            }

            Item {
                anchors.fill: parent
                anchors.leftMargin: Theme.sp.m * root.s
                anchors.rightMargin: Theme.sp.m * root.s

                GlyphIcon {
                    id: icon
                    objectName: row.file && !row.action ? "file-" + row.file.kind : ""
                    anchors.verticalCenter: parent.verticalCenter
                    width: 18 * root.s
                    height: width
                    stroke: 1.6
                    name: row.action ? row.action.glyph : row.file ? row.file.kind : ""
                    color: row.selected ? Theme.cream : Theme.iconDim
                }

                Text {
                    id: ret
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.right: parent.right
                    text: !row.action && !row.selected ? "" : row.copied ? "Copied" : row.action ? row.action.keys : "↵"
                    color: row.selected && !row.copied ? Theme.vermLit : Theme.textFaint
                    font.family: Theme.font
                    font.pixelSize: (row.action || row.copied ? Theme.fs.meta : Theme.fs.body) * root.s
                }

                /** Shows on the selected row that Tab has more to offer. */
                Row {
                    id: more
                    objectName: visible ? "filesMore" : ""
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.right: ret.left
                    anchors.rightMargin: 6 * root.s
                    visible: row.selected && !row.action
                    width: visible ? implicitWidth : 0
                    spacing: 3 * root.s

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Tab"
                        color: moreArea.containsMouse ? Theme.cream : Theme.textFaint
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.meta * root.s
                    }
                    GlyphIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 10 * root.s
                        height: 10 * root.s
                        stroke: 2
                        name: "chevron-right"
                        color: moreArea.containsMouse ? Theme.cream : Theme.textFaint
                    }
                }
                MouseArea {
                    id: moreArea
                    anchors.fill: more
                    anchors.margins: -7 * root.s
                    enabled: more.visible
                    visible: more.visible
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.openActions(row.index)
                }

                Column {
                    anchors.left: icon.right
                    anchors.leftMargin: 12 * root.s
                    anchors.right: more.left
                    anchors.rightMargin: 8 * root.s
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 1 * root.s

                    Text {
                        width: parent.width
                        text: row.action ? row.action.label : row.file ? row.file.name : ""
                        textFormat: Text.PlainText
                        color: Theme.cream
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.body * root.s
                        font.weight: row.selected ? Font.DemiBold : Font.Normal
                        maximumLineCount: 1
                        elide: row.action ? Text.ElideRight : Text.ElideMiddle
                    }
                    Text {
                        width: parent.width
                        text: !row.file ? "" : row.action ? row.file.name : row.file.dir
                        textFormat: Text.PlainText
                        color: row.selected ? Theme.subtle : Theme.textFaint
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.meta * root.s
                        maximumLineCount: 1
                        elide: Text.ElideMiddle
                    }
                }
            }
        }
    }

    WheelScroller {
        anchors.fill: list
        s: root.s
        flick: list
    }

    Row {
        id: hint
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Theme.sp.xxs * root.s
        spacing: 5 * root.s
        visible: root.openRow !== null

        GlyphIcon {
            anchors.verticalCenter: parent.verticalCenter
            width: 12 * root.s
            height: 12 * root.s
            stroke: 1.7
            name: "chevron-left"
            color: Theme.textFaint
        }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: "Tab goes back"
            color: Theme.textFaint
            font.family: Theme.font
            font.pixelSize: Theme.fs.meta * root.s
        }
    }
}
