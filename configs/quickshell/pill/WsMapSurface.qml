pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Hyprland
import "Singletons"

/**
 * 図 WORKSPACES surface: every workspace as a small screen with its windows in their real places, grouped by monitor.
 * Arrows pick a workspace, Tab a window in it, Enter goes there, and so does a number key or a click.
 */
PillSurface {
    id: root

    mTop: Theme.inset.top
    mLeft: Theme.inset.side
    mRight: Theme.inset.side
    mBottom: Theme.inset.bottom

    implicitWidth: plan.w * s
    implicitHeight: content.implicitHeight

    property int pickedWs: -1
    /** Address of the picked window; empty while the workspace itself is picked. */
    property string pickedWin: ""

    onOpenChanged: if (open) begin()
    Component.onCompleted: if (open) begin()

    function begin() {
        const here = mons.find(m => m.name === screenName);
        pickedWs = here ? here.active : -1;
        pickedWin = "";
        lastPointer = Qt.point(-1, -1);
        Hyprland.refreshMonitors();
        Hyprland.refreshWorkspaces();
        read();
    }

    // ---- staying right

    /**
     * Hyprland tells when windows open, close or move to another workspace, but not when they change size. Its places are read
     * just after any event that shifts them, and also when a key is let go or the mouse moves here, so a resize by shortcut shows.
     */
    readonly property var shifts: ["openwindow", "closewindow", "movewindowv2", "changefloatingmode", "fullscreen", "togglegroup",
        "moveintogroup", "moveoutofgroup", "pin", "activewindowv2", "workspacev2", "moveworkspacev2", "monitoraddedv2", "monitorremoved", "configreloaded"]
    property real lastRead: 0

    function read() {
        lastRead = Date.now();
        Hyprland.refreshToplevels();
        again.restart();
    }
    function nudge() {
        if (Date.now() - lastRead > 500)
            read();
    }

    Connections {
        target: Hyprland
        enabled: root.open
        function onRawEvent(event) {
            if (root.shifts.indexOf(event.name) >= 0)
                again.restart();
        }
    }

    /** Hyprland lays out after the event, and opening an auto-hidden pill pushes the windows down without one. */
    Timer {
        id: again
        interval: 150
        onTriggered: if (root.open) {
            Hyprland.refreshMonitors();
            Hyprland.refreshToplevels();
        }
    }

    // ---- what there is

    /** Monitors with their logical shape, the main one first and the rest from left to right. */
    readonly property var mons: Hyprland.monitors.values.filter(m => m.lastIpcObject && m.lastIpcObject.width > 0).map(m => {
        const o = m.lastIpcObject;
        const turned = o.transform % 2 === 1;
        return {
            name: m.name,
            x: o.x,
            y: o.y,
            w: (turned ? o.height : o.width) / o.scale,
            h: (turned ? o.width : o.height) / o.scale,
            active: m.activeWorkspace ? m.activeWorkspace.id : -1
        };
    }).sort((a, b) => (b.name === Screens.main) - (a.name === Screens.main) || a.x - b.x || a.y - b.y)

    /** Live workspaces by id: name and monitor. */
    readonly property var live: {
        const out = {};
        Hyprland.workspaces.values.forEach(w => {
            if (w.id >= 1)
                out[w.id] = { name: w.name, mon: w.monitor ? w.monitor.name : "" };
        });
        return out;
    }

    /** Windows by address, copied out so no delegate holds on to one that closed. */
    readonly property var wins: {
        const out = {};
        Hyprland.toplevels.values.forEach(t => {
            const o = t.lastIpcObject;
            if (!o || !o.at || !o.size || !o.workspace || !(o.workspace.id >= 1) || o.mapped === false)
                return;
            out[o.address] = {
                ws: o.workspace.id, x: o.at[0], y: o.at[1], w: o.size[0], h: o.size[1],
                floating: o.floating === true, full: o.fullscreen > 0, over: o.allowedOverFullscreen === true,
                front: o.acceptsInput !== false && o.hidden !== true, group: o.grouped || [], recent: o.focusHistoryID,
                cls: o.class || "", title: String(t.title || o.title || o.class || "").replace(/\s+/g, " ")
            };
        });
        return out;
    }

    /**
     * Per workspace, the windows to draw and, for each, the ones it covers whole: the other tabs of its group, and
     * everything under a fullscreen window. Those show as small icons on it.
     */
    readonly property var scenes: {
        const out = {};
        const all = Object.keys(wins);
        all.forEach(a => {
            const w = wins[a];
            const scene = out[w.ws] || (out[w.ws] = { drawn: [], under: {} });
            const full = all.find(b => wins[b].ws === w.ws && wins[b].full);
            const tabs = w.group.filter(g => wins[g]);
            const cover = full ? (w.floating && w.over ? a : full) : tabs.length > 1 ? (tabs.find(g => wins[g].front) || tabs[0]) : a;
            if (cover === a)
                scene.drawn.push(a);
            else
                (scene.under[cover] || (scene.under[cover] = [])).push(a);
        });
        return out;
    }

    function windowsOf(id) {
        const scene = scenes[id];
        if (!scene)
            return [];
        return scene.drawn.reduce((list, a) => list.concat([a], scene.under[a] || []), []);
    }

    // ---- where it goes, in unscaled pixels

    readonly property real gap: Theme.sp.m
    readonly property real captionH: 18
    readonly property real headH: mons.length > 1 ? 20 : 0

    /** The largest cards that need no extra rows and leave the panel on the screen. */
    readonly property var plan: {
        const sc = Quickshell.screens.find(x => x.name === screenName);
        const maxW = Math.min(800, (sc ? sc.width / s : 1000) - 2 * Theme.inset.side - 40);
        const maxH = (sc ? sc.height / s : 1000) - 160;
        const normal = arrange(1, maxW);
        let got = normal;
        for (let k = 1.3; k >= 0.3; k -= 0.05) {
            got = arrange(k, maxW);
            if (got.h <= maxH && (k <= 1 || got.rows <= normal.rows))
                break;
        }
        return got;
    }

    function arrange(k, maxW) {
        const out = { w: 260, h: 0, rows: 0, cards: {}, order: [], heads: [] };
        let y = 0;
        mons.forEach(m => {
            const ids = Workspacerules.idsOn(m.name, m.active).filter(id => !live[id] || live[id].mon === m.name);
            if (ids.length === 0)
                return;
            // the same area for every shape, so an upright screen is not a sliver
            const h = Math.round(Math.sqrt(12300 * m.h / m.w) * k), w = Math.round(h * m.w / m.h);
            const rows = Math.ceil(ids.length / Math.max(1, Math.floor((maxW + gap) / (w + gap))));
            const cols = Math.ceil(ids.length / rows);
            if (y > 0)
                y += Theme.sp.s;
            out.heads.push({ name: m.name, y: y });
            y += headH;
            ids.forEach((id, i) => {
                const row = Math.floor(i / cols);
                out.cards[id] = { x: (i % cols) * (w + gap), y: y + row * (h + captionH + Theme.sp.s), w: w, h: h, mon: m, row: out.rows + row };
                out.order.push(id);
            });
            out.w = Math.max(out.w, cols * (w + gap) - gap);
            out.rows += rows;
            y += rows * (h + captionH + Theme.sp.s) - Theme.sp.s;
        });
        out.h = y;
        // a few cards alone sit in the middle
        if (out.heads.length === 1) {
            const last = out.order.reduce((r, id) => Math.max(r, out.cards[id].x + out.cards[id].w), 0);
            out.order.forEach(id => out.cards[id].x += (out.w - last) / 2);
        }
        return out;
    }

    // ---- going

    /**
     * When the panel lets go of the keyboard, Hyprland hands it back to the last window and returns to that window's
     * workspace. So the move waits until the closing has reached it: a few drawn frames, and never less than 50 ms.
     */
    property string pending: ""
    FrameAnimation {
        running: root.pending.length > 0
        onTriggered: if (currentFrame >= 3 && elapsedTime >= 0.05) {
            const where = root.pending;
            root.pending = "";
            Hyprland.dispatch("hl.dsp.focus({ " + where + " })");
        }
    }

    function go(where) {
        pending = where;
        requestClose();
    }
    function goWorkspace(id) {
        go('workspace = "' + id + '"');
    }
    function goWindow(address) {
        go('window = "address:' + address + '"');
    }

    function pick(id, address) {
        pickedWs = id;
        pickedWin = address;
    }

    function step(dir) {
        const order = plan.order;
        const at = order.indexOf(pickedWs);
        pick(order[at < 0 ? 0 : Math.max(0, Math.min(order.length - 1, at + dir))], "");
    }

    /** To the card nearest above or below. */
    function climb(dir) {
        const from = plan.cards[pickedWs];
        if (!from)
            return step(0);
        const mid = c => c.x + c.w / 2;
        const near = plan.order.filter(id => plan.cards[id].row === from.row + dir)
            .sort((a, b) => Math.abs(mid(plan.cards[a]) - mid(from)) - Math.abs(mid(plan.cards[b]) - mid(from)));
        if (near.length > 0)
            pick(near[0], "");
    }

    /** Through the windows of the picked workspace, and between the last and the first the workspace itself. */
    function cycle(dir) {
        const list = [""].concat(windowsOf(pickedWs));
        pickedWin = list[(Math.max(0, list.indexOf(pickedWin)) + dir + list.length) % list.length];
    }

    function handleKey(e) {
        if (e.key >= Qt.Key_0 && e.key <= Qt.Key_9)
            goWorkspace(e.key === Qt.Key_0 ? 10 : e.key - Qt.Key_0);
        else if (e.key === Qt.Key_Left)
            step(-1);
        else if (e.key === Qt.Key_Right)
            step(1);
        else if (e.key === Qt.Key_Up)
            climb(-1);
        else if (e.key === Qt.Key_Down)
            climb(1);
        else if (e.key === Qt.Key_Tab)
            cycle(1);
        else if (e.key === Qt.Key_Backtab)
            cycle(-1);
        else if ((e.key === Qt.Key_Return || e.key === Qt.Key_Enter) && wins[pickedWin])
            goWindow(pickedWin);
        else if ((e.key === Qt.Key_Return || e.key === Qt.Key_Enter) && pickedWs >= 1)
            goWorkspace(pickedWs);
        else
            return false;
        return true;
    }
    function handleRelease(e) {
        nudge();
        return false;
    }

    /** Opening under a resting mouse must not move the pick away from where the user is; only real movement does. */
    property point lastPointer: Qt.point(-1, -1)
    function pointed(area, m, id, address) {
        const p = area.mapToItem(null, m.x, m.y);
        const first = lastPointer.x < 0;
        if (p.x === lastPointer.x && p.y === lastPointer.y)
            return;
        lastPointer = Qt.point(p.x, p.y);
        if (!first)
            pick(id, address);
        nudge();
    }

    readonly property string status: {
        const w = wins[pickedWin];
        if (w)
            return w.title;
        if (pickedWs < 1)
            return "";
        const n = windowsOf(pickedWs).length;
        return "Workspace " + pickedWs + "  ·  " + (n === 0 ? "empty" : n === 1 ? "1 window" : n + " windows");
    }

    component AppIcon: Image {
        property string cls: ""
        sourceSize.width: Math.round(48 * root.s)
        sourceSize.height: Math.round(48 * root.s)
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        smooth: true
        mipmap: true
        source: WindowIcons.forClass(cls)
    }

    Column {
        id: content
        width: root.width
        spacing: Theme.sp.s * root.s

        SurfaceHeader {
            s: root.s
            glyph: "図"
            title: "Workspaces"
        }

        Item {
            width: parent.width
            height: root.plan.h * root.s

            Repeater {
                model: ScriptModel {
                    values: root.mons.length > 1 ? root.plan.heads.map(h => h.name) : []
                }

                Text {
                    required property string modelData
                    readonly property var head: root.plan.heads.find(h => h.name === modelData) || null
                    y: head ? head.y * root.s : 0
                    text: modelData + (modelData === root.screenName ? "  ·  this one" : "")
                    textFormat: Text.PlainText
                    color: Theme.textFaint
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * root.s
                    font.weight: Font.Medium
                }
            }

            Repeater {
                model: ScriptModel { values: root.plan.order }

                Item {
                    id: card
                    objectName: "wsmapCard" + wsId

                    required property int modelData
                    readonly property int wsId: modelData
                    readonly property var spot: root.plan.cards[wsId] || { x: 0, y: 0, w: 1, h: 1, mon: { x: 0, y: 0, w: 1, active: -1 } }
                    readonly property var scene: root.scenes[wsId] || null
                    readonly property bool picked: root.pickedWs === wsId
                    readonly property bool current: spot.mon.active === wsId
                    readonly property string name: root.live[wsId] ? root.live[wsId].name : ""
                    /** Panel pixels per pixel of the real screen. */
                    readonly property real zoom: spot.w * root.s / spot.mon.w

                    x: spot.x * root.s
                    y: spot.y * root.s
                    width: spot.w * root.s
                    height: (spot.h + root.captionH) * root.s

                    MouseArea {
                        id: cardArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onPositionChanged: m => root.pointed(cardArea, m, card.wsId, "")
                        onClicked: root.goWorkspace(card.wsId)
                    }

                    Rectangle {
                        id: screen
                        objectName: "wsmapScreen" + card.wsId
                        width: parent.width
                        height: card.spot.h * root.s
                        radius: Theme.r.s * root.s
                        color: Theme.tileBg

                        Item {
                            anchors.fill: parent
                            clip: true

                            Repeater {
                                model: ScriptModel { values: card.scene ? card.scene.drawn : [] }

                                Rectangle {
                                    id: win
                                    objectName: "wsmapWin" + modelData

                                    required property string modelData
                                    readonly property var info: root.wins[modelData] || { x: 0, y: 0, w: 0, h: 0, cls: "", title: "", recent: 0 }
                                    readonly property var under: card.scene && card.scene.under[modelData] || []
                                    readonly property bool picked: root.pickedWin === modelData
                                    readonly property real iconSize: Math.min(26 * root.s, 0.55 * Math.min(width, height))
                                    readonly property real chip: Math.min(15 * root.s, height * 0.24)

                                    x: (info.x - card.spot.mon.x) * card.zoom
                                    y: (info.y - card.spot.mon.y) * card.zoom
                                    z: info.full ? 1000 : info.floating ? 2000 - info.recent : 0
                                    width: Math.max(1, info.w * card.zoom)
                                    height: Math.max(1, info.h * card.zoom)
                                    radius: Math.min(Theme.r.xs * root.s, width / 4, height / 4)
                                    // solid, so a floating window hides what is behind it
                                    color: Qt.tint(Theme.cardTop, Qt.alpha(Theme.cream, picked ? 0.26 : 0.13))
                                    border.width: 1
                                    border.color: picked ? Theme.vermLit : Qt.alpha(Theme.cream, 0.2)

                                    AppIcon {
                                        anchors.centerIn: parent
                                        anchors.verticalCenterOffset: win.under.length > 0 ? -win.chip * 0.6 : 0
                                        width: win.iconSize
                                        height: width
                                        cls: win.info.cls
                                    }

                                    MouseArea {
                                        id: winArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onPositionChanged: m => root.pointed(winArea, m, card.wsId, win.modelData)
                                        onClicked: root.goWindow(win.modelData)
                                    }

                                    Row {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        anchors.bottom: parent.bottom
                                        anchors.bottomMargin: win.chip * 0.3
                                        spacing: 2 * root.s

                                        Repeater {
                                            model: ScriptModel { values: win.under.slice(0, Math.floor(win.width / (win.chip + 2 * root.s))) }

                                            Rectangle {
                                                id: chip
                                                objectName: "wsmapWin" + modelData
                                                required property string modelData
                                                readonly property var info: root.wins[modelData] || { cls: "" }
                                                width: win.chip
                                                height: win.chip
                                                radius: width / 4
                                                color: root.pickedWin === modelData ? Theme.vermLit : "transparent"

                                                AppIcon {
                                                    anchors.fill: parent
                                                    anchors.margins: 1.5 * root.s
                                                    cls: chip.info.cls
                                                }
                                                MouseArea {
                                                    id: chipArea
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onPositionChanged: m => root.pointed(chipArea, m, card.wsId, chip.modelData)
                                                    onClicked: root.goWindow(chip.modelData)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: parent.radius
                            color: "transparent"
                            border.width: card.picked ? Math.max(1, 1.5 * root.s) : 1
                            border.color: card.picked ? Theme.vermLit : Theme.frameBorder
                        }
                    }

                    Text {
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: root.captionH * root.s
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                        text: card.wsId + (card.name.length > 0 && !/^\d+$/.test(card.name) ? "  " + card.name : "")
                        textFormat: Text.PlainText
                        color: card.current ? Theme.vermLit : card.picked ? Theme.cream : Theme.subtle
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.meta * root.s
                        font.weight: card.current ? Font.Bold : Font.Medium
                        font.features: { "tnum": 1 }
                    }
                }
            }
        }

        Text {
            objectName: "wsmapStatus"
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            maximumLineCount: 1
            text: root.status
            textFormat: Text.PlainText
            color: Theme.subtle
            font.family: Theme.font
            font.pixelSize: Theme.fs.meta * root.s
        }
    }
}
