pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "../lib/monitors.js" as Mon
import "../Singletons"
import "app.js" as App

AppPage {
    id: page
    pageId: "display"
    resettable: false

    readonly property string monitorsPath: Quickshell.env("HOME") + "/.config/hypr/modules/monitors.lua"
    readonly property string helper: Quickshell.env("HOME") + "/.config/hypr/scripts/display-apply.sh"

    property var monitors: []
    property string selName: ""
    property string mainName: ""
    property string luaText: ""
    property bool luaRead: false
    property string pendingOut: ""
    property int countdown: 0
    property string note: ""
    property bool loaded: false

    /** What the selected screen runs now (`base`) and what the controls show (`draft`), both shaped by Mon.draftFrom. */
    property var base: null
    property var draft: null
    property var selLua: null
    property bool pendingMain: false

    /** The fields Apply sent, kept for writing monitors.lua on Keep. */
    property var applied: null

    readonly property var selMon: monitorByName(selName)
    readonly property bool selIsMain: selMon !== null && selMon.name === mainName
    readonly property bool locked: pendingOut.length > 0
    readonly property var resolutions: selMon ? resolutionsFor(selMon) : []
    readonly property var pickedRes: draft ? resolutions.find(r => r.w === draft.w && r.h === draft.h) || null : null
    readonly property var rates: pickedRes ? pickedRes.rates : []
    readonly property var nativeRes: selMon && selMon.modes.length > 0 ? selMon.modes.reduce((a, m) => m.w * m.h > a.w * a.h ? m : a) : null
    readonly property var pendingDiff: base && draft ? Mon.diffFields(base, draft) : ({})
    readonly property bool hdrOn: draft !== null && (draft.cm === "hdr" || draft.cm === "hdredid")

    /** Screens that show the desktop (not off, not mirroring), so the map and the Main / Mirror pickers agree. */
    readonly property var liveScreens: monitors.filter(m => {
        const mine = m.name === selName && draft !== null;
        return !(mine ? draft.disabled : m.disabled) && !(mine ? draft.mirror : m.mirrorOf);
    })

    readonly property var changeLabels: ({
        mode: "mode", position: "position", scale: "scale", transform: "rotation", bitdepth: "bit depth",
        vrr: "adaptive sync", cm: "colour mode", sdrbrightness: "SDR brightness", sdrsaturation: "SDR saturation",
        sdr_min_luminance: "luminance", sdr_max_luminance: "luminance", min_luminance: "luminance",
        max_luminance: "luminance", max_avg_luminance: "luminance", mirror: "mirroring", disabled: "on / off"
    })
    readonly property var changes: {
        const out = [];
        const d = pendingDiff;
        for (const k in d) {
            let label = changeLabels[k] || k;
            if (k === "mode" && base && draft)
                label = base.w !== draft.w || base.h !== draft.h ? "resolution" : "refresh rate";
            if (out.indexOf(label) === -1)
                out.push(label);
        }
        if (pendingMain && !selIsMain)
            out.push("main monitor");
        return out;
    }
    readonly property bool dirty: Object.keys(pendingDiff).length > 0
    readonly property bool applyReady: changes.length > 0

    /** Only scales this resolution can have, each at most once, and the one in use as it is. */
    readonly property var scaleOptions: {
        const cur = draft ? draft.scale : 1;
        const list = [cur];
        for (const v of [1, 1.25, 1.5, 2]) {
            const fit = draft ? Number(Mon.fitScale(draft.w, draft.h, v).toFixed(6)) : v;
            if (!list.some(o => Math.abs(o - fit) < 0.004))
                list.push(fit);
        }
        return list.sort((a, b) => a - b).map(v => ({ label: Math.round(v * 100) + "%", value: v }));
    }

    readonly property var transformOptions: [
        { label: "Normal", value: 0 }, { label: "Rotated 90°", value: 1 },
        { label: "Rotated 180°", value: 2 }, { label: "Rotated 270°", value: 3 },
        { label: "Flipped", value: 4 }, { label: "Flipped, 90°", value: 5 },
        { label: "Flipped, 180°", value: 6 }, { label: "Flipped, 270°", value: 7 }
    ]

    /** HDR presets only for a screen that says it can do HDR, wide only for BT.2020, unless monitors.lua already asks for one. */
    readonly property var cmOptions: {
        const mon = selMon;
        const cur = draft ? draft.cm : null;
        const all = [
            { label: "Auto", value: null, ok: true },
            { label: "sRGB", value: "srgb", ok: true },
            { label: "Adobe RGB", value: "adobe", ok: true },
            { label: "Wide (BT.2020)", value: "wide", ok: mon && mon.wideCapable },
            { label: "From the screen (EDID)", value: "edid", ok: true },
            { label: "HDR", value: "hdr", ok: mon && mon.hdrCapable },
            { label: "HDR, from the screen", value: "hdredid", ok: mon && mon.hdrCapable }
        ];
        return all.filter(o => o.ok || o.value === cur).map(o => ({ label: o.label, value: o.value }));
    }

    readonly property var vrrOptions: [
        { label: "Use global", value: null }, { label: "Off", value: 0 }, { label: "On", value: 1 },
        { label: "Fullscreen only", value: 2 }, { label: "Fullscreen games", value: 3 }
    ]

    readonly property var mirrorOptions: {
        const list = [{ label: "Off", value: null }];
        for (let i = 0; i < monitors.length; i++) {
            const m = monitors[i];
            if (m.name !== selName && !m.disabled && !m.mirrorOf)
                list.push({ label: m.name, value: m.name });
        }
        return list;
    }

    /** At least one other screen must keep showing the desktop before this one may go dark or mirror. */
    readonly property bool canLeaveDesktop: liveScreens.some(m => m.name !== selName)

    Component.onCompleted: readProc.running = true

    /** Leaving with an unkept change puts the old one back, the same as letting the timer run out. */
    Component.onDestruction: {
        if (pendingOut.length > 0)
            Quickshell.execDetached(["sh", helper, "revert", pendingOut]);
    }

    onSelMonChanged: if (selMon) syncToCurrent()

    function monitorByName(name) {
        for (let i = 0; i < monitors.length; i++)
            if (monitors[i].name === name)
                return monitors[i];
        return null;
    }

    function otherMonitor(name) {
        for (let i = 0; i < liveScreens.length; i++)
            if (liveScreens[i].name !== name)
                return liveScreens[i];
        return null;
    }

    function resolutionsFor(mon) {
        const byRes = {};
        for (let i = 0; i < mon.modes.length; i++) {
            const m = mon.modes[i];
            const key = m.w + "x" + m.h;
            if (!byRes[key])
                byRes[key] = { w: m.w, h: m.h, key: key, rates: [] };
            if (byRes[key].rates.indexOf(m.hz) === -1)
                byRes[key].rates.push(m.hz);
        }
        const list = [];
        for (const k in byRes) {
            byRes[k].rates.sort((a, b) => b - a);
            list.push(byRes[k]);
        }
        list.sort((a, b) => b.w * b.h - a.w * a.h);
        return list;
    }

    function syncToCurrent() {
        const mon = selMon;
        if (!mon)
            return;
        selLua = Mon.readMonitor(luaNow(), mon.name);
        base = Mon.draftFrom(mon, selLua);
        draft = Object.assign({}, base);
        pendingMain = false;
    }

    /** One draft edit; anything that changes the screen's footprint re-snaps it so it never overlaps or floats loose. */
    function setDraft(fields) {
        if (!draft)
            return;
        const d = Object.assign({}, draft, fields);
        if ("w" in fields || "scale" in fields || "transform" in fields || "disabled" in fields || "mirror" in fields) {
            const others = rectsExcept(selName);
            if (others.length > 0 && !d.disabled && !d.mirror) {
                const sz = Mon.logicalSize(d.w, d.h, d.scale, d.transform);
                const p = Mon.snapPosition({ x: d.x, y: d.y, w: sz.w, h: sz.h }, others, 0);
                d.x = p.x;
                d.y = p.y;
            }
        }
        draft = d;
    }

    function pickRes(key) {
        const r = resolutions.find(x => x.key === key);
        if (!r || !selMon)
            return;
        const hz = r.rates.indexOf(draft.hz) >= 0 ? draft.hz : r.rates[0];
        setDraft({ w: r.w, h: r.h, hz: hz, exact: Mon.exactRate(selMon, r.w, r.h, hz),
            scale: Number(Mon.fitScale(r.w, r.h, draft.scale).toFixed(6)) });
    }

    function pickRate(hz) {
        if (selMon)
            setDraft({ hz: hz, exact: Mon.exactRate(selMon, draft.w, draft.h, hz) });
    }

    /** HDR wants a 10-bit signal, so picking it lifts an unset bit depth to 10. */
    function pickCm(v) {
        const f = { cm: v };
        if ((v === "hdr" || v === "hdredid") && draft.bitdepth === null)
            f.bitdepth = 10;
        setDraft(f);
    }

    /** Desktop rect of a screen as the map shows it: the draft for the selected one, live for the rest. */
    function rectFor(m) {
        const d = m.name === selName && draft ? draft : null;
        const w = d ? d.w : m.width, h = d ? d.h : m.height;
        const sz = Mon.logicalSize(w, h, d ? d.scale : m.scale, d ? d.transform : m.transform);
        return { name: m.name, x: d ? d.x : m.x, y: d ? d.y : m.y, w: sz.w, h: sz.h,
            mode: w + " × " + h, hz: d ? d.hz : m.refresh, turned: (d ? d.transform : m.transform) % 2 === 1 };
    }

    function rectsExcept(name) {
        return liveScreens.filter(m => m.name !== name).map(m => rectFor(m));
    }

    /** Tile rects for the map, keyed by name so the Repeater (over names) never rebuilds mid-drag. */
    readonly property var mapLayout: {
        const W = mapArea.width - 2 * mapArea.pad;
        const H = mapArea.maxH;
        const rects = liveScreens.map(m => rectFor(m));
        if (rects.length === 0 || W <= 0)
            return { h: 0, k: 1, ox: 0, minX: 0, minY: 0, byName: {} };
        let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
        for (let i = 0; i < rects.length; i++) {
            const r = rects[i];
            minX = Math.min(minX, r.x);
            minY = Math.min(minY, r.y);
            maxX = Math.max(maxX, r.x + r.w);
            maxY = Math.max(maxY, r.y + r.h);
        }
        const k = Math.min(W / (maxX - minX), H / (maxY - minY));
        const ox = mapArea.pad + (W - (maxX - minX) * k) / 2;
        const byName = {};
        for (let i = 0; i < rects.length; i++) {
            const t = rects[i];
            byName[t.name] = { mode: t.mode, hz: t.hz, turned: t.turned,
                x: ox + (t.x - minX) * k, y: (t.y - minY) * k, w: t.w * k, h: t.h * k };
        }
        return { h: (maxY - minY) * k, k: k, ox: ox, minX: minX, minY: minY, byName: byName };
    }

    /** A dropped tile (top-left at map px `tx`, `ty`) lands flush against the nearest free side of another screen. */
    function dropTile(name, tx, ty) {
        const L = mapLayout;
        const t = L.byName[name];
        if (!t || L.k <= 0)
            return;
        if (name !== selName)
            selName = name;
        const r = { x: L.minX + (tx - L.ox) / L.k, y: L.minY + ty / L.k, w: t.w / L.k, h: t.h / L.k };
        const p = Mon.snapPosition(r, rectsExcept(name), 24 * page.s / L.k);
        setDraft({ x: p.x, y: p.y });
    }

    /** monitors.lua stays in memory after the first read, so back-to-back rewrites never see a stale copy. */
    function luaNow() {
        if (!luaRead) {
            luaText = monitorsFile.text();
            luaRead = true;
        }
        return luaText;
    }

    /** The main screen is whichever one the workspace-1 rule loop points at. */
    function mainFromLua(text) {
        const re = /for\s+i\s*=\s*(\d+)\s*,\s*(\d+)\s+do\s*\n\s*hl\.workspace_rule\(\{[^}]*monitor\s*=\s*"([^"]+)"/g;
        let m;
        while ((m = re.exec(text)) !== null)
            if (parseInt(m[1], 10) <= 1 && parseInt(m[2], 10) >= 1)
                return m[3];
        return "";
    }

    function moveWorkspaces(range, monitor) {
        for (let i = range[0]; i <= range[1]; i++)
            Hyprland.dispatch("hl.dsp.workspace.move({ workspace = " + i + ", monitor = '" + monitor + "' })");
    }

    function applyMainSwap(name) {
        const other = otherMonitor(name);
        pendingMain = false;
        if (!other) {
            note = "Main monitor needs two screens showing the desktop.";
            return;
        }
        const r = Mon.setWorkspaceLoops(luaNow(), name, other.name);
        if (!r.ok) {
            note = "Could not rewrite the workspace rules in monitors.lua.";
            return;
        }
        luaText = r.text;
        writer.put(r.text);
        mainName = mainFromLua(r.text);
        xrandrProc.out = name;
        xrandrProc.running = true;
        moveWorkspaces(r.mainRange, name);
        moveWorkspaces(r.otherRange, other.name);
        if (!dirty)
            note = "Saved. " + name + " is the main monitor now.";
    }

    /** A main swap saves at once; every other change goes live through the helper and reverts unless kept. */
    function apply() {
        const mon = selMon;
        if (!mon || locked || !draft)
            return;
        const oldMain = mainName;
        if (pendingMain && !selIsMain)
            applyMainSwap(mon.name);
        if (!dirty)
            return;
        applied = { out: mon.name, diff: pendingDiff, full: Mon.luaFields(draft), hadBlock: selLua !== null, draft: draft };
        applyProc.out = mon.name;
        applyProc.mainSwapped = mainName !== oldMain;
        applyProc.newSpec = Mon.fullSpec(mon.name, selLua, draft);
        applyProc.oldSpec = Mon.fullSpec(mon.name, selLua, base);
        pendingOut = mon.name;
        note = "";
        applyProc.running = true;
    }

    function keep() {
        if (!locked || !applied)
            return;
        keepProc.out = pendingOut;
        keepProc.running = true;
        cancelCountdown();
        const r = Mon.setFields(luaNow(), applied.out, applied.hadBlock ? applied.diff : applied.full);
        if (!r.ok) {
            note = "Live for now, but monitors.lua was not written: " + r.error;
            return;
        }
        luaText = r.text;
        writer.put(r.text);
        readProc.running = true;
        const d = applied.draft;
        note = d.disabled ? "Saved. " + applied.out + " stays off."
            : "Saved. " + applied.out + " runs at " + d.w + " × " + d.h + " · " + d.hz + " Hz, scale " + Math.round(d.scale * 100) + "%.";
        App.toast("Display kept");
    }

    function revert(why) {
        if (!locked)
            return;
        revertProc.out = pendingOut;
        revertProc.running = true;
        cancelCountdown();
        note = why || "Reverted to the previous settings.";
    }

    function cancelCountdown() {
        countTimer.stop();
        countdown = 0;
        pendingOut = "";
    }

    Process {
        id: readProc
        command: ["hyprctl", "monitors", "all", "-j"]
        stdout: StdioCollector {
            onStreamFinished: {
                page.monitors = Mon.parse(this.text);
                page.mainName = page.mainFromLua(page.luaNow());
                if (!page.monitorByName(page.selName)) {
                    const main = page.monitorByName(page.mainName);
                    page.selName = main ? main.name : (page.monitors.length > 0 ? page.monitors[0].name : "");
                } else if (page.selMon) {
                    page.syncToCurrent();
                }
                page.loaded = true;
            }
        }
    }

    Process {
        id: applyProc
        property string out: ""
        property string newSpec: ""
        property string oldSpec: ""
        property bool mainSwapped: false
        command: ["sh", page.helper, "apply", out, newSpec, oldSpec]
        onExited: (code) => {
            if (code === 0) {
                page.countdown = 12;
                countTimer.start();
            } else {
                page.pendingOut = "";
                page.note = (code === 3 ? "Hyprland refused the change. The previous settings were put back."
                    : code === 4 ? "Hyprland refused the change, and the previous settings could not be put back."
                    : "The change could not be applied.")
                    + (mainSwapped ? " " + out + " is still the new main monitor." : "");
                readProc.running = true;
            }
        }
    }

    Process {
        id: keepProc
        property string out: ""
        command: ["sh", page.helper, "keep", out]
    }

    Process {
        id: revertProc
        property string out: ""
        command: ["sh", page.helper, "revert", out]
        onExited: readProc.running = true
    }

    Process {
        id: xrandrProc
        property string out: ""
        command: ["xrandr", "--output", out, "--primary"]
    }

    Timer {
        id: countTimer
        interval: 1000
        repeat: true
        onTriggered: {
            page.countdown -= 1;
            if (page.countdown <= 0)
                page.revert("Reverted. The change was not kept in time.");
        }
    }

    FileView {
        id: monitorsFile
        path: page.monitorsPath
        blockLoading: true
        printErrors: false
    }

    Writer {
        id: writer
        path: page.monitorsPath
        onFailed: page.note = "The mode is live, but writing monitors.lua failed."
    }

    /** Atomic writer that keeps one write in flight, so a quick second edit can never land before the first. */
    component Writer: FileView {
        property string queued: ""
        property bool busy: false
        property bool more: false
        signal written()
        signal failed()
        preload: false
        atomicWrites: true
        printErrors: false
        function put(t) {
            if (busy) {
                queued = t;
                more = true;
                return;
            }
            busy = true;
            setText(t);
        }
        function settle() {
            busy = false;
            if (more) {
                more = false;
                put(queued);
            } else {
                written();
            }
        }
        onSaved: Qt.callLater(settle)
        onSaveFailed: {
            failed();
            Qt.callLater(settle);
        }
    }

    AppGroup {
        title: "Monitors"
        hint: "Undo does not cover this page; an unkept change reverts on its own"
        enabled: !page.locked

        AppRow {
            label: "Arrangement"
            sub: page.liveScreens.length > 1 ? "Drag a screen anywhere along another; it snaps flush. Click one to edit it below"
                : "Click the screen to edit it below"
            key: "display.map"
            block: true

            Rectangle {
                id: mapArea
                readonly property real pad: 18 * page.s
                readonly property real maxH: 170 * page.s
                width: parent.width
                height: (page.loaded ? Math.max(60 * page.s, page.mapLayout.h) : 60 * page.s) + 2 * pad
                radius: 12 * page.s
                color: Theme.frameBg
                border.width: 1
                border.color: Theme.hairSoft
                Behavior on height { enabled: !Motion.calm; NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }

                Text {
                    anchors.centerIn: parent
                    visible: page.loaded && page.liveScreens.length === 0
                    text: "No screens reported by Hyprland"
                    color: Theme.textFaint
                    font.family: Theme.font
                    font.pixelSize: 12 * page.s
                }

                Repeater {
                    model: page.monitors.map(m => m.name)

                    Rectangle {
                        id: tile
                        required property string modelData

                        readonly property var r: page.mapLayout.byName[modelData] || null
                        readonly property bool sel: modelData === page.selName
                        readonly property bool isMain: modelData === page.mainName
                        readonly property bool moved: sel && page.draft !== null && page.base !== null
                            && (page.draft.x !== page.base.x || page.draft.y !== page.base.y)
                        property real dx: 0
                        property real dy: 0

                        visible: r !== null
                        x: (r ? r.x : 0) + 2 * page.s + dx
                        y: mapArea.pad + (r ? r.y : 0) + 2 * page.s + dy
                        width: Math.max(4, (r ? r.w : 0) - 4 * page.s)
                        height: Math.max(4, (r ? r.h : 0) - 4 * page.s)
                        z: tileArea.pressed ? 10 : (sel ? 5 : 0)
                        radius: 9 * page.s
                        color: sel ? Qt.alpha(Theme.onGlow, 0.12) : (tileArea.containsMouse ? Theme.cardTop : Theme.tileBg)
                        border.width: sel ? Math.max(1, 1.5 * page.s) : 1
                        border.color: moved ? Theme.vermLit : (sel ? Qt.alpha(Theme.vermLit, 0.8) : Theme.hair)
                        scale: tileArea.pressed && !Motion.calm ? 0.98 : 1

                        Behavior on x { enabled: !tileArea.pressed && !Motion.calm; NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }
                        Behavior on y { enabled: !tileArea.pressed && !Motion.calm; NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }
                        Behavior on width { enabled: !Motion.calm; NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }
                        Behavior on height { enabled: !Motion.calm; NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }
                        Behavior on color { ColorAnimation { duration: 140 } }
                        Behavior on scale { NumberAnimation { duration: 100; easing.type: Easing.OutCubic } }

                        Column {
                            anchors.centerIn: parent
                            width: parent.width - 12 * page.s
                            spacing: 3 * page.s

                            Text {
                                width: parent.width
                                horizontalAlignment: Text.AlignHCenter
                                text: tile.modelData
                                color: Theme.cream
                                elide: Text.ElideRight
                                font.family: Theme.font
                                font.pixelSize: 12.5 * page.s
                                font.weight: Font.DemiBold
                            }
                            Text {
                                width: parent.width
                                horizontalAlignment: Text.AlignHCenter
                                visible: tile.height > 96 * page.s && tile.width > 70 * page.s && tile.r !== null
                                text: tile.r ? tile.r.mode + "\n" + tile.r.hz + " Hz" + (tile.r.turned ? " · portrait" : "") : ""
                                color: Theme.textFaint
                                wrapMode: Text.WordWrap
                                maximumLineCount: 3
                                elide: Text.ElideRight
                                font.family: Theme.font
                                font.pixelSize: 11 * page.s
                                font.features: { "tnum": 1 }
                            }
                            Text {
                                width: parent.width
                                horizontalAlignment: Text.AlignHCenter
                                visible: tile.isMain
                                text: "Main"
                                color: Theme.vermLit
                                font.family: Theme.font
                                font.pixelSize: 11 * page.s
                                font.weight: Font.Medium
                            }
                        }

                        /** Drag deltas ride on the layout position, so the snap animation plays when they reset on release. */
                        MouseArea {
                            id: tileArea
                            anchors.fill: parent
                            hoverEnabled: true
                            preventStealing: true
                            cursorShape: pressed ? Qt.ClosedHandCursor : (page.liveScreens.length >= 2 ? Qt.OpenHandCursor : Qt.PointingHandCursor)
                            property real sx: 0
                            property real sy: 0
                            onPressed: (mouse) => {
                                page.selName = tile.modelData;
                                sx = mouse.x;
                                sy = mouse.y;
                            }
                            onPositionChanged: (mouse) => {
                                if (!pressed || page.liveScreens.length < 2)
                                    return;
                                tile.dx += mouse.x - sx;
                                tile.dy += mouse.y - sy;
                            }
                            onReleased: {
                                if (Math.abs(tile.dx) + Math.abs(tile.dy) > 4 * page.s)
                                    page.dropTile(tile.modelData, tile.x - 2 * page.s, tile.y - mapArea.pad - 2 * page.s);
                                tile.dx = 0;
                                tile.dy = 0;
                            }
                            onCanceled: {
                                tile.dx = 0;
                                tile.dy = 0;
                            }
                        }
                    }
                }
            }
        }

        AppRow {
            label: "Monitor"
            sub: page.selMon && page.selMon.description ? page.selMon.description : "The screen the settings below change"
            key: "display.monitor"
            visible: page.monitors.length > 1
            AppSeg {
                small: true
                options: page.monitors.map(m => ({ label: m.name + (m.disabled ? " (off)" : ""), value: m.name }))
                value: page.selName
                onPicked: (v) => page.selName = v
            }
        }
    }

    AppGroup {
        title: page.selMon ? page.selMon.name + (page.selIsMain ? " · main monitor" : "") : "Selected monitor"
        visible: page.draft !== null
        enabled: !page.locked

        AppRow {
            label: "Enabled"
            sub: page.draft && page.draft.disabled ? "Off: no picture, workspaces move to the other screen"
                : (page.canLeaveDesktop ? "Turn it off without unplugging it" : "The only screen showing the desktop stays on")
            key: "display.enabled"
            visible: page.monitors.length > 1
            enabled: page.draft !== null && (page.draft.disabled || page.canLeaveDesktop)
            opacity: enabled ? 1 : 0.5
            AppToggle {
                checked: page.draft !== null && !page.draft.disabled
                onToggled: (on) => page.setDraft({ disabled: !on })
            }
        }
        AppRow {
            label: "Resolution"
            sub: page.nativeRes ? "The screen's own is " + page.nativeRes.w + " × " + page.nativeRes.h : ""
            key: "display.resolution"
            visible: page.draft !== null && !page.draft.disabled
            AppSelect {
                minWidth: 150
                options: page.resolutions.map(r => ({ label: r.w + " × " + r.h, value: r.key }))
                value: page.draft ? page.draft.w + "x" + page.draft.h : ""
                onPicked: (v) => page.pickRes(v)
            }
        }
        AppRow {
            label: "Refresh rate"
            sub: "Higher is smoother"
            key: "display.refresh"
            visible: page.draft !== null && !page.draft.disabled
            AppSelect {
                minWidth: 150
                options: page.rates.map(hz => ({ label: hz + " Hz", value: hz }))
                value: page.draft ? page.draft.hz : 0
                onPicked: (v) => page.pickRate(v)
            }
        }
        AppRow {
            label: "Scale"
            sub: page.draft ? "Things look as big as on a " + Mon.logicalSize(page.draft.w, page.draft.h, page.draft.scale, 0).w
                + " × " + Mon.logicalSize(page.draft.w, page.draft.h, page.draft.scale, 0).h + " screen" : ""
            key: "display.scale"
            visible: page.draft !== null && !page.draft.disabled
            AppSeg {
                small: true
                options: page.scaleOptions
                value: page.draft ? page.draft.scale : 1
                onPicked: (v) => page.setDraft({ scale: v })
            }
        }
        AppRow {
            label: "Rotation"
            sub: "Turn the picture to match a screen on its side"
            key: "display.rotation"
            visible: page.draft !== null && !page.draft.disabled
            AppSelect {
                minWidth: 150
                options: page.transformOptions
                value: page.draft ? page.draft.transform : 0
                onPicked: (v) => page.setDraft({ transform: v })
            }
        }
        AppRow {
            label: "Main monitor"
            sub: page.selIsMain ? "Workspace 1 and its neighbours live here" : "Moves workspace 1 and its neighbours here"
            key: "display.main"
            enabled: !page.selIsMain && page.liveScreens.length > 1 && page.draft !== null && !page.draft.disabled && !page.draft.mirror
            opacity: enabled || page.selIsMain ? 1 : 0.5
            clickable: enabled
            onClicked: page.pendingMain = !page.pendingMain
            AppToggle {
                checked: page.selIsMain || page.pendingMain
                onToggled: (on) => page.pendingMain = on
            }
        }

        advanced: [
            AppRow {
                label: "Mirror"
                sub: page.canLeaveDesktop || (page.draft && page.draft.mirror) ? "Show another screen's picture here instead of its own desktop"
                    : "Needs another screen showing the desktop"
                key: "display.mirror"
                enabled: page.draft !== null && (page.canLeaveDesktop || page.draft.mirror !== null)
                opacity: enabled ? 1 : 0.5
                AppSelect {
                    minWidth: 150
                    options: page.mirrorOptions
                    value: page.draft ? page.draft.mirror : null
                    onPicked: (v) => page.setDraft({ mirror: v })
                }
            }
        ]
    }

    AppGroup {
        title: "Colour"
        hint: page.selMon ? (page.selMon.hdrCapable ? "This screen supports HDR" : "This screen does not report HDR support") : ""
        visible: page.draft !== null && !page.draft.disabled
        enabled: !page.locked

        AppRow {
            label: "Bit depth"
            sub: page.selMon ? "Running at " + (page.selMon.tenBit ? "10-bit" : "8-bit") + " now. 10-bit has smoother gradients" : ""
            key: "display.bitdepth"
            AppSeg {
                small: true
                options: [{ label: "Auto", value: null }, { label: "8-bit", value: 8 }, { label: "10-bit", value: 10 }]
                value: page.draft ? page.draft.bitdepth : null
                onPicked: (v) => page.setDraft({ bitdepth: v })
            }
        }
        AppRow {
            label: "Colour mode"
            sub: page.hdrOn ? "HDR on. Pick 10-bit above for the best result" : "The colour space the screen is driven in"
            key: "display.color"
            AppSelect {
                minWidth: 170
                options: page.cmOptions
                value: page.draft ? page.draft.cm : null
                onPicked: (v) => page.pickCm(v)
            }
        }
        AppRow {
            label: "Adaptive sync"
            sub: "VRR matches the refresh rate to the game's frame rate"
            key: "display.vrr"
            visible: page.selMon !== null && page.selMon.vrrCapable
            AppSelect {
                minWidth: 150
                options: page.vrrOptions
                value: page.draft ? page.draft.vrr : null
                onPicked: (v) => page.setDraft({ vrr: v })
            }
        }
    }

    AppGroup {
        title: "HDR"
        hint: "Only used while the colour mode is HDR"
        visible: page.hdrOn && page.draft !== null && !page.draft.disabled
        enabled: !page.locked

        AppRow {
            label: "SDR brightness"
            sub: "How bright normal content looks while HDR is on"
            key: "display.sdrBrightness"
                        AppSlider {
                from: 0; to: 2; step: 0.05
                value: page.draft && page.draft.sdrbrightness !== null ? page.draft.sdrbrightness : (page.selMon ? page.selMon.sdrBrightness : 1)
                onMoved: (v) => page.setDraft({ sdrbrightness: Math.round(v * 100) / 100 })
            }
        }
        AppRow {
            label: "SDR saturation"
            sub: "How vivid normal content looks while HDR is on"
            key: "display.sdrSaturation"
                        AppSlider {
                from: 0; to: 2; step: 0.05
                value: page.draft && page.draft.sdrsaturation !== null ? page.draft.sdrsaturation : (page.selMon ? page.selMon.sdrSaturation : 1)
                onMoved: (v) => page.setDraft({ sdrsaturation: Math.round(v * 100) / 100 })
            }
        }

        advanced: [
            AppRow {
                id: lumAuto
                label: "Luminance from the screen"
                sub: "Off lets you set the brightness range below by hand"
                key: "display.luminance"
                                readonly property bool auto: page.draft !== null && page.draft.sdr_min_luminance === null && page.draft.sdr_max_luminance === null
                    && page.draft.min_luminance === null && page.draft.max_luminance === null && page.draft.max_avg_luminance === null
                AppToggle {
                    checked: lumAuto.auto
                    onToggled: (on) => page.setDraft(on
                        ? { sdr_min_luminance: null, sdr_max_luminance: null, min_luminance: null, max_luminance: null, max_avg_luminance: null }
                        : { sdr_min_luminance: page.selMon.sdrMinLuminance, sdr_max_luminance: page.selMon.sdrMaxLuminance,
                            min_luminance: 0, max_luminance: 800, max_avg_luminance: 500 })
                }
            },
            AppRow {
                label: "SDR black level"
                key: "display.luminance"
                visible: page.hdrOn && page.draft !== null && page.draft.sdr_min_luminance !== null
                AppSlider {
                    from: 0; to: 1; step: 0.05; unit: " nits"
                    value: page.draft && page.draft.sdr_min_luminance !== null ? page.draft.sdr_min_luminance : 0
                    onMoved: (v) => page.setDraft({ sdr_min_luminance: Math.round(v * 100) / 100 })
                }
            },
            AppRow {
                label: "SDR peak"
                key: "display.luminance"
                visible: page.hdrOn && page.draft !== null && page.draft.sdr_max_luminance !== null
                AppSlider {
                    from: 0; to: 2000; step: 10; unit: " nits"
                    value: page.draft && page.draft.sdr_max_luminance !== null ? page.draft.sdr_max_luminance : 0
                    onMoved: (v) => page.setDraft({ sdr_max_luminance: Math.round(v / 10) * 10 })
                }
            },
            AppRow {
                label: "HDR black level"
                key: "display.luminance"
                visible: page.hdrOn && page.draft !== null && page.draft.min_luminance !== null
                AppSlider {
                    from: 0; to: 1; step: 0.05; unit: " nits"
                    value: page.draft && page.draft.min_luminance !== null ? page.draft.min_luminance : 0
                    onMoved: (v) => page.setDraft({ min_luminance: Math.round(v * 100) / 100 })
                }
            },
            AppRow {
                label: "HDR peak"
                key: "display.luminance"
                visible: page.hdrOn && page.draft !== null && page.draft.max_luminance !== null
                AppSlider {
                    from: 0; to: 2000; step: 10; unit: " nits"
                    value: page.draft && page.draft.max_luminance !== null ? page.draft.max_luminance : 0
                    onMoved: (v) => page.setDraft({ max_luminance: Math.round(v / 10) * 10 })
                }
            },
            AppRow {
                label: "HDR average peak"
                key: "display.luminance"
                visible: page.hdrOn && page.draft !== null && page.draft.max_avg_luminance !== null
                AppSlider {
                    from: 0; to: 2000; step: 10; unit: " nits"
                    value: page.draft && page.draft.max_avg_luminance !== null ? page.draft.max_avg_luminance : 0
                    onMoved: (v) => page.setDraft({ max_avg_luminance: Math.round(v / 10) * 10 })
                }
            }
        ]
    }

    AppGroup {
        visible: page.draft !== null

        AppRow {
            key: "display.apply"
            block: true

            Column {
                width: parent.width
                spacing: 10 * page.s

                Item {
                    width: parent.width
                    height: Math.max(applyText.implicitHeight, 30 * page.s)

                    Column {
                        id: applyText
                        anchors.left: parent.left
                        anchors.right: buttons.left
                        anchors.rightMargin: 16 * page.s
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2 * page.s

                        Text {
                            width: parent.width
                            text: page.locked ? "Keep these settings?"
                                : (page.applyReady ? "Changed: " + page.changes.join(", ") : "Everything shown is live")
                            color: Theme.cream
                            elide: Text.ElideRight
                            font.family: Theme.font
                            font.pixelSize: 13 * page.s
                            font.weight: Font.Medium
                        }
                        Text {
                            width: parent.width
                            text: page.locked ? "Reverting in " + page.countdown + " s"
                                : (page.dirty ? "Reverts after 12 s unless you keep it" : "Change something above, then apply")
                            color: Theme.textFaint
                            wrapMode: Text.WordWrap
                            font.family: Theme.font
                            font.pixelSize: 11.5 * page.s
                            font.features: { "tnum": 1 }
                        }
                    }

                    Row {
                        id: buttons
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8 * page.s

                        AppButton {
                            visible: !page.locked && page.applyReady
                            kind: "ghost"
                            text: "Reset"
                            onClicked: page.syncToCurrent()
                        }
                        AppButton {
                            visible: page.locked
                            text: "Revert"
                            onClicked: page.revert()
                        }
                        AppButton {
                            visible: page.locked
                            kind: "primary"
                            enabled: !applyProc.running
                            text: "Keep"
                            onClicked: page.keep()
                        }
                        AppButton {
                            visible: !page.locked
                            kind: page.applyReady ? "primary" : "secondary"
                            enabled: page.applyReady && !applyProc.running
                            text: "Apply"
                            onClicked: page.apply()
                        }
                    }
                }

                Rectangle {
                    width: parent.width
                    height: 3 * page.s
                    radius: height / 2
                    visible: page.locked
                    color: Theme.hair

                    Rectangle {
                        height: parent.height
                        radius: parent.radius
                        width: parent.width * page.countdown / 12
                        color: Theme.vermLit
                        Behavior on width { enabled: !Motion.calm; NumberAnimation { duration: 1000 } }
                    }
                }

                Text {
                    width: parent.width
                    visible: page.note.length > 0 && !page.locked
                    text: page.note
                    color: Theme.textFaint
                    wrapMode: Text.WordWrap
                    font.family: Theme.font
                    font.pixelSize: 11.5 * page.s
                }
            }
        }
    }
}
