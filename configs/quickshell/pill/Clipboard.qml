pragma ComponentBehavior: Bound

import QtQuick
import "Singletons"

/**
 * Clipboard: filterable cliphist history, images by the words in them, and saved screenshots when searching; Enter copies, Ctrl+P pins, hover or Ctrl+X deletes a row, Tab shows the whole entry beside the list, holding 掃 wipes everything but the pins.
 */
PillSurface {
    id: root

    mTop: Theme.inset.top
    mLeft: Theme.inset.side
    mRight: Theme.inset.side
    mBottom: Theme.inset.bottom

    /** Width at s = 1, margins included: the list alone, or with the preview beside it. */
    readonly property real listW: 360
    readonly property real fullW: Flags.clipPreview ? 660 : listW
    readonly property real columnW: Math.min(width, (listW - mLeft - mRight) * s)

    property string query: ""
    property int selectedIndex: 0

    /** Last pointer position that moved the selection, so rows sliding under a still cursor never steal it. */
    property point lastPointer: Qt.point(-1, -1)

    readonly property point caretPoint: {
        void root.width;
        void root.height;
        void search.input.width;
        return search.input.mapToItem(root,
            search.input.cursorRectangle.x + search.input.cursorRectangle.width / 2,
            search.input.cursorRectangle.y + search.input.cursorRectangle.height / 2);
    }
    readonly property real caretX: caretPoint.x
    readonly property real caretY: caretPoint.y

    ameForm: "caret"
    amePoint: Qt.point(caretX, caretY)

    readonly property var results: {
        var all = Cliphist.items;
        var q = query.trim().toLowerCase();
        if (!q.length)
            return all;
        var out = [];
        for (var i = 0; i < all.length; i++) {
            var hay = (all[i].isImage ? all[i].label + " " + all[i].sizeLabel : all[i].preview).toLowerCase();
            if (hay.indexOf(q) !== -1 || (all[i].isImage && hasWords(Cliphist.wordsIn(all[i]), q)))
                out.push(all[i]);
        }
        return out.concat(Cliphist.shots.filter(f => f.label.toLowerCase().indexOf(q) !== -1 || hasWords(f.text, q)));
    }

    /** Every typed word somewhere in the image: OCR breaks lines and drops characters, so a phrase rarely matches whole. */
    function hasWords(text, q) {
        if (!text)
            return false;
        const t = text.toLowerCase();
        return q.split(/\s+/).every(w => t.indexOf(w) !== -1);
    }

    /** What an image row says: the words around the match while searching, else its type and size. */
    function imageLabel(entry) {
        const text = Cliphist.wordsIn(entry);
        const q = root.query.trim().toLowerCase();
        if (!q.length || !hasWords(text, q))
            return entry.label;
        const t = text.toLowerCase();
        const whole = t.indexOf(q);
        const at = whole !== -1 ? whole : t.indexOf(q.split(/\s+/)[0]);
        const from = at > 12 ? text.lastIndexOf(" ", at - 8) + 1 : 0;
        return (from > 0 ? "…" : "") + text.slice(from, from + 90);
    }

    /** What a text row says: its start, or the words around the match when that sits too far in to be seen. */
    function textLabel(entry) {
        const text = entry.preview;
        const q = root.query.trim().toLowerCase();
        const at = q.length ? text.toLowerCase().indexOf(q) : -1;
        const from = at > 30 ? Math.max(text.lastIndexOf(" ", at - 8) + 1, at - 24) : 0;
        return (from > 0 ? "…" : "") + text.slice(from, from + 200);
    }

    /** Rows sit on one grid: a text row is one unit, an image row two, so the viewport always ends on a row edge. */
    readonly property real rowGap: 2 * s
    readonly property real unit: 28 * s
    readonly property int unitsFit: Math.max(0, Math.floor((height - list.y + rowGap) / (unit + rowGap)))

    function focusField() { search.input.forceActiveFocus(); }

    function move(delta) {
        if (results.length === 0)
            return;
        follow = "";
        selectedIndex = Math.max(0, Math.min(results.length - 1, selectedIndex + delta));
        list.positionViewAtIndex(selectedIndex, ListView.Contain);
    }

    function activate() {
        if (results.length === 0 || selectedIndex < 0 || selectedIndex >= results.length)
            return;
        Cliphist.copy(results[selectedIndex]);
        root.requestClose();
    }

    function removeAt(index) {
        if (index < 0 || index >= results.length || results[index].path)
            return;
        if (results[index].pin)
            Cliphist.togglePin(results[index]);
        else
            Cliphist.remove(results[index]);
    }

    function pinAt(index) {
        if (index >= 0 && index < results.length)
            Cliphist.togglePin(results[index]);
    }

    /** The entry just pinned or unpinned: the selection goes with it to its new place, which a refresh may bring only later. */
    property string follow: ""

    function catchUp() {
        const at = follow.length ? results.findIndex(e => e.id === follow) : -1;
        if (at === -1)
            return;
        follow = "";
        selectedIndex = at;
        list.positionViewAtIndex(at, ListView.Contain);
    }

    Connections {
        target: Cliphist
        enabled: root.active
        function onMoved(id) {
            root.follow = id;
            root.catchUp();
        }
    }

    onActiveChanged: {
        if (active) {
            query = "";
            search.text = "";
            selectedIndex = 0;
            follow = "";
            Cliphist.refresh();
            Qt.callLater(root.focusField);
        }
    }
    onResultsChanged: {
        if (selectedIndex >= results.length)
            selectedIndex = Math.max(0, results.length - 1);
        Qt.callLater(root.catchUp);
    }

    SearchField {
        id: search
        z: 5
        anchors.top: parent.top
        anchors.left: parent.left
        width: root.columnW
        s: root.s
        kanji: "控"
        placeholder: "Clipboard and screenshots"
        counterText: root.results.length + " / " + Cliphist.count
        onTextChanged: {
            root.query = text;
            root.selectedIndex = 0;
        }
        onMoved: (d) => root.move(d)
        onAccepted: root.activate()
        onDismissed: root.requestClose()
        onKeyPressed: (e) => {
            if (e.key === Qt.Key_X && (e.modifiers & Qt.ControlModifier)
                && search.input.selectedText.length === 0) {
                root.removeAt(root.selectedIndex);
                e.accepted = true;
            } else if (e.key === Qt.Key_P && (e.modifiers & Qt.ControlModifier)) {
                if (!e.isAutoRepeat)
                    root.pinAt(root.selectedIndex);
                e.accepted = true;
            } else if (e.key === Qt.Key_Tab) {
                if (!e.isAutoRepeat)
                    Flags.clipPreview = !Flags.clipPreview;
                e.accepted = true;
            } else if (Flags.clipPreview && (e.key === Qt.Key_PageUp || e.key === Qt.Key_PageDown)) {
                preview.page(e.key === Qt.Key_PageDown ? 1 : -1);
                e.accepted = true;
            }
        }

        Item {
            anchors.verticalCenter: parent.verticalCenter
            width: 16 * root.s
            height: 16 * root.s

            Tooltip {
                s: root.s
                placement: "below"
                title: Flags.clipPreview ? "Hide preview (Tab)" : "Show preview (Tab)"
                show: previewArea.containsMouse
            }

            GlyphIcon {
                objectName: "clipPreviewButton"
                anchors.centerIn: parent
                width: 13 * root.s
                height: 13 * root.s
                name: "awake"
                color: Flags.clipPreview ? Theme.vermLit : (previewArea.containsMouse ? Theme.cream : Theme.textFaint)
                Behavior on color { ColorAnimation { duration: Motion.fast; easing.type: Easing.OutCubic } }
            }

            MouseArea {
                id: previewArea
                anchors.fill: parent
                anchors.margins: -4 * root.s
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: Flags.clipPreview = !Flags.clipPreview
            }
        }

        Item {
            id: wipeBtn
            x: 24 * root.s
            anchors.verticalCenter: parent.verticalCenter
            width: 16 * root.s
            height: 16 * root.s

            readonly property real hold: wipeHeat.hold
            readonly property bool holding: wipeHeat.holding
            readonly property color tone: holding ? Theme.vermLit : (wipeArea.containsMouse ? Theme.cream : Theme.textFaint)

            Tooltip {
                s: root.s
                placement: "below"
                title: Cliphist.pins.length ? "Hold to clear history, pins stay" : "Hold to clear history"
                show: wipeArea.containsMouse || wipeBtn.holding
            }

            Text {
                visible: Flags.showGlyphs
                anchors.centerIn: parent
                text: "掃"
                color: wipeBtn.tone
                font.family: Theme.fontJp
                font.pixelSize: 12 * root.s
                Behavior on color { ColorAnimation { duration: Motion.fast; easing.type: Easing.OutCubic } }
            }

            GlyphIcon {
                visible: !Flags.showGlyphs
                anchors.centerIn: parent
                width: 12 * root.s
                height: 12 * root.s
                name: "trash"
                color: wipeBtn.tone
                Behavior on color { ColorAnimation { duration: Motion.fast; easing.type: Easing.OutCubic } }
            }

            HeatHold {
                id: wipeHeat
                onConfirmed: Cliphist.wipe()
            }

            MouseArea {
                id: wipeArea
                anchors.fill: parent
                anchors.margins: -4 * root.s
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onPressed: wipeHeat.press()
                onReleased: wipeHeat.release()
                onExited: wipeHeat.cancel()
            }
        }
    }

    Rectangle {
        id: divider
        anchors.top: search.bottom
        anchors.topMargin: 8 * root.s
        anchors.left: parent.left
        width: root.columnW
        height: 1
        color: Theme.hair

        Rectangle {
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            width: parent.width * wipeBtn.hold
            visible: wipeBtn.holding
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: Qt.alpha(Theme.vermLit, 0.15) }
                GradientStop { position: 1.0; color: Theme.vermLit }
            }
        }
    }

    EmptyState {
        anchors.horizontalCenter: list.horizontalCenter
        y: list.y + Theme.sp.l * root.s
        visible: root.results.length === 0 && (root.query.length > 0 || Cliphist.loaded)
        s: root.s
        glyph: "type"
        text: root.query.length ? "No matches" : "Clipboard is empty"
    }

    ListView {
        id: list
        anchors.top: divider.bottom
        anchors.topMargin: 6 * root.s
        anchors.left: parent.left
        width: root.columnW
        height: root.unitsFit * root.unit + Math.max(0, root.unitsFit - 1) * root.rowGap
        spacing: root.rowGap
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        snapMode: ListView.SnapToItem
        /** A mouse drags entries out and scrolls with its wheel; a finger still flicks. */
        acceptedButtons: Qt.NoButton
        model: root.results.length

        delegate: Item {
            id: row
            required property int index
            width: list.width
            height: entry && entry.isImage ? 2 * root.unit + root.rowGap : root.unit

            readonly property var entry: root.results[index]
            readonly property bool selected: index === root.selectedIndex
            /** A screenshot file rather than a history entry: it can be copied from here, never deleted. */
            readonly property bool saved: entry !== undefined && entry.path !== undefined
            readonly property bool pinned: entry !== undefined && entry.pin !== undefined

            HoverHandler {
                id: rowHover
                onPointChanged: {
                    if (!hovered)
                        return;
                    var sp = point.scenePosition;
                    if (sp.x !== root.lastPointer.x || sp.y !== root.lastPointer.y) {
                        root.lastPointer = Qt.point(sp.x, sp.y);
                        root.selectedIndex = row.index;
                    }
                }
            }

            Rectangle {
                anchors.fill: parent
                radius: Theme.r.m * root.s
                visible: row.selected || rowHover.hovered
                color: rowArea.pressed ? Theme.hair : (row.selected ? Theme.frameBg : Qt.alpha(Theme.cream, 0.03))
                border.width: row.selected ? 1 : 0
                border.color: Theme.frameBorder
            }

            MouseArea {
                id: rowArea
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onPressed: (mouse) => {
                    if (mouse.source === Qt.MouseEventNotSynthesized)
                        carry.press(row.entry, content, mouse.x, mouse.y);
                }
                onPositionChanged: (mouse) => carry.move(mouse.x, mouse.y)
                onReleased: carry.release()
                onCanceled: carry.release()
                onClicked: {
                    if (carry.pulled)
                        return;
                    root.selectedIndex = row.index;
                    root.activate();
                }
            }

            Item {
                id: content
                anchors.fill: parent
                anchors.leftMargin: Theme.sp.m * root.s
                anchors.rightMargin: Theme.sp.m * root.s

                Rectangle {
                    id: thumbTile
                    anchors.verticalCenter: parent.verticalCenter
                    visible: row.entry !== undefined && row.entry.isImage
                    width: visible ? 72 * root.s : 0
                    height: 44 * root.s
                    radius: Theme.r.s * root.s
                    color: Theme.tileBg
                    border.width: 1
                    border.color: Theme.border
                    clip: true

                    Image {
                        anchors.fill: parent
                        anchors.margins: 1
                        source: thumbTile.visible ? "file://" + row.entry.thumb : ""
                        sourceSize.width: 128
                        sourceSize.height: 128
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        cache: false
                        smooth: true
                    }
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: thumbTile.visible ? thumbTile.right : parent.left
                    anchors.leftMargin: thumbTile.visible ? Theme.sp.m * root.s : 0
                    anchors.right: sizeTag.left
                    anchors.rightMargin: 8 * root.s
                    text: row.entry === undefined ? "" : (row.entry.isImage ? root.imageLabel(row.entry) : root.textLabel(row.entry))
                    color: row.entry !== undefined && row.entry.isImage
                        ? (row.selected ? Theme.subtle : Theme.textFaint)
                        : (row.selected ? Theme.cream : Theme.subtle)
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.body * root.s
                    font.weight: row.selected ? Font.DemiBold : Font.Medium
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    textFormat: Text.PlainText
                }

                Text {
                    id: sizeTag
                    anchors.right: pinMark.left
                    anchors.rightMargin: width > 0 ? 8 * root.s : 0
                    anchors.verticalCenter: parent.verticalCenter
                    text: row.entry !== undefined && row.entry.isImage ? row.entry.sizeLabel : ""
                    width: text.length ? implicitWidth : 0
                    color: Theme.textFaint
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * root.s
                    font.features: { "tnum": 1 }
                }

                GlyphIcon {
                    id: pinMark
                    objectName: row.pinned ? "clipPinned" : "clipPin"
                    anchors.right: tail.left
                    anchors.rightMargin: 8 * root.s
                    anchors.verticalCenter: parent.verticalCenter
                    width: 12 * root.s
                    height: 12 * root.s
                    opacity: row.pinned || (rowHover.hovered && !row.saved) ? 1 : 0
                    name: "pin"
                    color: row.pinned || pinArea.containsMouse ? Theme.vermLit : Theme.iconDim
                    Behavior on opacity { NumberAnimation { duration: Motion.fast; easing.type: Easing.OutCubic } }

                    Tooltip {
                        s: root.s
                        title: row.pinned ? "Unpin (Ctrl+P)" : "Pin (Ctrl+P)"
                        show: pinArea.containsMouse
                    }

                    MouseArea {
                        id: pinArea
                        anchors.fill: parent
                        anchors.margins: -4 * root.s
                        enabled: rowHover.hovered && !row.saved
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.pinAt(row.index)
                    }
                }

                Item {
                    id: tail
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(ret.implicitWidth, dismiss.implicitWidth)
                    height: Math.max(ret.implicitHeight, dismiss.implicitHeight)

                    Text {
                        id: ret
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        opacity: row.selected && (!rowHover.hovered || row.saved || row.pinned) ? 1 : 0
                        text: "↵"
                        color: Theme.vermLit
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.body * root.s
                        Behavior on opacity { NumberAnimation { duration: Motion.fast; easing.type: Easing.OutCubic } }
                    }

                    GlyphIcon {
                        id: dismiss
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        implicitWidth: 11 * root.s
                        implicitHeight: 11 * root.s
                        width: implicitWidth
                        height: implicitHeight
                        opacity: rowHover.hovered && !row.saved && !row.pinned ? 1 : 0
                        name: "close"
                        stroke: 2
                        color: dismissArea.containsMouse ? Theme.vermLit : Theme.iconDim
                        Behavior on opacity { NumberAnimation { duration: Motion.fast; easing.type: Easing.OutCubic } }

                        MouseArea {
                            id: dismissArea
                            anchors.fill: parent
                            anchors.margins: -4 * root.s
                            enabled: rowHover.hovered && !row.saved && !row.pinned
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.removeAt(row.index)
                        }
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

    Rectangle {
        id: seam
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        x: root.columnW + Theme.sp.m * root.s
        width: 1
        visible: preview.visible
        opacity: preview.opacity
        color: Theme.hair
    }

    /** Keeps the pill from unloading this panel in the middle of a drag. */
    readonly property bool busy: carry.busy

    ClipDrag {
        id: carry
        onStarted: root.requestClose()
    }

    ClipPreview {
        id: preview
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.left: seam.right
        anchors.leftMargin: Theme.sp.m * root.s
        width: (root.fullW - root.listW - 2 * Theme.sp.m) * root.s - 1
        s: root.s
        entry: root.results[root.selectedIndex]
        on: root.active && Flags.clipPreview
        visible: Flags.clipPreview
        /** Comes in as the pill has grown wide enough to hold it. */
        opacity: Math.max(0, Math.min(1, (root.width - x) / Math.max(1, width) * 2 - 1))
    }
}
