pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "Singletons"

/**
 * Picks what an app may see when it asks to share the screen: click a window or the empty desktop, drag an area, or take a screen,
 * a workspace or a window that is out of sight from the card.
 *
 * share-pick.py asks for it and waits at the other end of a socket. The screen portal does nothing else until that script has an
 * answer, so either side leaving ends it for both: a lost connection closes the picker, and a pill that stops beating is given up on.
 */
Scope {
    id: root

    /** What can be shared, from share-pick.py: { remember, windows, outputs, workspaces }. Null while nobody asks. */
    property var request: null
    property bool remember: false
    /** The screen whose name in the card is under the mouse. */
    property string pointed: ""
    readonly property alias windows: overlays

    /** The one screen with the card and the keyboard, kept while open unless that screen goes away. */
    property string askedOn: ""
    readonly property string cardMon: {
        const all = Quickshell.screens;
        return all.some(sc => sc.name === askedOn) ? askedOn : all.length > 0 ? all[0].name : "";
    }

    signal opening()

    /** Answers "ok" when this pill takes the request; the script then waits for the connection. */
    IpcHandler {
        target: "share"
        function pick(socket: string): string {
            if (link.connected || root.request !== null)
                return "busy";
            link.path = socket;
            link.connected = true;
            return "ok";
        }
    }

    Socket {
        id: link
        parser: SplitParser {
            onRead: line => root.open(JSON.parse(line))
        }
        onConnectionStateChanged: if (!connected) root.request = null
    }

    function open(what) {
        root.opening();
        root.askedOn = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : "";
        root.remember = what.remember;
        root.pointed = "";
        root.request = what;
    }

    /** Null shares nothing. The picker goes first, so that it is not in the first pictures the app gets. */
    function choose(pick) {
        if (root.request === null)
            return;
        root.request = null;
        Qt.callLater(() => {
            link.write(JSON.stringify({ pick: pick, remember: root.remember }) + "\n");
            link.flush();
            link.connected = false;
        });
    }

    /** Tells the script that the picker is on the screen and alive. */
    property bool showing: false
    Timer {
        interval: 1000
        repeat: true
        triggeredOnStart: true
        running: root.request !== null && root.showing
        onTriggered: {
            link.write('{"shown":true}\n');
            link.flush();
        }
    }

    Variants {
        id: overlays
        model: root.request !== null ? Quickshell.screens : []

        PanelWindow {
            id: overlay
            required property var modelData
            readonly property string mon: modelData.name
            readonly property bool main: root.cardMon === mon
            readonly property real s: (Math.min(modelData.width, modelData.height) / 1080) * (Screens.isAlt(mon) && Flags.uiScale2 > 0 ? Flags.uiScale2 : Flags.uiScale)
            /** This screen as the portal knows it, which is what an area is measured on. */
            readonly property var output: root.request ? root.request.outputs.find(o => o.name === mon) ?? null : null

            screen: modelData
            anchors { top: true; bottom: true; left: true; right: true }
            exclusionMode: ExclusionMode.Ignore
            color: "transparent"
            WlrLayershell.layer: WlrLayer.Overlay
            // the pill's own name, for its rules: no animation on closing, or the app would see this fade
            WlrLayershell.namespace: "pill"
            WlrLayershell.keyboardFocus: main ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

            Binding {
                target: root
                property: "showing"
                value: overlay.backingWindowVisible
                when: overlay.main
            }

            Item {
                id: scene
                anchors.fill: parent
                focus: true
                Keys.onEscapePressed: root.choose(null)

                function windowAt(x, y) {
                    const gx = x + overlay.modelData.x, gy = y + overlay.modelData.y;
                    return root.request?.windows.find(w => w.box && gx >= w.box[0] && gx < w.box[0] + w.box[2] && gy >= w.box[1] && gy < w.box[1] + w.box[3]) ?? null;
                }

                readonly property var under: area.containsMouse && !area.dragging ? windowAt(area.mouseX, area.mouseY) : null
                readonly property bool whole: root.pointed === overlay.mon || (area.containsMouse && !area.dragging && under === null)
                /** What a click or the end of the drag would share. */
                readonly property rect lit: {
                    if (area.dragging)
                        return area.box;
                    if (whole)
                        return Qt.rect(0, 0, width, height);
                    if (!under)
                        return Qt.rect(0, 0, 0, 0);
                    const x = Math.max(0, under.box[0] - overlay.modelData.x), y = Math.max(0, under.box[1] - overlay.modelData.y);
                    return Qt.rect(x, y, Math.min(width, under.box[0] - overlay.modelData.x + under.box[2]) - x,
                        Math.min(height, under.box[1] - overlay.modelData.y + under.box[3]) - y);
                }
                readonly property string says: {
                    if (area.dragging)
                        return Math.round(lit.width) + " × " + Math.round(lit.height);
                    if (whole)
                        return "All of " + overlay.mon;
                    return under ? under.title || under.app : "";
                }

                /** The rest is dimmed, in four strips around the lit part. */
                component Dim: Rectangle { color: Qt.rgba(0, 0, 0, 0.45) }
                Dim { width: parent.width; height: scene.lit.y }
                Dim { y: scene.lit.y + scene.lit.height; width: parent.width; height: parent.height - y }
                Dim { y: scene.lit.y; width: scene.lit.x; height: scene.lit.height }
                Dim { x: scene.lit.x + scene.lit.width; y: scene.lit.y; width: parent.width - x; height: scene.lit.height }

                Rectangle {
                    visible: scene.lit.width > 0
                    x: scene.lit.x
                    y: scene.lit.y
                    width: scene.lit.width
                    height: scene.lit.height
                    color: "transparent"
                    border.width: Math.max(2, Math.round(2 * overlay.s))
                    border.color: Theme.vermLit
                }

                Rectangle {
                    visible: scene.says.length > 0 && scene.lit.width > 0
                    x: Math.max(0, Math.min(parent.width - width, scene.lit.x + (scene.lit.width - width) / 2))
                    y: Math.max(0, Math.min(parent.height - height, scene.lit.y + (scene.lit.height - height) / 2))
                    width: Math.min(name.implicitWidth, 420 * overlay.s) + 2 * Theme.sp.m * overlay.s
                    height: name.implicitHeight + 2 * Theme.sp.s * overlay.s
                    radius: Theme.r.m * overlay.s
                    color: Theme.cardBot
                    border.width: 1
                    border.color: Theme.border

                    Text {
                        id: name
                        objectName: "shareName"
                        anchors.centerIn: parent
                        width: Math.min(implicitWidth, 420 * overlay.s)
                        text: scene.says
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        maximumLineCount: 1
                        color: Theme.cream
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.body * overlay.s
                        font.weight: Font.Bold
                        font.features: { "tnum": 1 }
                    }
                }

                MouseArea {
                    id: area
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.CrossCursor

                    property real fromX: 0
                    property real fromY: 0
                    property bool dragging: false
                    /** Whole pixels, inside this screen. */
                    readonly property rect box: {
                        const w = overlay.output ? overlay.output.w : width, h = overlay.output ? overlay.output.h : height;
                        const inside = (v, most) => Math.max(0, Math.min(most, Math.round(v)));
                        const x = inside(Math.min(fromX, mouseX), w - 1), y = inside(Math.min(fromY, mouseY), h - 1);
                        return Qt.rect(x, y, Math.max(1, inside(Math.max(fromX, mouseX), w) - x), Math.max(1, inside(Math.max(fromY, mouseY), h) - y));
                    }

                    onPressed: m => {
                        fromX = m.x;
                        fromY = m.y;
                    }
                    // a click with an unsteady hand is still a click
                    onPositionChanged: m => {
                        if (pressed && Math.max(Math.abs(m.x - fromX), Math.abs(m.y - fromY)) >= 10 * overlay.s)
                            dragging = true;
                    }
                    onCanceled: dragging = false
                    onReleased: m => {
                        if (dragging) {
                            const b = box;
                            dragging = false;
                            // dragged back to nearly nothing: a change of mind
                            if (b.width >= 10 && b.height >= 10)
                                root.choose({ kind: "region", name: overlay.mon, x: b.x, y: b.y, w: b.width, h: b.height });
                            return;
                        }
                        const w = scene.windowAt(m.x, m.y);
                        root.choose(w ? { kind: "window", id: w.id } : { kind: "screen", name: overlay.mon });
                    }
                }

                Loader {
                    active: overlay.main
                    // out of the way of a drag
                    visible: !area.dragging
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 40 * overlay.s
                    sourceComponent: SharePickerCard {
                        s: overlay.s
                        room: overlay.width
                        request: root.request
                        remember: root.remember
                        onPicked: pick => root.choose(pick)
                        onRemembered: on => root.remember = on
                        onPointed: name => root.pointed = name
                    }
                }
            }
        }
    }
}
