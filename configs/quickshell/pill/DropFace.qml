import QtQuick
import Quickshell
import Quickshell.Io
import "Singletons"

/**
 * Drop a file on the resting pill: app-install.sh installs apps, fonts and wallpapers while this face narrates it, or it goes to
 * one of your other machines over Tailscale. With both on offer, or several machines, each gets a tile to drop on.
 */
Item {
    id: root

    required property Item host
    readonly property real s: host.s
    property bool active: false
    property string stage: ""
    property string name: ""

    property var queue: []
    property bool installedAny: false
    property bool installedApp: false
    property bool failed: false
    property string kind: "app"
    property string action: "new"
    property string line: ""
    property string proto: ""
    property string pct: ""
    property int seconds: 0
    property string error: ""
    /** An .rpm that nobody known has signed: the script left it alone until there is a yes. */
    property string unsigned: ""

    /** Where the carried files can go: { id: "install" } or a machine, { id: <address>, name, target }. */
    property bool installable: false
    /** A copy, read on entering: a portal may hand the files out only once, and the event's own list dies with it. */
    property var heldUrls: []
    readonly property var zones: (installable ? [{ id: "install", name: installName, glyph: "download" }] : [])
        .concat(Taildrop.sending || !Tailscale.up ? [] : Taildrop.targets.filter(t => t.online).map(t => ({ id: t.ip, name: t.name, glyph: "mesh", target: t })))
    property string installName: "Install"
    property int zoneAt: -1
    /** Past the point where the drag decides: these end by themselves. */
    readonly property bool busy: ["asking", "installing", "done", "sending", "sent"].indexOf(stage) !== -1
    readonly property bool choosing: stage === "hover" && (zones.length > 1 || (zones.length === 1 && !installable))
    readonly property int perRow: Math.min(4, Math.max(1, zones.length))
    readonly property int rows: Math.ceil(zones.length / perRow)

    readonly property real wantW: choosing ? Math.max(300, 22 + perRow * 104 - 8) : 300
    readonly property real wantH: choosing ? 48 + rows * 82 - 8 : stage === "asking" ? 168 : stage === "fail" && error ? 140 : 126

    /** The nearest tile takes the drop, but none does above them: that is where a file comes in, and nothing should be sent by a slip. */
    function pickZone(x, y) {
        const p = tiles.mapFromItem(catcher, x, y);
        const col = Math.max(0, Math.min(perRow - 1, Math.floor(p.x / Math.max(1, tiles.width) * perRow)));
        const line = Math.max(0, Math.min(rows - 1, Math.floor(p.y / Math.max(1, tiles.height) * rows)));
        zoneAt = zones.length && p.y >= 0 ? Math.min(zones.length - 1, line * perRow + col) : -1;
    }

    function offer() {
        stage = zones.length > 0 ? "hover" : "bad";
        name = !zones.length || (zones.length === 1 && installable) ? dropLabel(heldUrls)
            : heldUrls.length === 1 ? fileName(heldUrls[0]) : heldUrls.length + " files";
    }

    /** The machines may come in after the file, with the mouse held still. */
    onZonesChanged: {
        if (!catcher.containsDrag || (stage !== "hover" && stage !== "bad"))
            return;
        offer();
        pickZone(catcher.drag.x, catcher.drag.y);
    }

    /** Known before the first file comes along. */
    readonly property bool reachable: Tailscale.up
    onReachableChanged: if (reachable) Taildrop.refresh()

    /** A send this face started and still has to answer for, by a notification once the pill has gone back to rest. */
    property bool sendMine: false
    property string sendTo: ""

    function sendFiles(target, urls) {
        sendMine = true;
        sendTo = target.name;
        const paths = urls.map(u => Taildrop.localPath(u)).filter(p => p.length > 0);
        name = urls.length === 1 ? fileName(urls[0]) : (paths.length < urls.length ? paths.length + " of " : "") + urls.length + " files";
        if (paths.length === 0) {
            sendMine = false;
            error = "The file's name can't be read";
            stage = "unsent";
            badTimer.restart();
            return;
        }
        error = "";
        stage = "sending";
        Taildrop.send(target, paths);
        if (stage === "sending")
            foldTimer.restart();
    }

    function sendOver(ok, message) {
        if (!sendMine)
            return;
        sendMine = false;
        foldTimer.stop();
        if (stage === "sending") {
            error = message;
            stage = ok ? "sent" : "unsent";
            (ok ? doneTimer : badTimer).restart();
            return;
        }
        Quickshell.execDetached(["env", "-u", "MALLOC_CONF", "notify-send", "-a", "Tailscale", "-i", "folder-download", "--",
            ok ? "Sent to " + sendTo : "Not sent to " + sendTo, ok ? name : message]);
    }

    Connections {
        target: Taildrop
        enabled: root.sendMine
        function onSent(name, count) { root.sendOver(true, ""); }
        function onFailed(message) { root.sendOver(false, message); }
    }

    /** Big files take a while: the pill steps aside and a notification says how it went. */
    Timer {
        id: foldTimer
        interval: 4000
        onTriggered: {
            root.active = false;
            root.stage = "";
        }
    }

    /** For showing only: what can't be read in it becomes a question mark. */
    function fileName(url) {
        const p = Taildrop.localPath(url) || String(url).replace(/%[89a-f][0-9a-f]/gi, "\ufffd").replace(/%[0-7][0-9a-f]/gi, m => decodeURIComponent(m));
        return p.substring(p.lastIndexOf("/") + 1);
    }

    anchors.fill: parent

    readonly property var dropExt: /\.(appimage|deb|rpm|flatpakref|zip|tgz|txz|tbz2|ttf|otf|png|jpe?g|webp)$|\.(pkg\.)?tar\.(gz|xz|bz2|zst)$/i

    function droppablePaths(urls) {
        var out = [];
        for (var i = 0; i < urls.length; i++)
            if (dropExt.test(String(urls[i])))
                out.push(Taildrop.localPath(urls[i]));
        return out.filter(p => p.length > 0);
    }

    function dropLabel(urls) {
        return fileName(urls.length ? urls[0] : "").replace(dropExt, "");
    }

    /** Reading an AppImage's name and icon runs it, and a drop alone doesn't say that. The other kinds are only unpacked, or ask for the password. */
    function ask(files) {
        queue = files;
        unsigned = "";
        const apps = files.filter(p => /\.appimage$/i.test(p));
        if (apps.length === 0) {
            install();
            return;
        }
        name = apps.length === 1 ? apps[0].substring(apps[0].lastIndexOf("/") + 1).replace(dropExt, "") : apps.length + " apps";
        stage = "asking";
        askTimer.restart();
    }

    function install() {
        askTimer.stop();
        stage = "installing";
        installedAny = false;
        installedApp = false;
        kind = "app";
        action = "new";
        seconds = 0;
        runNext();
    }

    function installAnyway() {
        askTimer.stop();
        stage = "installing";
        start("install-unsigned", unsigned);
    }

    function decline() {
        askTimer.stop();
        // a no to one package isn't a no to the files after it
        if (unsigned && (queue.length > 0 || installedAny)) {
            failed = true;
            stage = "installing";
            runNext();
            return;
        }
        queue = [];
        active = false;
        stage = "";
    }

    /** No answer is a no. */
    Timer {
        id: askTimer
        interval: 30000
        onTriggered: root.decline()
    }

    function runNext() {
        if (queue.length === 0) {
            stage = installedAny ? "done" : "fail";
            (installedAny ? doneTimer : badTimer).restart();
            return;
        }
        start("install", queue.shift());
    }

    function start(how, next) {
        unsigned = "";
        error = "";
        name = next.substring(next.lastIndexOf("/") + 1).replace(dropExt, "");
        line = "";
        proto = "";
        pct = "";
        installProc.command = ["bash", Quickshell.env("HOME") + "/.config/hypr/scripts/app-install.sh", how, next];
        installProc.running = true;
    }

    /**
     * Streams stdout so slow backends narrate live; the one tab-separated kind line carries the result.
     */
    Process {
        id: installProc
        stdout: SplitParser {
            onRead: (data) => {
                var seg = data.split("\r").pop().replace(/\x1b\[[0-9;]*[a-zA-Z]/g, "").trim();
                if (seg.length === 0)
                    return;
                if (/^(app|native|font|wallpaper)\t/.test(seg)) {
                    root.proto = seg;
                } else if (/^why\t/.test(seg)) {
                    root.error = seg.substring(4);
                } else if (/^unsigned\t/.test(seg)) {
                    root.error = seg.substring(9);
                    root.unsigned = installProc.command[3];
                } else {
                    root.line = seg;
                    var m = seg.match(/(\d{1,3})\s*%/);
                    if (m && Number(m[1]) <= 100)
                        root.pct = m[1] + "%";
                }
            }
        }
        property bool ended: false
        onExited: (exitCode) => {
            ended = true;
            if (exitCode === 0 && root.proto.length > 0) {
                root.unsigned = "";
                root.installedAny = true;
                var parts = root.proto.split("\t");
                root.kind = parts[0];
                root.action = parts[2] || "new";
                if (parts[0] === "app" || parts[0] === "native")
                    root.installedApp = true;
                if (parts[0] === "font" && parts[3])
                    droppedFont.source = "file://" + parts[3];
            } else if (!root.unsigned) {
                root.failed = true;
            }
        }
        /** Also comes after an error above, and when the script could not start at all. */
        onRunningChanged: {
            if (running)
                return;
            if (!ended)
                root.failed = true;
            ended = false;
            if (root.unsigned) {
                root.stage = "asking";
                askTimer.restart();
                return;
            }
            root.runNext();
        }
    }

    Timer {
        interval: 1000
        repeat: true
        running: root.stage === "installing"
        onTriggered: root.seconds++
    }

    /**
     * Registers a dropped font in this process too, so the font picker lists it without a restart.
     */
    FontLoader {
        id: droppedFont
        onStatusChanged: if (status === FontLoader.Ready) Theme.refreshFonts()
    }

    Timer {
        id: doneTimer
        interval: 1100
        onTriggered: {
            root.active = false;
            root.stage = "";
            if (root.installedApp)
                root.host.requestSurface("launcher");
        }
    }

    Timer {
        id: badTimer
        interval: root.stage === "fail" && root.error ? 5000 : 1300
        onTriggered: {
            root.active = false;
            root.stage = "";
        }
    }

    DropArea {
        id: catcher
        anchors.fill: parent
        /** Up to the edge of the screen, where a file carried to a hidden pill is held. */
        anchors.topMargin: -30 * root.s
        enabled: !root.host.surfaceOpen && !Cliphist.dragging && !root.busy
        keys: ["text/uri-list"]
        onEntered: (drag) => {
            drag.acceptProposedAction();
            root.heldUrls = Array.from(drag.urls, String);
            if (Tailscale.up)
                Taildrop.refresh();
            const fit = root.droppablePaths(root.heldUrls);
            root.installable = fit.length > 0;
            root.installName = fit.every(p => /\.(png|jpe?g|webp)$/i.test(p)) ? "Set as wallpaper" : "Install";
            root.offer();
            root.pickZone(drag.x, drag.y);
            root.active = true;
        }
        onPositionChanged: (drag) => root.pickZone(drag.x, drag.y)
        onExited: {
            if (!root.busy) {
                root.active = false;
                root.stage = "";
            }
        }
        onDropped: (drop) => {
            drop.acceptProposedAction();
            const urls = drop.urls.length ? drop.urls : root.heldUrls;
            const files = root.droppablePaths(urls);
            root.active = true;
            root.pickZone(drop.x, drop.y);
            const zone = root.choosing ? root.zones[root.zoneAt] || null : null;
            if (root.choosing && !zone) {
                root.active = false;
                root.stage = "";
                return;
            }
            if (zone && zone.target && urls.length > 0) {
                root.sendFiles(zone.target, urls);
                return;
            }
            if (files.length === 0) {
                root.stage = "bad";
                root.name = root.dropLabel(urls);
                badTimer.restart();
                return;
            }
            root.failed = files.length < urls.filter(u => root.dropExt.test(String(u))).length;
            root.ask(files);
        }
    }

    Face {
        id: view
        host: root.host
        mode: "dragOver"
        anchors.margins: 11 * root.s

        readonly property bool bad: root.stage === "bad" || root.stage === "fail" || root.stage === "unsent"
        readonly property color accent: bad ? Theme.danger : Theme.vermLit
        readonly property bool working: root.stage === "installing" || root.stage === "sending"
        readonly property real brLen: 15 * root.s
        readonly property real brThick: 2 * root.s

        Repeater {
            model: root.choosing ? [] : [[0, 0], [1, 0], [0, 1], [1, 1]]
            delegate: Item {
                id: corner
                required property var modelData
                readonly property bool rightSide: modelData[0] === 1
                readonly property bool bottomSide: modelData[1] === 1
                x: rightSide ? view.width - view.brLen : 0
                y: bottomSide ? view.height - view.brLen : 0
                width: view.brLen
                height: view.brLen

                Rectangle {
                    width: view.brLen
                    height: view.brThick
                    radius: view.brThick / 2
                    color: view.accent
                    anchors.top: corner.bottomSide ? undefined : parent.top
                    anchors.bottom: corner.bottomSide ? parent.bottom : undefined
                    anchors.left: corner.rightSide ? undefined : parent.left
                    anchors.right: corner.rightSide ? parent.right : undefined
                }
                Rectangle {
                    width: view.brThick
                    height: view.brLen
                    radius: view.brThick / 2
                    color: view.accent
                    anchors.top: corner.bottomSide ? undefined : parent.top
                    anchors.bottom: corner.bottomSide ? parent.bottom : undefined
                    anchors.left: corner.rightSide ? undefined : parent.left
                    anchors.right: corner.rightSide ? parent.right : undefined
                }
            }
        }

        Column {
            visible: !root.choosing
            anchors.centerIn: parent
            width: parent.width - 44 * root.s
            spacing: 7 * root.s

            Item {
                anchors.horizontalCenter: parent.horizontalCenter
                width: 26 * root.s
                height: 26 * root.s

                GlyphIcon {
                    anchors.fill: parent
                    stroke: 2
                    color: view.accent
                    name: view.bad ? "close"
                        : (view.working ? "reboot"
                        : (root.stage === "done" || root.stage === "sent" ? "check" : "download"))

                    RotationAnimation on rotation {
                        running: view.working
                        loops: Animation.Infinite
                        from: 0
                        to: 360
                        duration: 900
                    }
                    onNameChanged: if (!view.working) rotation = 0
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: root.stage === "bad" ? "Can't install this"
                    : root.stage === "sending" ? "Sending to " + root.sendTo
                    : root.stage === "sent" ? "Sent to " + root.sendTo
                    : root.stage === "unsent" ? "Not sent to " + root.sendTo
                    : root.stage === "fail" ? "Install failed"
                    : root.stage === "asking" ? (root.unsigned ? "Install anyway?" : "Install and run?")
                    : root.stage === "installing" ? "Installing"
                        + (root.pct.length > 0 ? " " + root.pct : "")
                        + (root.seconds >= 3 ? "  " + Math.floor(root.seconds / 60) + ":" + String(root.seconds % 60).padStart(2, "0") : "")
                    : root.stage === "done" ? (root.failed ? "Installed, some failed"
                        : !root.installedApp && root.kind === "wallpaper" ? "Wallpaper set"
                        : !root.installedApp && root.kind === "font" ? "Font installed"
                        : root.action === "updated" ? "Updated"
                        : root.action === "reinstalled" ? "Reinstalled" : "Installed")
                    : "Drop to install"
                color: Theme.cream
                font.family: Theme.font
                font.pixelSize: 13 * root.s
                font.weight: Font.Medium
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: root.stage === "installing" && root.line.length > 0 ? root.line
                    : root.stage === "unsent" || (root.stage === "fail" && root.error) ? root.error : root.name
                textFormat: Text.PlainText
                color: Theme.subtle
                font.family: Theme.font
                font.pixelSize: 11 * root.s
                elide: root.stage === "fail" ? Text.ElideRight : Text.ElideMiddle
                wrapMode: root.stage === "fail" ? Text.Wrap : Text.NoWrap
                maximumLineCount: root.stage === "fail" ? 2 : 1
            }

            Text {
                visible: root.stage === "asking"
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: root.unsigned ? root.error : "It can reach all your files"
                color: Theme.textFaint
                font.family: Theme.font
                font.pixelSize: 11 * root.s
                elide: Text.ElideRight
            }

            Row {
                visible: root.stage === "asking"
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 8 * root.s

                Button {
                    s: root.s
                    kind: "ghost"
                    text: "Cancel"
                    onClicked: root.decline()
                }
                Button {
                    s: root.s
                    kind: "primary"
                    text: "Install"
                    onClicked: root.unsigned ? root.installAnyway() : root.install()
                }
            }
        }

        Text {
            id: carried
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            visible: root.choosing
            horizontalAlignment: Text.AlignHCenter
            text: root.name
            textFormat: Text.PlainText
            color: Theme.subtle
            font.family: Theme.font
            font.pixelSize: 11 * root.s
            elide: Text.ElideMiddle
            maximumLineCount: 1
        }

        Grid {
            id: tiles
            anchors.bottom: parent.bottom
            anchors.horizontalCenter: parent.horizontalCenter
            visible: root.choosing
            columns: root.perRow
            spacing: 8 * root.s

            Repeater {
                model: root.choosing ? root.zones : []

                Rectangle {
                    id: tile
                    required property var modelData
                    required property int index
                    readonly property bool lit: index === root.zoneAt
                    objectName: "dropTile"
                    property string text: modelData.name
                    width: ((root.wantW - 22) * root.s - (root.perRow - 1) * tiles.spacing) / root.perRow
                    height: 74 * root.s
                    radius: Theme.r.l * root.s
                    color: lit ? Qt.alpha(Theme.vermLit, 0.16) : Theme.tileBg
                    border.width: 1
                    border.color: lit ? Qt.alpha(Theme.vermLit, 0.5) : Theme.border
                    Behavior on color { ColorAnimation { duration: 100; easing.type: Easing.OutCubic } }

                    Column {
                        anchors.centerIn: parent
                        width: parent.width - 12 * root.s
                        spacing: 5 * root.s

                        GlyphIcon {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: 18 * root.s
                            height: 18 * root.s
                            name: tile.modelData.glyph
                            color: tile.lit ? Theme.vermLit : Theme.iconDim
                        }
                        Text {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            text: tile.modelData.name
                            textFormat: Text.PlainText
                            color: tile.lit ? Theme.cream : Theme.subtle
                            font.family: Theme.font
                            font.pixelSize: 11 * root.s
                            font.weight: Font.DemiBold
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }
    }
}
