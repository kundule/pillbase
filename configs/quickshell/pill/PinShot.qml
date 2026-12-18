pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import "Singletons"

/**
 * A screenshot pinned above every window (Super+Ctrl+Home, then Pin). Opens at its real size where it was asked to.
 * Drag to move, scroll to resize, double-click or the close button to unpin, right-click to copy it again.
 */
PanelWindow {
    id: root

    /** { id, path, x, y, w, h } in global logical pixels; w/h 0 means "use the image's own size". */
    required property var modelData
    signal closed(int pinId)

    screen: {
        const g = root.modelData;
        const all = Quickshell.screens;
        for (let i = 0; i < all.length; i++) {
            const sc = all[i];
            if (g.x >= sc.x && g.x < sc.x + sc.width && g.y >= sc.y && g.y < sc.y + sc.height)
                return sc;
        }
        return all.length ? all[0] : null;
    }

    readonly property real sx: screen ? screen.x : 0
    readonly property real sy: screen ? screen.y : 0
    readonly property real sw: screen ? screen.width : 1920
    readonly property real sh: screen ? screen.height : 1080

    /** Natural size in logical pixels: the slurp box when known, else the image size capped to half the screen. */
    readonly property real natW: modelData.w > 0 ? modelData.w : Math.min(img.implicitWidth, sw / 2)
    readonly property real natH: modelData.h > 0 ? modelData.h : (img.implicitWidth > 0 ? natW * img.implicitHeight / img.implicitWidth : sh / 4)

    property real zoom: 1
    readonly property real pad: 6

    property real posX: modelData.w > 0 ? modelData.x - sx - pad : (sw - natW) / 2
    property real posY: modelData.h > 0 ? modelData.y - sy - pad : (sh - natH) / 2

    anchors.top: true
    anchors.left: true
    margins.left: Math.round(Math.max(0, Math.min(sw - implicitWidth, posX)))
    margins.top: Math.round(Math.max(0, Math.min(sh - implicitHeight, posY)))
    implicitWidth: Math.round(natW * zoom + 2 * pad)
    implicitHeight: Math.round(natH * zoom + 2 * pad)
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"

    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    WlrLayershell.namespace: "pill-pin"

    Rectangle {
        id: frame
        anchors.fill: parent
        anchors.margins: root.pad - 1
        radius: Theme.r.s
        color: Theme.tileBg
        border.width: 1
        border.color: area.containsMouse ? Theme.vermLit : Theme.border
        Behavior on border.color { ColorAnimation { duration: 120 } }

        Image {
            id: img
            anchors.fill: parent
            anchors.margins: 1
            source: "file://" + root.modelData.path
            fillMode: Image.PreserveAspectFit
            smooth: true
            mipmap: true
            cache: false
            asynchronous: false
        }
    }

    MouseArea {
        id: area
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor

        property real gx: 0
        property real gy: 0
        property real ox: 0
        property real oy: 0

        /** Global coords: the window moves under the cursor, so item-local deltas would collapse to zero. */
        onPressed: function(m) {
            const p = mapToGlobal(m.x, m.y);
            gx = p.x; gy = p.y;
            ox = root.margins.left; oy = root.margins.top;
        }
        onPositionChanged: function(m) {
            if (!pressed || !(m.buttons & Qt.LeftButton))
                return;
            const p = mapToGlobal(m.x, m.y);
            root.posX = ox + p.x - gx;
            root.posY = oy + p.y - gy;
        }
        onClicked: function(m) {
            if (m.button === Qt.MiddleButton)
                root.closed(root.modelData.id);
            else if (m.button === Qt.RightButton)
                copyAgain.running = true;
        }
        onDoubleClicked: root.closed(root.modelData.id)
        onWheel: function(w) {
            const step = w.angleDelta.y > 0 ? 1.1 : 1 / 1.1;
            root.zoom = Math.max(0.2, Math.min(4, root.zoom * step));
        }
    }

    Process {
        id: copyAgain
        command: ["sh", "-c", 'wl-copy --type image/png < "$1"', "sh", root.modelData.path]
    }

    Rectangle {
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: root.pad + 6
        width: 22
        height: 22
        radius: Theme.r.full
        color: closeArea.containsMouse ? Theme.vermLit : Qt.alpha(Theme.tileBg, 0.85)
        opacity: area.containsMouse || closeArea.containsMouse ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: 120 } }

        GlyphIcon {
            anchors.centerIn: parent
            width: 10
            height: 10
            name: "close"
            stroke: 2
            color: Theme.cream
        }
        MouseArea {
            id: closeArea
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.closed(root.modelData.id)
        }
    }
}
