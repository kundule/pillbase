import QtQuick
import Quickshell
import Quickshell.Io
import ".."
import "../Singletons"
import "app.js" as App

/**
 * Wallpaper: four tabs. Pick applies a wallpaper to a monitor from a thumbnail grid; Cycling swaps wallpapers from a
 * picked pool on a timer (WallCycle); Live holds sound, performance and each live scene's own options; Workshop
 * browses and subscribes to Steam Workshop wallpapers through the Workshop singleton (ricelin-steam helper).
 *
 * Live wallpaper: sound and performance for Wallpaper Engine scenes and video wallpapers, plus each scene's own options
 * (the sidebar the Windows app shows), read from its project.json. Every change respawns only the monitor it touches.
 */
AppPage {
    id: page
    pageId: "wallpaper"
    /** Everything of Wallpaper Engine's shows only while its switch in the Live tab is on */
    tabs: ["Pick", "Cycling", "Live"].concat(WallEngine.enabled ? ["Workshop"] : [])
    onTabsChanged: if (tabs.indexOf(currentTab) < 0) currentTab = "Live"

    /** With Wallpaper Engine off, a search for one of its settings lands on the switch that brings them back */
    function reveal(key) {
        const row = rowMap[key];
        if (!row)
            return false;
        const g = row.group;
        if (!WallEngine.enabled && g && (g.tab === "Workshop" || g === perfGroup))
            return key !== "livewall.engine" && reveal("livewall.engine");
        if (g && g.tab.length > 0 && g.tab !== currentTab)
            currentTab = g.tab;
        if (g && row.advanced && !g.showMore)
            g.expandNow();
        if (App.shell)
            App.shell.scrollToItem(row.visible || !g ? row : g, row.visible);
        return true;
    }

    /**
     * Pick tab's Manage panel: the entry being managed, its Workshop id (Workshop items only), whether Steam has it
     * subscribed ("checking", "yes", "no", "unknown" when Steam is not available), installed presets that need it,
     * and whether the remove button is armed (it asks twice).
     */
    property var mEntry: null
    readonly property string mId: {
        if (!mEntry || mEntry.we !== true)
            return "";
        const m = /\/431960\/([0-9]+)\/[^\/]*$/.exec(mEntry.path);
        return m ? m[1] : "";
    }
    property string mSub: ""
    property var mDependents: []
    property bool mArmed: false
    property bool mBusy: false
    /** monitors the managed wallpaper is on now */
    readonly property var mOnScreen: {
        if (!mEntry)
            return [];
        const out = [];
        for (const mon in WallCycle.current)
            if (WallCycle.current[mon] === mEntry.path)
                out.push(mon);
        return out;
    }
    readonly property bool mBlocked: mOnScreen.length > 0 || mDependents.length > 0

    function manage(entry) {
        mEntry = entry;
        mArmed = false;
        mBusy = false;
        mDependents = [];
        mSub = "";
        if (mId.length > 0) {
            mSub = "checking";
            const id = mId;
            Workshop.checkItem(id, (ok, sub) => {
                if (page.mId === id)
                    page.mSub = !ok ? "unknown" : sub ? "yes" : "no";
            });
            depProc.root = entry.path.replace(/\/[0-9]+\/[^\/]*$/, "");
            depProc.target = id;
            depProc.running = false;
            depProc.running = true;
        }
        if (App.shell)
            Qt.callLater(() => App.shell.scrollToItem(manageRow, true));
    }

    function mKind(e) {
        if (!e)
            return "";
        if (e.we === true)
            return e.kind === "video" ? "Video" : e.kind === "web" ? "Web" : "Scene";
        return /\.(mp4|webm|mkv|mov)$/i.test(e.path) ? "Video" : "Image";
    }

    function mRemove() {
        if (!mArmed) {
            mArmed = true;
            mDisarm.restart();
            return;
        }
        mArmed = false;
        const e = mEntry;
        const name = e.name;
        const done = () => {
            WallCycle.setInPool(e.path, false);
            if (page.mEntry === e)
                page.mEntry = null;
        };
        if (e.we !== true) {
            Walls.trash(e.path);
            done();
            App.toast(name + " moved to the trash");
        } else if (mSub === "yes") {
            mBusy = true;
            Workshop.unsubscribeHeld(mId, (ok, msg) => {
                page.mBusy = false;
                if (ok)
                    done();
                App.toast(ok ? "Unsubscribed from " + name + "; Steam removes its files" : "Unsubscribe failed: " + msg, ok ? "" : "error");
            });
        } else if (Walls.trashWorkshop(e.path)) {
            done();
            App.toast(name + " moved to the trash");
        } else {
            App.toast("Can't remove that folder from here", "error");
        }
    }


    Timer {
        id: mDisarm
        interval: 4000
        onTriggered: page.mArmed = false
    }

    /** Installed presets whose project.json "dependency" is the managed item */
    Process {
        id: depProc
        property string root: ""
        property string target: ""
        command: ["sh", "-c", "for f in \"$1\"/*/project.json; do jq -r --arg f \"$f\" 'select(.dependency != null) | [$f, (.dependency|tostring), (.title // \"\")] | @tsv' \"$f\" 2>/dev/null; done", "_", root]
        stdout: StdioCollector {
            onStreamFinished: {
                const out = [];
                for (const line of this.text.split("\n")) {
                    const f = line.split("\t");
                    if (f.length >= 3 && f[1] === depProc.target)
                        out.push(f[2].length > 0 ? f[2] : f[0]);
                }
                if (page.mId === depProc.target)
                    page.mDependents = out;
            }
        }
    }

    /** The Workshop tab keeps a helper session open while it shows (Workshop.hold/release) */
    readonly property bool wsActive: currentTab === "Workshop"
    property bool wsHolding: false
    /** The Workshop item open in the detail panel */
    property var wsSelected: null
    property bool wsMoreText: false
    /** Unsubscribe asks twice: the first click arms it for a few seconds */
    property bool wsArmed: false

    onWsActiveChanged: wsSync()
    Component.onCompleted: wsSync()
    Component.onDestruction: if (wsHolding) Workshop.release()

    function wsSync() {
        if (wsActive && !wsHolding) {
            wsHolding = true;
            Workshop.hold();
        } else if (!wsActive && wsHolding) {
            wsHolding = false;
            Workshop.release();
        }
    }

    function wsSelect(item) {
        wsSelected = item;
        wsMoreText = false;
        wsArmed = false;
        Workshop.loadRequired(item);
        if (App.shell)
            Qt.callLater(() => App.shell.scrollToItem(wsDetail, true));
    }

    /** 3556040 -> "3.6M" */
    function wsCount(n) {
        n = Number(n) || 0;
        if (n >= 1e6)
            return (n / 1e6).toFixed(n >= 1e7 ? 0 : 1) + "M";
        if (n >= 1e3)
            return (n / 1e3).toFixed(n >= 1e4 ? 0 : 1) + "k";
        return String(n);
    }

    function wsSize(bytes) {
        const mb = (Number(bytes) || 0) / 1048576;
        return mb >= 1024 ? (mb / 1024).toFixed(1) + " GB" : (mb >= 10 ? Math.round(mb) : mb.toFixed(1)) + " MB";
    }

    function wsType(item) {
        const t = String(item.tags || "").split(", ");
        return t.indexOf("Preset") >= 0 ? "Preset" : t.indexOf("Scene") >= 0 ? "Scene" : t.indexOf("Video") >= 0 ? "Video"
            : t.indexOf("Web") >= 0 ? "Web" : "";
    }

    /** Workshop descriptions are BBCode: keep the text, drop the markup */
    function wsPlain(text) {
        return String(text || "").replace(/\[url=[^\]]*\]/gi, "").replace(/\[\/?[a-z0-9*]+(=[^\]]*)?\]/gi, "")
            .replace(/\r/g, "").replace(/\n{3,}/g, "\n\n").trim();
    }

    function wsDate(seconds) {
        return seconds > 0 ? new Date(seconds * 1000).toLocaleDateString(Qt.locale(), Locale.ShortFormat) : "";
    }

    /** The Pick entry of an installed item (its project.json or video file), once Walls has rescanned */
    function wsEntry(id) {
        const folder = Workshop.installed[id];
        if (!folder)
            return null;
        return Walls.entries.find(e => e.path.indexOf(folder + "/") === 0) || null;
    }


    Timer {
        id: wsDisarm
        interval: 4000
        onTriggered: page.wsArmed = false
    }

    /** Thumbnail filter per tab: "all", "images" (pictures) or "live" (videos and Wallpaper Engine) */
    property string pickFilter: "all"
    property string cycleFilter: "all"
    /** Monitor the Pick tab applies to; "" means every monitor */
    property string pickOutput: Quickshell.screens.length > 0 ? Quickshell.screens[0].name : ""

    function isLive(e) {
        return e.we === true || /\.(mp4|webm|mkv|mov)$/i.test(e.path);
    }

    function filtered(filter) {
        return Walls.entries.filter(e => filter === "all" || (filter === "live") === page.isLive(e));
    }

    function reset() {
        WallEngine.resetGlobals();
        Flags.wallCycle = false;
        Flags.wallCycleMinutes = 30;
        Flags.wallCycleMode = "each";
    }

    /** "<b>Clock</b> size<br>" reads "Clock size"; Wallpaper Engine's own ui_ keys get a plain name. */
    function cleanText(t, key) {
        let s = String(t || "");
        if (s.indexOf("ui_") === 0) {
            const known = { ui_browse_properties_scheme_color: "Colour scheme" };
            s = known[s] || key;
        }
        s = s.replace(/<br\s*\/?>/gi, " ").replace(/<[^>]*>/g, "")
            .replace(/&nbsp;/g, " ").replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, "\"")
            .replace(/\s+/g, " ").trim();
        return s.length > 0 ? s : key;
    }

    function asBool(v) {
        return v === true || v === 1 || v === "1" || v === "true";
    }

    /** Wallpaper Engine colours are "r g b" floats in 0..1 (a few old items use 0..255). */
    function toHex(v) {
        const p = String(v || "").trim().split(/[\s,]+/).map(Number);
        if (p.length < 3 || p.some(isNaN))
            return "#ffffff";
        const big = p[0] > 1 || p[1] > 1 || p[2] > 1;
        const h = x => ("0" + Math.max(0, Math.min(255, Math.round(big ? x : x * 255))).toString(16)).slice(-2);
        return "#" + h(p[0]) + h(p[1]) + h(p[2]);
    }

    function fromHex(hex) {
        const m = /^#?([0-9a-f]{6})$/i.exec(String(hex).trim());
        if (!m)
            return null;
        const n = parseInt(m[1], 16);
        const f = x => (x / 255).toFixed(5).replace(/0+$/, "").replace(/\.$/, "");
        return f((n >> 16) & 255) + " " + f((n >> 8) & 255) + " " + f(n & 255);
    }

    /**
     * Visibility conditions like "bgaudiobars.value==1 || clock.value == true". Only comparisons of option values,
     * literals and && || ! are evaluated; anything else in a Workshop file shows the option instead of running it.
     */
    function condOk(cond, values) {
        if (!cond || String(cond).trim().length === 0)
            return true;
        const lit = String(cond).replace(/([A-Za-z_][A-Za-z0-9_]*)\.value\b/g, (m, name) => {
            const v = values[name];
            return v === undefined ? "undefined" : JSON.stringify(v);
        });
        const safe = /^(\s|-?\d+(\.\d+)?|"[^"\\]*"|true|false|undefined|===?|!==?|<=|>=|<|>|&&|\|\||!|\(|\))*$/;
        if (!safe.test(lit))
            return true;
        try {
            return !!(new Function("return (" + lit + ");"))();
        } catch (e) {
            return true;
        }
    }

    AppGroup {
        tab: "Pick"
        title: "Pick a wallpaper"
        hint: (page.pickOutput.length > 0 ? "Click one to show it on " + page.pickOutput : "Click one to show it on every monitor")
            + " · right-click to remove"

        AppRow {
            label: "Monitor"
            sub: "Where a click puts the wallpaper"
            key: "wallpaper.output"

            AppSeg {
                s: page.s
                options: Quickshell.screens.map(sc => ({ label: sc.name, value: sc.name })).concat([{ label: "All", value: "" }])
                value: page.pickOutput
                onPicked: (v) => page.pickOutput = v
            }
        }

        AppRow {
            label: "Show"
            sub: "Live is videos and Wallpaper Engine scenes"
            key: "wallpaper.filter"

            AppSeg {
                s: page.s
                options: [{ label: "All", value: "all" }, { label: "Images", value: "images" }, { label: "Live", value: "live" }]
                value: page.pickFilter
                onPicked: (v) => page.pickFilter = v
            }
        }

        AppRow {
            id: manageRow
            block: true
            key: "wallpaper.manage"
            visible: page.mEntry !== null

            Item {
                width: parent ? parent.width : 0
                implicitHeight: mCol.implicitHeight + 16 * page.s

                Rectangle {
                    anchors.fill: parent
                    radius: 10 * page.s
                    color: Theme.frameBg
                    border.width: 1
                    border.color: Theme.frameBorder
                }

                Row {
                    x: 12 * page.s
                    y: 8 * page.s
                    width: parent.width - 24 * page.s
                    spacing: 14 * page.s

                    Rectangle {
                        width: 128 * page.s
                        height: width * 9 / 16
                        radius: 6 * page.s
                        color: Theme.tileBg
                        clip: true
                        Image {
                            anchors.fill: parent
                            source: page.mEntry && page.mEntry.thumb ? "file://" + page.mEntry.thumb : ""
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                        }
                    }

                    Column {
                        id: mCol
                        width: parent.width - 142 * page.s
                        spacing: 6 * page.s

                        Text {
                            width: parent.width
                            elide: Text.ElideRight
                            text: page.mEntry ? page.mEntry.name : ""
                            textFormat: Text.PlainText
                            color: Theme.cream
                            font.family: Theme.font
                            font.pixelSize: 13.5 * page.s
                            font.weight: Font.DemiBold
                        }

                        Text {
                            width: parent.width
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                            text: {
                                if (!page.mEntry)
                                    return "";
                                const kind = page.mKind(page.mEntry);
                                if (page.mId.length === 0)
                                    return kind + (page.mEntry.we === true ? " · Wallpaper Engine project" : " · in your wallpaper folder");
                                const st = page.mSub === "checking" ? "checking Steam..."
                                    : page.mSub === "yes" ? "subscribed on Steam"
                                    : page.mSub === "no" ? "not subscribed: files left on disk"
                                    : "Steam is not available";
                                return kind + " · Workshop " + page.mId + " · " + st;
                            }
                            color: Theme.subtle
                            font.family: Theme.font
                            font.pixelSize: 12 * page.s
                        }

                        Text {
                            visible: text.length > 0
                            width: parent.width
                            wrapMode: Text.Wrap
                            text: page.mOnScreen.length > 0
                                ? "On " + page.mOnScreen.join(" and ") + " now: show something else there before removing it."
                                : page.mDependents.length > 0
                                ? "Needed by " + page.mDependents.join(", ") + ": remove " + (page.mDependents.length > 1 ? "those" : "that") + " first."
                                : page.mSub === "unknown"
                                ? "Steam isn't running, so this can only delete the files. While you're still subscribed, Steam downloads it again."
                                : ""
                            color: page.mBlocked ? Theme.cream : Theme.textFaint
                            font.family: Theme.font
                            font.pixelSize: 12 * page.s
                        }

                        Flow {
                            width: parent.width
                            spacing: 8 * page.s

                            AppButton {
                                kind: "danger"
                                small: true
                                icon: "trash"
                                enabled: !page.mBlocked && !page.mBusy && page.mSub !== "checking"
                                text: {
                                    const what = page.mId.length === 0 ? "Move to trash" : page.mSub === "yes" ? "Unsubscribe" : "Delete files";
                                    return page.mBusy ? "Working..." : page.mArmed ? "Click again: " + what.toLowerCase() : what;
                                }
                                onClicked: page.mRemove()
                            }
                            AppButton {
                                visible: page.mSub === "unknown"
                                small: true
                                text: "Start Steam"
                                onClicked: {
                                    Workshop.startSteam();
                                    App.toast("Starting Steam; open this again in a moment");
                                }
                            }
                            AppButton {
                                visible: page.mId.length > 0
                                small: true
                                kind: "ghost"
                                text: "Open in Steam"
                                onClicked: Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "xdg-open", "steam://url/CommunityFilePage/" + page.mId])
                            }
                            AppButton {
                                small: true
                                kind: "ghost"
                                text: "Show folder"
                                onClicked: Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "xdg-open", "file://" + page.mEntry.path.replace(/\/[^\/]*$/, "")])
                            }
                            AppButton {
                                small: true
                                kind: "ghost"
                                icon: "close"
                                text: "Close"
                                onClicked: page.mEntry = null
                            }
                        }
                    }
                }
            }
        }

        AppRow {
            block: true
            key: "wallpaper.grid"

            WallGrid {
                items: page.filtered(page.pickFilter)
                dimOff: false
                manageable: true
                managed: page.mEntry ? page.mEntry.path : ""
                onManage: (entry) => page.manage(entry)
                isOn: (path) => page.pickOutput.length > 0
                    ? WallCycle.current[page.pickOutput] === path
                    : Object.values(WallCycle.current).indexOf(path) >= 0
                onActivated: (entry, on) => Walls.apply(entry.path, page.pickOutput)
            }
        }
    }

    AppGroup {
        tab: "Cycling"
        title: "Cycling"

        AppRow {
            label: "Cycle wallpapers"
            sub: WallCycle.poolSize > 0 ? "Swap to a random pick from the pool below on a timer"
                                        : "Pick some wallpapers for the pool below first"
            key: "wallcycle.enabled"

            AppToggle {
                s: page.s
                checked: Flags.wallCycle
                onToggled: (on) => Flags.wallCycle = on
            }
        }

        AppRow {
            label: "Every"
            sub: "Minutes between swaps"
            key: "wallcycle.minutes"

            AppSlider {
                s: page.s
                from: 1
                to: 240
                step: 1
                unit: "min"
                value: Flags.wallCycleMinutes
                onMoved: (v) => Flags.wallCycleMinutes = v
                onCommitted: (v) => Flags.wallCycleMinutes = v
            }
        }

        AppRow {
            label: "Monitors"
            sub: "Each monitor gets its own pick, or one wallpaper on all"
            key: "wallcycle.mode"

            AppSeg {
                s: page.s
                options: [{ label: "Each its own", value: "each" }, { label: "Same on all", value: "same" }]
                value: Flags.wallCycleMode
                onPicked: (v) => Flags.wallCycleMode = v
            }
        }

        AppRow {
            label: "Next wallpaper"
            sub: "Swap now and restart the timer"
            key: "wallcycle.next"

            AppButton {
                s: page.s
                text: "Next"
                enabled: WallCycle.poolSize > 0
                onClicked: WallCycle.next()
            }
        }
    }

    AppGroup {
        tab: "Cycling"
        title: "Pool"
        hint: WallCycle.poolSize + " selected"

        AppRow {
            label: "Show"
            sub: "Click a wallpaper to add it to the pool or take it out"
            key: "wallcycle.filter"

            AppSeg {
                s: page.s
                options: [{ label: "All", value: "all" }, { label: "Images", value: "images" }, { label: "Live", value: "live" }]
                value: page.cycleFilter
                onPicked: (v) => page.cycleFilter = v
            }
        }

        AppRow {
            label: "Select"
            sub: "Applies to the wallpapers shown"
            key: "wallcycle.select"

            Row {
                spacing: 8 * page.s

                AppButton {
                    s: page.s
                    small: true
                    text: "All"
                    onClicked: {
                        const pool = (Flags.wallCyclePool || []).slice();
                        for (const e of page.filtered(page.cycleFilter))
                            if (pool.indexOf(e.path) < 0)
                                pool.push(e.path);
                        WallCycle.setPool(pool);
                    }
                }
                AppButton {
                    s: page.s
                    small: true
                    text: "None"
                    onClicked: {
                        const drop = page.filtered(page.cycleFilter).map(e => e.path);
                        WallCycle.setPool((Flags.wallCyclePool || []).filter(p => drop.indexOf(p) < 0));
                    }
                }
            }
        }

        AppRow {
            block: true
            key: "wallcycle.pool"

            WallGrid {
                items: page.filtered(page.cycleFilter)
                isOn: (path) => (Flags.wallCyclePool || []).indexOf(path) >= 0
                onActivated: (entry, on) => WallCycle.setInPool(entry.path, !on)
            }
        }
    }

    AppGroup {
        tab: "Live"
        title: "Wallpaper Engine"

        AppRow {
            readonly property string progress: WallEngine.jobText("engine")
            label: "Wallpaper Engine scenes"
            sub: !WallEngine.installed && progress.length > 0 ? progress
                : WallEngine.installed ? "Animated scenes and the Steam Workshop, with Wallpaper Engine from Steam"
                : WallEngine.canInstall ? "Not installed. Shows animated scenes; needs Wallpaper Engine in Steam. About 110 MB to download"
                : "Not installed. Pillbase can only install it on Arch"
            key: "livewall.engine"
            clickable: WallEngine.installed
            onClicked: if (WallEngine.installed) WallEngine.setEnabled(!WallEngine.enabled)

            Row {
                spacing: 8 * page.s

                AppButton {
                    small: true
                    visible: !WallEngine.installed && WallEngine.job.key === "engine" && (WallEngine.job.log || "").length > 0
                        && (WallEngine.jobBusy || WallEngine.job.phase === "failed")
                    text: "Log"
                    onClicked: Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "xdg-open", WallEngine.job.log])
                }
                AppButton {
                    small: true
                    kind: "primary"
                    visible: !WallEngine.installed && WallEngine.canInstall
                    enabled: !WallEngine.jobBusy
                    text: WallEngine.jobBusy && WallEngine.job.key === "engine" ? "Installing..."
                        : WallEngine.job.key === "engine" && WallEngine.job.phase === "failed" ? "Try again" : "Install"
                    onClicked: WallEngine.install("engine")
                }
                AppToggle {
                    visible: WallEngine.installed || (WallEngine.enabled && !WallEngine.canInstall)
                    checked: WallEngine.enabled
                    onToggled: (on) => WallEngine.setEnabled(on)
                }
            }
        }
    }

    AppGroup {
        tab: "Live"
        title: "Sound"

        AppRow {
            label: "Wallpaper sound"
            sub: "Lets live wallpapers play their music and effects"
            key: "livewall.sound"
            clickable: true
            onClicked: WallEngine.toggleSound()
            AppToggle {
                checked: WallEngine.sound
                onToggled: (on) => WallEngine.setGlobal("sound", on)
            }
        }
        AppRow {
            label: "Volume"
            sub: "For every wallpaper without its own volume"
            key: "livewall.volume"
            opacity: WallEngine.sound ? 1 : 0.5
            AppSlider {
                from: 0; to: 100; step: 1; unit: "%"
                value: WallEngine.volume
                onCommitted: (v) => WallEngine.setGlobal("volume", Math.round(v))
            }
        }

        AppRow {
            visible: WallSound.names.length > 1
            label: "Sound from"
            sub: WallEngine.soundFrom === "all" ? "Every screen's wallpaper plays at once" : "Others wait until the main screen's wallpaper is silent"
            key: "livewall.soundfrom"
            opacity: WallEngine.sound ? 1 : 0.5
            AppSeg {
                options: [{ label: "Main screen", value: "main" }, { label: "All screens", value: "all" }]
                value: WallEngine.soundFrom
                onPicked: (v) => WallEngine.setGlobal("soundFrom", v)
            }
        }
        AppRow {
            visible: WallSound.names.length > 1 && WallEngine.soundFrom !== "all"
            label: "Main screen"
            sub: "Its wallpaper is heard first"
            key: "livewall.soundmain"
            opacity: WallEngine.sound ? 1 : 0.5
            AppSeg {
                options: WallSound.names.map(n => ({ label: n, value: n }))
                value: WallSound.main
                onPicked: (v) => WallEngine.setGlobal("soundMain", v)
            }
        }

        advanced: [
            AppRow {
                label: "Keep playing over other audio"
                sub: "Off mutes wallpapers while Spotify, a video or a game plays sound"
                key: "livewall.automute"
                clickable: true
                onClicked: WallEngine.setGlobal("automute", !WallEngine.automute)
                AppToggle {
                    checked: !WallEngine.automute
                    onToggled: (on) => WallEngine.setGlobal("automute", !on)
                }
            }
        ]
    }

    AppGroup {
        id: perfGroup
        tab: "Live"
        visible: page.currentTab === "Live" && WallEngine.enabled
        title: "Performance"
        hint: "Scenes only"

        AppRow {
            label: "Frame rate"
            sub: "Lower saves power and GPU time"
            key: "livewall.fps"
            AppSeg {
                options: [15, 20, 30, 60, 120, 144].concat([15, 20, 30, 60, 120, 144].indexOf(WallEngine.fps) < 0 ? [WallEngine.fps] : [])
                    .sort((a, b) => a - b).map(v => ({ label: String(v), value: v }))
                value: WallEngine.fps
                onPicked: (v) => WallEngine.setGlobal("fps", v)
            }
        }
        AppRow {
            label: "Pause when covered"
            sub: "Stops a scene while windows fill its screen; saves power"
            key: "livewall.pausecovered"
            clickable: true
            onClicked: WallEngine.setGlobal("pauseCovered", !WallEngine.pauseCovered)
            AppToggle {
                checked: WallEngine.pauseCovered
                onToggled: (on) => WallEngine.setGlobal("pauseCovered", on)
            }
        }
        AppRow {
            label: "Close for games"
            sub: "Frees its graphics memory while a game is open, on every screen. Shows a still meanwhile and starts over afterwards"
            key: "livewall.closeforgames"
            clickable: true
            onClicked: WallEngine.setGlobal("closeForGames", !WallEngine.closeForGames)
            AppToggle {
                checked: WallEngine.closeForGames
                onToggled: (on) => WallEngine.setGlobal("closeForGames", on)
            }
        }

        advanced: [
            AppRow {
                label: "Particles"
                sub: "Rain, sparks, petals and other particle effects"
                key: "livewall.particles"
                clickable: true
                onClicked: WallEngine.setGlobal("particles", !WallEngine.particles)
                AppToggle {
                    checked: WallEngine.particles
                    onToggled: (on) => WallEngine.setGlobal("particles", on)
                }
            },
            AppRow {
                label: "Follow the mouse"
                sub: "Scenes that react to the pointer"
                key: "livewall.mouse"
                clickable: true
                onClicked: WallEngine.setGlobal("mouse", !WallEngine.mouse)
                AppToggle {
                    checked: WallEngine.mouse
                    onToggled: (on) => WallEngine.setGlobal("mouse", on)
                }
            },
            AppRow {
                label: "Parallax"
                sub: "Layers that shift as the pointer moves"
                key: "livewall.parallax"
                clickable: true
                onClicked: WallEngine.setGlobal("parallax", !WallEngine.parallax)
                AppToggle {
                    checked: WallEngine.parallax
                    onToggled: (on) => WallEngine.setGlobal("parallax", on)
                }
            }
        ]
    }

    AppGroup {
        tab: "Live"
        title: "On screen now"
        visible: page.currentTab === "Live" && !WallEngine.anyLive

        Text {
            x: 12 * page.s
            width: parent.width - 24 * page.s
            topPadding: 6 * page.s
            bottomPadding: 6 * page.s
            wrapMode: Text.Wrap
            text: "No live wallpaper is showing. Pick a " + (WallEngine.enabled ? "Wallpaper Engine scene or a " : "") + "video in the Pick tab or the wallpaper strip (Super + C), and its options appear here."
            color: Theme.textFaint
            font.family: Theme.font
            font.pixelSize: 12.5 * page.s
        }
    }

    Repeater {
        model: WallEngine.live

        delegate: AppGroup {
            id: wall
            tab: "Live"

            required property var modelData
            readonly property string path: modelData.path
            readonly property bool scene: modelData.kind === "scene"

            title: WallEngine.titleFor(path)
            hint: modelData.output + (scene ? " · scene" : " · video") + " · changes restart it for a moment"

            /** The scene's options in their sidebar order, from project.json general.properties. */
            property var options: []

            /** name -> value as it stands now, for the visibility conditions. */
            readonly property var values: {
                const out = {};
                for (let i = 0; i < options.length; i++)
                    out[options[i].name] = WallEngine.prop(path, options[i].name, options[i].shipped);
                return out;
            }

            /**
             * A preset item (Persona 3 Reload's "gndiego") is a project.json with saved option values and a
             * "dependency": its options come from the dependency's project.json, with the preset's values as
             * the defaults (so Reset goes back to the preset, not to the base wallpaper).
             */
            property var presetValues: ({})
            property string optionsPath: ""
            /** A web page lays itself out for the screen, so there is nothing to fit. */
            property bool web: false

            function readOptions(json, preset) {
                const props = ((json.general || {}).properties) || {};
                const out = [];
                for (const name in props) {
                    const p = props[name];
                    if (!p || name === "schemecolor")
                        continue;
                    const type = String(p.type || "").toLowerCase();
                    if (["bool", "slider", "combo", "color", "textinput", "group"].indexOf(type) < 0)
                        continue;
                    out.push({
                        name: name,
                        type: type,
                        label: page.cleanText(p.text, name),
                        shipped: (preset && preset[name] !== undefined && preset[name] !== null) ? preset[name] : p.value,
                        min: p.min !== undefined ? Number(p.min) : 0,
                        max: p.max !== undefined ? Number(p.max) : 100,
                        step: p.step !== undefined ? Number(p.step) : (p.precision !== undefined ? Math.pow(10, -Number(p.precision)) : 1),
                        fraction: p.fraction === true,
                        options: (p.options || []).map(o => ({ label: page.cleanText(o.label, String(o.value)), value: String(o.value) })),
                        condition: p.condition || "",
                        order: p.order !== undefined ? Number(p.order) : (p.index !== undefined ? Number(p.index) : 0)
                    });
                }
                out.sort((a, b) => a.order - b.order);
                return out;
            }

            FileView {
                path: wall.scene ? wall.path : ""
                blockLoading: true
                printErrors: false
                onLoaded: {
                    try {
                        const json = JSON.parse(text());
                        const dep = json.dependency !== undefined ? String(json.dependency) : "";
                        if (json.preset && typeof json.preset === "object" && /^[0-9A-Za-z_-]+$/.test(dep)) {
                            const root = wall.path.replace(/\/[^\/]*\/project\.json$/, "");
                            wall.presetValues = json.preset;
                            wall.optionsPath = root + "/" + dep + "/project.json";
                            return;
                        }
                        wall.presetValues = ({});
                        wall.optionsPath = "";
                        wall.web = /^web$/i.test(json.type || "");
                        wall.options = wall.readOptions(json, null);
                    } catch (e) {
                        wall.options = [];
                    }
                }
            }

            FileView {
                path: wall.optionsPath
                blockLoading: true
                printErrors: false
                onLoaded: {
                    try {
                        const json = JSON.parse(text());
                        wall.web = /^web$/i.test(json.type || "");
                        wall.options = wall.readOptions(json, wall.presetValues);
                    } catch (e) {
                        wall.options = [];
                    }
                }
            }

            AppRow {
                label: "Sound"
                sub: WallEngine.sound ? "Off keeps just this wallpaper quiet" : "Turn on Wallpaper sound above first"
                clickable: true
                onClicked: WallEngine.setItemMuted(wall.path, !WallEngine.itemMuted(wall.path))
                AppToggle {
                    checked: !WallEngine.itemMuted(wall.path)
                    onToggled: (on) => WallEngine.setItemMuted(wall.path, !on)
                }
            }
            AppRow {
                label: "Volume"
                sub: WallEngine.hasOwnVolume(wall.path) ? "Its own level" : "Follows the main volume"
                opacity: WallEngine.sound && !WallEngine.itemMuted(wall.path) ? 1 : 0.5
                Row {
                    spacing: 8 * page.s

                    AppButton {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: WallEngine.hasOwnVolume(wall.path)
                        small: true
                        text: "Use main"
                        onClicked: WallEngine.setItemVolume(wall.path, null)
                    }
                    AppSlider {
                        anchors.verticalCenter: parent.verticalCenter
                        from: 0; to: 100; step: 1; unit: "%"
                        value: WallEngine.itemVolume(wall.path)
                        onCommitted: (v) => WallEngine.setItemVolume(wall.path, v)
                    }
                }
            }

            AppRow {
                visible: wall.scene
                label: "Frame rate"
                sub: WallEngine.hasOwnFps(wall.path) ? "Its own rate" : "Follows the main frame rate"
                Row {
                    spacing: 8 * page.s

                    AppButton {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: WallEngine.hasOwnFps(wall.path)
                        small: true
                        text: "Use main"
                        onClicked: WallEngine.setItemFps(wall.path, null)
                    }
                    AppSeg {
                        anchors.verticalCenter: parent.verticalCenter
                        small: true
                        readonly property var rates: [15, 20, 30, 60, 120, 144]
                        options: rates.concat(rates.indexOf(WallEngine.itemFps(wall.path)) < 0 ? [WallEngine.itemFps(wall.path)] : [])
                            .sort((a, b) => a - b).map(v => ({ label: String(v), value: v }))
                        value: WallEngine.itemFps(wall.path)
                        onPicked: (v) => WallEngine.setItemFps(wall.path, v)
                    }
                }
            }

            /*
             * Framing: zoom in, pan inside the zoomed-in area, mirror. A preset's saved zoom/mirror is the default;
             * the pan sliders only matter once zoomed in (the engine never shows past the frame's edges).
             */
            readonly property int presetZoom: Math.max(100, Math.min(400, Math.round(Number(wall.presetValues.alignmentz) || 100)))
            readonly property bool presetFlip: wall.presetValues.alignmentfliph === true
            readonly property real zoom: WallEngine.viewValue(wall.path, "zoom", wall.presetZoom)

            readonly property string fit: WallEngine.viewValue(wall.path, "fit", "fill")

            AppRow {
                visible: !wall.web
                label: "Size on screen"
                sub: wall.fit === "fit" ? "All of it, with black bars if its shape is not the screen's"
                    : wall.fit === "stretch" ? "All of it, pulled into the screen's shape"
                    : "Covers the screen; edges are cut off if its shape is not the screen's"
                AppSeg {
                    small: true
                    options: [{ label: "Fill", value: "fill" }, { label: "Fit", value: "fit" }, { label: "Stretch", value: "stretch" }]
                    value: wall.fit
                    onPicked: (v) => WallEngine.setView(wall.path, "fit", v, "fill")
                }
            }
            AppRow {
                visible: wall.scene
                label: "Zoom"
                sub: wall.zoom > 100 ? "Closer in; Horizontal and Vertical move the view" : "As the wallpaper was made"
                AppSlider {
                    from: 100; to: 400; step: 5; unit: "%"
                    value: wall.zoom
                    onCommitted: (v) => WallEngine.setView(wall.path, "zoom", Math.round(v), wall.presetZoom)
                }
            }
            AppRow {
                visible: wall.scene
                label: "Horizontal"
                sub: "Left to right, inside the zoomed-in area"
                opacity: wall.zoom > 100 ? 1 : 0.5
                AppSlider {
                    from: -100; to: 100; step: 5
                    value: WallEngine.viewValue(wall.path, "x", 0)
                    onCommitted: (v) => WallEngine.setView(wall.path, "x", Math.round(v), 0)
                }
            }
            AppRow {
                visible: wall.scene
                label: "Vertical"
                sub: "Bottom to top, inside the zoomed-in area"
                opacity: wall.zoom > 100 ? 1 : 0.5
                AppSlider {
                    from: -100; to: 100; step: 5
                    value: WallEngine.viewValue(wall.path, "y", 0)
                    onCommitted: (v) => WallEngine.setView(wall.path, "y", Math.round(v), 0)
                }
            }
            AppRow {
                visible: wall.scene
                label: "Mirror"
                sub: "Flip the wallpaper left to right"
                clickable: true
                onClicked: WallEngine.setView(wall.path, "flip", !WallEngine.viewValue(wall.path, "flip", wall.presetFlip), wall.presetFlip)
                AppToggle {
                    checked: WallEngine.viewValue(wall.path, "flip", wall.presetFlip)
                    onToggled: (on) => WallEngine.setView(wall.path, "flip", on, wall.presetFlip)
                }
            }
            AppRow {
                visible: WallEngine.hasView(wall.path)
                label: "Framing"
                sub: "Back to how this wallpaper is framed by default"
                AppButton {
                    small: true
                    text: "Reset"
                    onClicked: WallEngine.resetView(wall.path)
                }
            }

            Repeater {
                model: wall.options

                delegate: Loader {
                    id: opt

                    required property var modelData
                    readonly property var o: modelData
                    readonly property var current: WallEngine.prop(wall.path, o.name, o.shipped)

                    width: parent ? parent.width : 0
                    active: page.condOk(o.condition, wall.values)
                    visible: active
                    sourceComponent: o.type === "group" ? groupComp : rowComp

                    function set(v) {
                        WallEngine.setProp(wall.path, o.name, v, o.shipped);
                    }

                    Component {
                        id: groupComp

                        Text {
                            leftPadding: 12 * page.s
                            topPadding: 16 * page.s
                            bottomPadding: 4 * page.s
                            text: opt.o.label
                            textFormat: Text.PlainText
                            color: Theme.cream
                            font.family: Theme.font
                            font.pixelSize: 12.5 * page.s
                            font.weight: Font.DemiBold
                        }
                    }

                    Component {
                        id: rowComp

                        AppRow {
                            label: opt.o.label
                            clickable: opt.o.type === "bool"
                            onClicked: opt.set(!page.asBool(opt.current))

                            Loader {
                                sourceComponent: opt.o.type === "bool" ? boolComp
                                    : opt.o.type === "slider" ? sliderComp
                                    : opt.o.type === "combo" ? comboComp
                                    : opt.o.type === "color" ? colorComp
                                    : textComp
                            }
                        }
                    }

                    Component {
                        id: boolComp
                        AppToggle {
                            checked: page.asBool(opt.current)
                            onToggled: (on) => opt.set(on)
                        }
                    }

                    Component {
                        id: sliderComp
                        AppSlider {
                            readonly property real span: opt.o.max - opt.o.min
                            from: opt.o.min
                            to: opt.o.max
                            /** Position sliders ship 0..4000 on a 0.1 step; whole numbers are plenty there. */
                            step: span > 100 && opt.o.step < 1 ? 1 : (opt.o.step > 0 ? opt.o.step : 1)
                            value: Number(opt.current)
                            onCommitted: (v) => opt.set(v)
                        }
                    }

                    Component {
                        id: comboComp
                        AppSelect {
                            readonly property var liveMap: WallEngine.weatherMap(opt.o)
                            readonly property bool live: liveMap !== null && WallEngine.isLive(wall.path, opt.o.name)
                            s: page.s
                            minWidth: 200
                            options: liveMap !== null
                                ? [{ label: "Live, from your forecast", value: "__live" }].concat(opt.o.options)
                                : opt.o.options
                            value: live ? "__live" : String(opt.current)
                            onPicked: (v) => {
                                if (v === "__live") {
                                    WallEngine.setLive(wall.path, opt.o.name, liveMap, opt.o.shipped);
                                    return;
                                }
                                if (live)
                                    WallEngine.clearLive(wall.path, opt.o.name);
                                opt.set(v);
                            }
                        }
                    }

                    Component {
                        id: colorComp
                        Row {
                            spacing: 8 * page.s

                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 22 * page.s
                                height: width
                                radius: 6 * page.s
                                color: page.toHex(opt.current)
                                border.width: 1
                                border.color: Theme.hairSoft
                            }
                            AppField {
                                id: hexField
                                anchors.verticalCenter: parent.verticalCenter
                                fieldWidth: 96
                                mono: true
                                text: page.toHex(opt.current)
                                valid: page.fromHex(text) !== null
                                onAccepted: (t) => {
                                    const c = page.fromHex(t);
                                    if (c !== null)
                                        opt.set(c);
                                }
                            }
                            AppButton {
                                anchors.verticalCenter: parent.verticalCenter
                                small: true
                                text: "Pick"
                                onClicked: picker.running = true
                            }

                            /** hyprpicker prints the colour under the next click as #rrggbb. */
                            Process {
                                id: picker
                                command: ["hyprpicker", "-f", "hex"]
                                stdout: StdioCollector {
                                    onStreamFinished: {
                                        const c = page.fromHex(this.text);
                                        if (c !== null)
                                            opt.set(c);
                                    }
                                }
                            }
                        }
                    }

                    Component {
                        id: textComp
                        AppField {
                            fieldWidth: 200
                            text: String(opt.current)
                            onAccepted: (t) => opt.set(t)
                        }
                    }
                }
            }

            AppRow {
                label: "Back to how it shipped"
                sub: wall.scene ? "Clears this wallpaper's sound and options" : "Clears this wallpaper's sound settings"
                AppButton {
                    text: "Reset"
                    kind: "danger"
                    enabled: WallEngine.hasProps(wall.path) || WallEngine.hasOwnVolume(wall.path) || WallEngine.itemMuted(wall.path)
                    onClicked: WallEngine.resetItem(wall.path)
                }
            }
        }
    }

    AppGroup {
        tab: "Workshop"
        title: "Steam Workshop"
        hint: Workshop.state === "ready" ? "Signed in as " + Workshop.persona
            : Workshop.state === "starting" ? "Connecting to Steam..."
            : Workshop.state === "missing" ? "Helper not installed"
            : Workshop.state === "error" ? "Steam is not available" : ""

        Text {
            visible: Workshop.state === "error"
            x: 12 * page.s
            width: parent.width - 24 * page.s
            topPadding: 6 * page.s
            bottomPadding: 6 * page.s
            wrapMode: Text.Wrap
            text: Workshop.errorText + ". Steam has to be running and signed in to the account that owns Wallpaper Engine."
            color: Theme.textFaint
            font.family: Theme.font
            font.pixelSize: 12.5 * page.s
        }

        AppRow {
            visible: Workshop.state === "missing"
            label: "Workshop helper"
            sub: WallEngine.jobText("steam") || (WallEngine.canInstall ? "Connects this tab to Steam. Built on this computer, which takes a few minutes"
                : "Connects this tab to Steam. Pillbase can only install it on Arch")
            AppButton {
                small: true
                kind: "primary"
                visible: WallEngine.canInstall
                enabled: !WallEngine.jobBusy
                text: WallEngine.jobBusy && WallEngine.job.key === "steam" ? "Installing..."
                    : WallEngine.job.key === "steam" && WallEngine.job.phase === "failed" ? "Try again" : "Install"
                onClicked: WallEngine.install("steam")
            }
        }

        AppRow {
            visible: Workshop.state === "error"
            label: "Steam"
            sub: "Starts it in the background, then connects again"
            Row {
                spacing: 8 * page.s
                AppButton {
                    small: true
                    kind: "primary"
                    text: "Start Steam"
                    onClicked: Workshop.startSteam()
                }
                AppButton {
                    small: true
                    text: Workshop.restarting ? "Restarting..." : "Restart Steam"
                    enabled: !Workshop.restarting
                    onClicked: Workshop.restartSteam()
                }
                AppButton {
                    small: true
                    text: "Try again"
                    onClicked: Workshop.retry()
                }
            }
        }

        AppRow {
            label: "Search"
            sub: "Words in the title or description, or a Workshop id"
            key: "workshop.search"
            Row {
                spacing: 8 * page.s
                AppField {
                    id: wsField
                    anchors.verticalCenter: parent.verticalCenter
                    fieldWidth: 240
                    placeholder: "Search the Workshop"
                    text: Workshop.query
                    onAccepted: (t) => {
                        if (t.trim() !== Workshop.query.trim()) {
                            Workshop.query = t;
                            Workshop.search(1);
                        }
                    }
                }
                AppButton {
                    anchors.verticalCenter: parent.verticalCenter
                    small: true
                    icon: "search"
                    text: "Search"
                    onClicked: {
                        Workshop.query = wsField.text;
                        Workshop.search(1);
                    }
                }
            }
        }

        AppRow {
            label: "Sort"
            key: "workshop.sort"
            AppSelect {
                s: page.s
                minWidth: 180
                options: [
                    { label: "Trending this week", value: "trend" },
                    { label: "Top rated", value: "top" },
                    { label: "Newest", value: "newest" },
                    { label: "Most subscribed", value: "subscribed" },
                    { label: "Recently updated", value: "updated" }
                ]
                value: Workshop.sort
                onPicked: (v) => {
                    Workshop.sort = v;
                    Workshop.search(1);
                }
            }
        }

        AppRow {
            label: "Type"
            key: "workshop.type"
            AppSeg {
                s: page.s
                options: [{ label: "All", value: "all" }, { label: "Scene", value: "scene" }, { label: "Video", value: "video" }, { label: "Web", value: "web" }]
                value: Workshop.kind
                onPicked: (v) => {
                    Workshop.kind = v;
                    Workshop.search(1);
                }
            }
        }

        AppRow {
            id: genreRow
            label: "Genres"
            sub: {
                const on = (Flags.wsGenresOnly || []).length, off = (Flags.wsGenresHide || []).length;
                if (on + off === 0)
                    return "Click once for only that genre, twice to hide it. Right-click hides";
                return [on ? "Only " + Flags.wsGenresOnly.join(" + ") : "", off ? "hiding " + Flags.wsGenresHide.join(", ") : ""].filter(x => x).join(", ");
            }
            key: "workshop.genres"
            block: true

            Flow {
                width: parent ? parent.width : 0
                spacing: 6 * page.s

                Repeater {
                    model: Workshop.genres

                    Rectangle {
                        id: chip
                        required property string modelData
                        readonly property string st: {
                            void Flags.wsGenresOnly;
                            void Flags.wsGenresHide;
                            return Workshop.genreState(modelData);
                        }
                        width: chipRow.implicitWidth + 20 * page.s
                        height: 26 * page.s
                        radius: 13 * page.s
                        color: st === "only" ? Theme.accentFill
                            : st === "hide" ? Qt.alpha(Theme.danger, chipArea.containsMouse ? 0.2 : 0.12)
                            : chipArea.pressed ? Theme.pressBg : (chipArea.containsMouse ? Theme.frameBg : "transparent")
                        border.width: 1
                        border.color: st === "only" ? "transparent" : st === "hide" ? Qt.alpha(Theme.danger, 0.45) : Theme.frameBorder
                        Behavior on color { ColorAnimation { duration: 120; easing.type: Easing.OutCubic } }

                        Row {
                            id: chipRow
                            anchors.centerIn: parent
                            spacing: 4 * page.s
                            Text {
                                visible: chip.st !== ""
                                anchors.verticalCenter: parent.verticalCenter
                                text: chip.st === "only" ? "\u2713" : "\u2715"
                                color: chip.st === "only" ? Theme.onAccent : Theme.danger
                                font.family: Theme.font
                                font.pixelSize: 11 * page.s
                                font.weight: Font.Bold
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: chip.modelData === "Vehicle" ? "Vehicle (cars)" : chip.modelData
                                color: chip.st === "only" ? Theme.onAccent : chip.st === "hide" ? Theme.danger : (chipArea.containsMouse ? Theme.cream : Theme.subtle)
                                font.family: Theme.font
                                font.pixelSize: 12 * page.s
                                font.weight: Font.DemiBold
                                font.strikeout: chip.st === "hide"
                            }
                        }

                        MouseArea {
                            id: chipArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                            onClicked: (e) => {
                                if (e.button === Qt.RightButton)
                                    Workshop.setGenre(chip.modelData, chip.st === "hide" ? "" : "hide");
                                else
                                    Workshop.cycleGenre(chip.modelData);
                            }
                        }
                    }
                }

                AppButton {
                    visible: (Flags.wsGenresOnly || []).length + (Flags.wsGenresHide || []).length > 0
                    small: true
                    kind: "ghost"
                    text: "Clear"
                    onClicked: Workshop.clearGenres()
                }
            }
        }

        AppRow {
            label: "Show mature results"
            sub: "Off hides items tagged Mature, Questionable, Nudity or Gore"
            key: "workshop.mature"
            clickable: true
            onClicked: {
                Workshop.mature = !Workshop.mature;
                Workshop.search(1);
            }
            AppToggle {
                checked: Workshop.mature
                onToggled: (on) => {
                    Workshop.mature = on;
                    Workshop.search(1);
                }
            }
        }
    }

    AppGroup {
        id: wsDetail
        tab: "Workshop"
        visible: page.currentTab === "Workshop" && page.wsSelected !== null
        title: page.wsSelected ? page.wsSelected.title : ""
        hint: page.wsSelected ? [page.wsType(page.wsSelected), page.wsSize(page.wsSelected.file_size)].filter(x => x.length > 0).join(" · ") : ""

        Item {
            id: wsCard
            readonly property var it: page.wsSelected || ({})
            readonly property var w: it.workshop || ({})
            readonly property string itemId: it.id || ""
            readonly property string st: Workshop.statusOf(itemId)
            readonly property var dl: Workshop.downloads[itemId] || null
            readonly property var entry: st === "installed" ? page.wsEntry(itemId) : null
            readonly property bool onScreen: entry !== null && Object.values(WallCycle.current).indexOf(entry.path) >= 0
            readonly property bool wide: width > 620 * page.s
            x: 12 * page.s
            width: parent.width - 24 * page.s
            height: wsCol.implicitHeight + 8 * page.s

            Column {
                id: wsCol
                width: parent.width
                spacing: 12 * page.s

                Flow {
                    width: parent.width
                    spacing: 16 * page.s

                    Rectangle {
                        width: wsCard.wide ? Math.min(360 * page.s, wsCard.width * 0.45) : wsCard.width
                        height: width * 9 / 16
                        radius: 10 * page.s
                        color: Theme.tileBg
                        border.width: 1
                        border.color: Theme.border
                        clip: true

                        AnimatedImage {
                            anchors.fill: parent
                            anchors.margins: 1
                            source: wsCard.it.preview_url || ""
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            cache: true
                            playing: !Motion.calm
                        }
                    }

                    Column {
                        width: wsCard.wide ? wsCard.width - Math.min(360 * page.s, wsCard.width * 0.45) - 16 * page.s : wsCard.width
                        spacing: 8 * page.s

                        Text {
                            width: parent.width
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                            text: (Workshop.creatorOf(wsCard.it) ? "by " + Workshop.creatorOf(wsCard.it) + "  ·  " : "")
                                + page.wsCount(wsCard.it.subscriptions) + " subscribers"
                                + (wsCard.w.votes_up !== undefined ? "  ·  " + page.wsCount(wsCard.w.votes_up) + " up / " + page.wsCount(wsCard.w.votes_down) + " down" : "")
                                + (wsCard.w.time_updated ? "  ·  updated " + page.wsDate(wsCard.w.time_updated) : "")
                            color: Theme.subtle
                            font.family: Theme.font
                            font.pixelSize: 12 * page.s
                        }

                        Text {
                            width: parent.width
                            wrapMode: Text.Wrap
                            text: String(wsCard.it.tags || "")
                            textFormat: Text.PlainText
                            color: Theme.textFaint
                            font.family: Theme.font
                            font.pixelSize: 11.5 * page.s
                        }

                        Repeater {
                            model: Object.keys(Workshop.required)
                            Text {
                                required property string modelData
                                readonly property var r: Workshop.required[modelData] || ({})
                                width: parent.width
                                wrapMode: Text.Wrap
                                text: "Needs " + r.title + (r.installed ? " (installed)" : " (downloads with it)")
                                textFormat: Text.PlainText
                                color: r.installed ? Theme.textFaint : Theme.cream
                                font.family: Theme.font
                                font.pixelSize: 12 * page.s
                            }
                        }

                        Text {
                            visible: wsCard.st === "downloading" || wsCard.st === "error"
                            width: parent.width
                            wrapMode: Text.Wrap
                            text: wsCard.dl ? wsCard.dl.message : ""
                            textFormat: Text.PlainText
                            color: wsCard.st === "error" ? Theme.danger : Theme.cream
                            font.family: Theme.font
                            font.pixelSize: 12 * page.s
                        }

                        Rectangle {
                            visible: wsCard.st === "downloading"
                            width: parent.width
                            height: 4 * page.s
                            radius: height / 2
                            color: Theme.hair
                            Rectangle {
                                width: parent.width * (wsCard.dl ? wsCard.dl.progress : 0)
                                height: parent.height
                                radius: parent.radius
                                color: Theme.vermLit
                                Behavior on width { NumberAnimation { duration: 200 } }
                            }
                        }

                        Text {
                            visible: wsCard.onScreen
                            width: parent.width
                            wrapMode: Text.Wrap
                            text: "On screen now: unsubscribing removes it from Steam and your disk."
                            color: Theme.textFaint
                            font.family: Theme.font
                            font.pixelSize: 12 * page.s
                        }

                        Flow {
                            width: parent.width
                            spacing: 8 * page.s

                            AppButton {
                                visible: wsCard.dl !== null && wsCard.dl.needsRestart === true
                                kind: "primary"
                                icon: "refresh"
                                text: Workshop.restarting ? "Restarting Steam..." : "Restart Steam"
                                enabled: !Workshop.restarting
                                onClicked: Workshop.restartSteam()
                            }
                            AppButton {
                                visible: (wsCard.st === "" || wsCard.st === "error" || wsCard.st === "subscribed") && !(wsCard.dl && wsCard.dl.needsRestart)
                                kind: "primary"
                                icon: "download"
                                text: wsCard.st === "error" ? "Try again" : wsCard.st === "subscribed" ? "Download" : "Subscribe"
                                enabled: Workshop.state === "ready" || Workshop.state === "starting"
                                onClicked: Workshop.subscribe(wsCard.itemId)
                            }
                            AppButton {
                                visible: wsCard.st === "installed"
                                kind: "primary"
                                icon: "monitor"
                                text: wsCard.entry ? "Show on " + (page.pickOutput.length > 0 ? page.pickOutput : "every monitor") : "Getting it ready..."
                                enabled: wsCard.entry !== null
                                onClicked: Walls.apply(wsCard.entry.path, page.pickOutput)
                            }
                            AppButton {
                                visible: wsCard.st === "installed" || wsCard.st === "subscribed"
                                kind: "danger"
                                icon: "trash"
                                text: page.wsArmed ? "Click again to unsubscribe" : "Unsubscribe"
                                onClicked: {
                                    if (!page.wsArmed) {
                                        page.wsArmed = true;
                                        wsDisarm.restart();
                                        return;
                                    }
                                    page.wsArmed = false;
                                    const title = wsCard.it.title;
                                    Workshop.unsubscribe(wsCard.itemId, (ok, msg) => App.toast(ok ? "Unsubscribed from " + title : "Unsubscribe failed: " + msg, ok ? "" : "error"));
                                }
                            }
                            AppButton {
                                kind: "ghost"
                                text: "Open in Steam"
                                onClicked: Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "xdg-open", "steam://url/CommunityFilePage/" + wsCard.itemId])
                            }
                            AppButton {
                                kind: "ghost"
                                icon: "close"
                                text: "Close"
                                onClicked: page.wsSelected = null
                            }
                        }
                    }
                }

                Text {
                    id: wsDesc
                    readonly property string full: page.wsPlain(wsCard.w.description)
                    visible: full.length > 0
                    width: parent.width
                    wrapMode: Text.Wrap
                    maximumLineCount: page.wsMoreText ? 400 : 6
                    elide: Text.ElideRight
                    text: full
                    textFormat: Text.PlainText
                    color: Theme.subtle
                    font.family: Theme.font
                    font.pixelSize: 12.5 * page.s
                    lineHeight: 1.15
                }

                AppButton {
                    visible: wsDesc.visible && (wsDesc.truncated || page.wsMoreText)
                    small: true
                    kind: "ghost"
                    text: page.wsMoreText ? "Show less" : "Show more"
                    onClicked: page.wsMoreText = !page.wsMoreText
                }
            }
        }
    }

    AppGroup {
        tab: "Workshop"
        title: "Results"
        hint: Workshop.searching ? "Searching..."
            : Workshop.searchError.length > 0 ? Workshop.searchError
            : Workshop.results.length === 0 ? (Workshop.state === "ready" ? "Nothing found" : "")
            : (Workshop.searchedText ? Workshop.total.toLocaleString(Qt.locale(), "f", 0) + " found · " : "")
              + "page " + Workshop.page + (Workshop.searchedText ? " of " + Workshop.pages : "")

        AppRow {
            block: true
            key: "workshop.grid"
            opacity: Workshop.searching ? 0.5 : 1
            Behavior on opacity { NumberAnimation { duration: 150 } }

            WorkshopGrid {
                items: Workshop.results
                onActivated: (item) => page.wsSelect(item)
            }
        }

        AppRow {
            visible: Workshop.results.length > 0
            label: "Page " + Workshop.page + (Workshop.searchedText ? " of " + Workshop.pages : "")
            Row {
                spacing: 8 * page.s
                AppButton {
                    small: true
                    icon: "chevron-left"
                    text: "Previous"
                    enabled: Workshop.page > 1 && !Workshop.searching
                    onClicked: Workshop.search(Workshop.page - 1)
                }
                AppButton {
                    small: true
                    text: "Next"
                    enabled: !Workshop.searching && (Workshop.searchedText ? Workshop.page < Workshop.pages : Workshop.results.length > 0)
                    onClicked: Workshop.search(Workshop.page + 1)
                }
            }
        }
    }

    /** Thumbnail grid shared by Pick and Cycling: `isOn (path)` marks a card, a click emits activated (entry, on). */
    component WallGrid: Item {
        id: grid
        property var items: []
        property var isOn: (path) => false
        /** Cycling dims what is not in the pool; Pick keeps every card bright */
        property bool dimOff: true
        /** Pick: right-click or the hover button opens the Manage panel for a card */
        property bool manageable: false
        property string managed: ""
        signal activated(var entry, bool on)
        signal manage(var entry)
        readonly property real gap: 10 * page.s
        readonly property int cols: Math.max(2, Math.floor((width + gap) / (150 * page.s + gap)))
        readonly property real cardW: Math.floor((width - (cols - 1) * gap) / cols)
        width: parent ? parent.width : 0
        implicitHeight: flow.implicitHeight

        Flow {
            id: flow
            width: parent.width
            spacing: grid.gap

            Repeater {
                model: grid.items

                Item {
                    id: card
                    required property var modelData
                    readonly property bool on: grid.isOn(modelData.path)
                    width: grid.cardW
                    height: Math.round(width * 9 / 16) + label.height + 6 * page.s

                    Rectangle {
                        id: frame
                        width: parent.width
                        height: Math.round(width * 9 / 16)
                        radius: 8 * page.s
                        color: Theme.tileBg
                        border.width: card.on || grid.managed === card.modelData.path ? 2 * page.s : 1
                        border.color: card.on ? Theme.vermLit : grid.managed === card.modelData.path ? Theme.cream
                            : (area.containsMouse ? Theme.dim : Theme.border)
                        clip: true

                        Image {
                            anchors.fill: parent
                            anchors.margins: frame.border.width
                            source: card.modelData.thumb ? "file://" + card.modelData.thumb : ""
                            sourceSize.width: 320
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            cache: true
                            opacity: card.on || !grid.dimOff || area.containsMouse ? 1 : 0.55
                            Behavior on opacity { NumberAnimation { duration: 120 } }
                        }

                        Rectangle {
                            visible: card.on
                            anchors.top: parent.top
                            anchors.right: parent.right
                            anchors.margins: 6 * page.s
                            width: 18 * page.s
                            height: width
                            radius: width / 2
                            color: Theme.verm

                            Text {
                                anchors.centerIn: parent
                                text: "\u2713"
                                color: Theme.bright
                                font.family: Theme.font
                                font.pixelSize: 11 * page.s
                                font.bold: true
                            }
                        }

                        Rectangle {
                            visible: page.isLive(card.modelData)
                            anchors.bottom: parent.bottom
                            anchors.left: parent.left
                            anchors.margins: 6 * page.s
                            width: liveText.implicitWidth + 10 * page.s
                            height: 16 * page.s
                            radius: height / 2
                            color: Qt.rgba(0, 0, 0, 0.55)

                            Text {
                                id: liveText
                                anchors.centerIn: parent
                                text: "LIVE"
                                color: Theme.cream
                                font.family: Theme.font
                                font.pixelSize: 9 * page.s
                                font.bold: true
                            }
                        }
                    }

                    Text {
                        id: label
                        anchors.top: frame.bottom
                        anchors.topMargin: 4 * page.s
                        width: parent.width
                        text: card.modelData.name
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: card.on ? Theme.cream : Theme.textFaint
                        font.family: Theme.font
                        font.pixelSize: 11 * page.s
                    }

                    MouseArea {
                        id: area
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        acceptedButtons: grid.manageable ? Qt.LeftButton | Qt.RightButton : Qt.LeftButton
                        onClicked: (mouse) => {
                            if (mouse.button === Qt.RightButton)
                                grid.manage(card.modelData);
                            else
                                grid.activated(card.modelData, card.on);
                        }
                    }

                    Rectangle {
                        visible: grid.manageable && (area.containsMouse || dotsArea.containsMouse)
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.margins: 6 * page.s
                        width: 22 * page.s
                        height: 18 * page.s
                        radius: height / 2
                        color: dotsArea.containsMouse ? Qt.rgba(0, 0, 0, 0.8) : Qt.rgba(0, 0, 0, 0.55)
                        Text {
                            anchors.centerIn: parent
                            text: "\u22ef"
                            color: Theme.cream
                            font.family: Theme.font
                            font.pixelSize: 13 * page.s
                            font.bold: true
                        }
                        MouseArea {
                            id: dotsArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: grid.manage(card.modelData)
                        }
                    }
                }
            }
        }
    }

    /** Workshop results: preview, type, download state; a click opens the item in the detail panel */
    component WorkshopGrid: Item {
        id: wgrid
        property var items: []
        signal activated(var item)
        readonly property real gap: 10 * page.s
        readonly property int cols: Math.max(2, Math.floor((width + gap) / (170 * page.s + gap)))
        readonly property real cardW: Math.floor((width - (cols - 1) * gap) / cols)
        width: parent ? parent.width : 0
        implicitHeight: wflow.implicitHeight

        Flow {
            id: wflow
            width: parent.width
            spacing: wgrid.gap

            Repeater {
                model: wgrid.items

                Item {
                    id: wcard
                    required property var modelData
                    readonly property string st: Workshop.statusOf(modelData.id)
                    readonly property var dl: Workshop.downloads[modelData.id] || null
                    readonly property bool picked: page.wsSelected !== null && page.wsSelected.id === modelData.id
                    readonly property string type: page.wsType(modelData)
                    width: wgrid.cardW
                    height: Math.round(width * 9 / 16) + wtitle.height + wsub.height + 8 * page.s

                    Rectangle {
                        id: wframe
                        width: parent.width
                        height: Math.round(width * 9 / 16)
                        radius: 8 * page.s
                        color: Theme.tileBg
                        border.width: wcard.picked ? 2 * page.s : 1
                        border.color: wcard.picked ? Theme.vermLit : (warea.containsMouse ? Theme.dim : Theme.border)
                        clip: true

                        Image {
                            anchors.fill: parent
                            anchors.margins: wframe.border.width
                            source: wcard.modelData.preview_url || ""
                            sourceSize.width: 360
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            cache: true
                            opacity: warea.containsMouse || wcard.picked ? 1 : 0.9
                        }

                        Rectangle {
                            visible: wcard.type.length > 0
                            anchors.bottom: parent.bottom
                            anchors.left: parent.left
                            anchors.margins: 6 * page.s
                            width: wtype.implicitWidth + 10 * page.s
                            height: 16 * page.s
                            radius: height / 2
                            color: Qt.rgba(0, 0, 0, 0.6)
                            Text {
                                id: wtype
                                anchors.centerIn: parent
                                text: wcard.type.toUpperCase()
                                color: Theme.cream
                                font.family: Theme.font
                                font.pixelSize: 9 * page.s
                                font.bold: true
                            }
                        }

                        Rectangle {
                            visible: wcard.st === "installed" || wcard.st === "subscribed" || wcard.st === "error"
                            anchors.top: parent.top
                            anchors.right: parent.right
                            anchors.margins: 6 * page.s
                            width: 18 * page.s
                            height: width
                            radius: width / 2
                            color: wcard.st === "error" ? Theme.danger : wcard.st === "installed" ? Theme.verm : Qt.rgba(0, 0, 0, 0.6)
                            Text {
                                anchors.centerIn: parent
                                text: wcard.st === "error" ? "!" : "\u2713"
                                color: Theme.bright
                                font.family: Theme.font
                                font.pixelSize: 11 * page.s
                                font.bold: true
                            }
                        }

                        Rectangle {
                            visible: wcard.st === "downloading"
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: 4 * page.s
                            color: Qt.rgba(0, 0, 0, 0.5)
                            Rectangle {
                                width: parent.width * (wcard.dl ? wcard.dl.progress : 0)
                                height: parent.height
                                color: Theme.vermLit
                                Behavior on width { NumberAnimation { duration: 200 } }
                            }
                        }
                    }

                    Text {
                        id: wtitle
                        anchors.top: wframe.bottom
                        anchors.topMargin: 4 * page.s
                        width: parent.width
                        text: wcard.modelData.title
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: wcard.picked ? Theme.cream : Theme.subtle
                        font.family: Theme.font
                        font.pixelSize: 11.5 * page.s
                    }

                    Text {
                        id: wsub
                        anchors.top: wtitle.bottom
                        width: parent.width
                        elide: Text.ElideRight
                        text: wcard.st === "downloading" && wcard.dl ? Math.round(wcard.dl.progress * 100) + "% downloaded"
                            : page.wsSize(wcard.modelData.file_size) + " · " + page.wsCount(wcard.modelData.subscriptions) + " subs"
                        color: Theme.textFaint
                        font.family: Theme.font
                        font.pixelSize: 10.5 * page.s
                    }

                    MouseArea {
                        id: warea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: wgrid.activated(wcard.modelData)
                    }
                }
            }
        }
    }
}
