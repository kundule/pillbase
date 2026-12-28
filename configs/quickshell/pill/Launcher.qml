pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import "Singletons"
import "lib/fuzzy.js" as Fuzzy
import "lib/calc.js" as Calc

/**
 * Launcher: fuzzy app search ranked by launch frequency (usage file shared with the standalone launcher). Tab lists what else
 * the selected app offers ("New private window"); a search finds those by name too, below the apps. A leading slash or Ctrl+F
 * switches to the Files tab (LauncherFiles.qml), Ctrl+F or Backspace in the empty field back.
 */
PillSurface {
    id: root

    mTop: Theme.inset.top
    mLeft: Theme.inset.side
    mRight: Theme.inset.side
    mBottom: Theme.inset.bottom

    property string query: ""
    property int selectedIndex: 0
    property var usage: ({})

    /** Whether the Files tab is up instead of the apps. */
    property bool files: false
    function showFiles(on) {
        openId = "";
        selectedIndex = 0;
        files = on;
        focusField();
    }

    /** A query that is a real calculation (not a lone number or "python3") shows a result row; lib/calc.js never evals. */
    readonly property var calc: Calc.evaluate(query)
    readonly property bool calcActive: calc.ok && !files
    property bool calcCopied: false
    onQueryChanged: calcCopied = false

    function copyResult() {
        if (!root.calcActive)
            return;
        Quickshell.execDetached(["sh", "-c", "printf '%s' \"$1\" | wl-copy", "_", root.calc.display]);
        root.calcCopied = true;
    }

    /** Row index currently in AppImage edit mode (rename plus armed delete), -1 when none. */
    property int editIndex: -1

    readonly property string appimageScript: Quickshell.env("HOME") + "/.config/hypr/scripts/app-install.sh"
    readonly property string guardScript: Quickshell.env("HOME") + "/.config/hypr/scripts/launch-guard.sh"

    /** execute() fails silently, so the guard script watches startup and toasts a crash with its stderr. */
    function launch(entry, action) {
        const what = action || entry;
        if (!what.command || what.command.length === 0) {
            what.execute();
            return;
        }
        // Terminal=true entries (cachy-update, htop...) need a tty, or sudo and TUIs fail with no window.
        const cmd = entry.runInTerminal ? [Quickshell.env("TERMINAL") || "ghostty", "-e"].concat(what.command) : what.command;
        Quickshell.execDetached(["bash", root.guardScript, action ? entry.name + ": " + action.name : entry.name, what.icon || entry.icon || "", entry.workingDirectory || ""].concat(cmd));
    }

    function appimageSlug(entry) {
        // ricelin-: AppImages installed before the rename
        const m = /^(?:pillbase|ricelin)-(.+)$/.exec(entry && entry.id || "");
        return m ? m[1] : "";
    }

    Process { id: appimageProc }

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

    readonly property string usageFile: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/pillbase/launcher-usage.json"

    property var allEntries: []
    /** Apps arrive one by one, so a change is read once they are all in: a new list each time froze the first opening. */
    function readApps() {
        allEntries = DesktopEntries.applications.values.filter(e => e && !e.noDisplay);
    }
    Connections {
        target: DesktopEntries.applications
        function onValuesChanged() { Qt.callLater(root.readApps); }
    }
    readonly property int totalCount: allEntries.length

    /** Id of the app whose actions are listed instead of the search, empty for none. */
    property string openId: ""
    readonly property var openRows: {
        const app = openId.length ? allEntries.find(e => e && e.id === openId) : null;
        return app ? Fuzzy.actionsOf(app).map(a => ({ app: app, action: a })) : [];
    }
    /** An app that is removed or updated while its actions are open. */
    onOpenRowsChanged: if (openId.length && openRows.length === 0) Qt.callLater(() => { if (root.openRows.length === 0) root.openId = ""; })

    /** Rows of the list: { app, action }, where action is null for the app itself. */
    readonly property var results: files ? [] : openRows.length ? openRows
        : Fuzzy.rank(allEntries, query, usage).map(e => ({ app: e, action: null })).concat(Fuzzy.rankActions(allEntries, query, usage))

    function openActions(index) {
        const row = results[index];
        if (calcActive || openId.length || !row || !row.app || row.action || !row.app.id || Fuzzy.actionsOf(row.app).length === 0)
            return false;
        openId = row.app.id;
        selectedIndex = 0;
        list.positionViewAtBeginning();
        return true;
    }

    function moreOf() { return files ? fileTab.openActions(fileTab.selectedIndex) : openActions(selectedIndex); }

    /** Back to the search, on the app the actions belong to. */
    function back() {
        if (files)
            return fileTab.back();
        if (!openId.length)
            return false;
        const id = openId;
        openId = "";
        selectedIndex = Math.max(0, results.findIndex(r => r.app && !r.action && r.app.id === id));
        list.positionViewAtIndex(selectedIndex, ListView.Contain);
        return true;
    }

    readonly property real rowH: 38 * s
    readonly property real rowGap: 5 * s

    /** Whole rows that fit between the divider (or calc row) and the hint, so no row is ever cut. */
    readonly property int rowsFit: {
        var top = (calcActive ? calcRow.y + calcRow.height : divider.y + divider.height) + 6 * s;
        var bottom = hint.visible ? hint.y - Theme.sp.s * s : height;
        return Math.max(0, Math.floor((bottom - top + rowGap) / (rowH + rowGap)));
    }

    function focusField() { search.input.forceActiveFocus(); }

    function mapCategory(raw) {
        const order = [
            ["TerminalEmulator", "Terminal"], ["WebBrowser", "Browser"],
            ["InstantMessaging", "Chat"], ["Audio", "Media"], ["AudioVideo", "Media"],
            ["Video", "Media"], ["Game", "Game"], ["Development", "Dev"],
            ["Graphics", "Graphics"], ["Office", "Office"], ["Settings", "System"],
            ["System", "System"], ["Utility", "Tool"], ["Network", "Net"]
        ];
        const cats = String(raw).split(/[;,]/);
        for (let i = 0; i < order.length; i++)
            if (cats.includes(order[i][0]))
                return order[i][1];
        return "";
    }

    function move(delta) {
        if (results.length === 0)
            return;
        selectedIndex = Math.max(0, Math.min(results.length - 1, selectedIndex + delta));
        list.positionViewAtIndex(selectedIndex, ListView.Contain);
    }

    function activate() {
        if (root.calcActive) {
            root.copyResult();
            return;
        }
        if (results.length === 0 || selectedIndex < 0 || selectedIndex >= results.length)
            return;
        var entry = results[selectedIndex].app;
        if (entry) {
            if (entry.id) {
                root.usage[entry.id] = (root.usage[entry.id] || 0) + 1;
                usageStore.setText(JSON.stringify(root.usage));
            }
            root.launch(entry, results[selectedIndex].action);
        }
        root.requestClose();
    }

    onActiveChanged: {
        if (active) {
            query = "";
            search.text = "";
            files = false;
            openId = "";
            selectedIndex = 0;
            Qt.callLater(root.focusField);
        }
    }
    onResultsChanged: {
        if (selectedIndex >= results.length)
            selectedIndex = 0;
        editIndex = -1;
    }

    FileView {
        id: usageStore
        path: root.usageFile
        blockLoading: true
        atomicWrites: true
        printErrors: false
    }

    Component.onCompleted: {
        readApps();
        var raw = usageStore.text();
        try {
            root.usage = raw && raw.length ? JSON.parse(raw) : ({});
        } catch (e) {
            root.usage = ({});
        }
    }

    SearchField {
        id: search
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        s: root.s
        kanji: "探"
        placeholder: root.files ? "Search files" : "Search apps"
        counterText: root.files ? fileTab.counterText : root.openRows.length ? root.openRows.length + (root.openRows.length === 1 ? " action" : " actions") : root.results.length + " / " + root.totalCount
        onTextChanged: {
            if (!root.files && text[0] === "/") {
                root.showFiles(true);
                text = text.substring(1);
                return;
            }
            root.openId = "";
            root.query = text;
            root.selectedIndex = 0;
        }
        onMoved: (d) => root.files ? fileTab.move(d) : root.move(d)
        onAccepted: root.files ? fileTab.activate() : root.activate()
        onDismissed: if (!root.back()) root.requestClose()
        onKeyPressed: (e) => {
            const ctrl = e.modifiers === Qt.ControlModifier;
            if (e.key === Qt.Key_F && ctrl) {
                if (!e.isAutoRepeat)
                    root.showFiles(!root.files);
                e.accepted = true;
                return;
            }
            if (root.files) {
                if (e.key === Qt.Key_Backspace && input.length === 0 && !e.isAutoRepeat) {
                    root.showFiles(false);
                    e.accepted = true;
                } else if ((e.key === Qt.Key_Return || e.key === Qt.Key_Enter) && (e.modifiers & Qt.ControlModifier)) {
                    fileTab.run("show");
                    e.accepted = true;
                } else if (e.key === Qt.Key_C && ctrl && input.selectedText.length === 0) {
                    fileTab.run("copy");
                    e.accepted = true;
                }
                if (e.accepted)
                    return;
            }
            const atEnd = input.cursorPosition === input.length && input.selectedText.length === 0 && e.modifiers === Qt.NoModifier;
            if (e.key === Qt.Key_Tab || e.key === Qt.Key_Backtab) {
                if (!root.back() && e.key === Qt.Key_Tab)
                    root.moreOf();
                e.accepted = true;
            } else if (e.key === Qt.Key_Right && atEnd) {
                e.accepted = root.moreOf();
            } else if (e.key === Qt.Key_Left && atEnd) {
                e.accepted = root.back();
            }
        }

        SettingsSeg {
            anchors.verticalCenter: parent.verticalCenter
            s: root.s
            options: [{ label: "Apps", value: false }, { label: "Files", value: true }]
            value: root.files
            onPicked: (v) => root.showFiles(v)
        }
    }

    LauncherFiles {
        id: fileTab
        anchors.top: divider.bottom
        anchors.topMargin: 6 * root.s
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        visible: root.files
        s: root.s
        on: root.active && root.files
        query: root.files ? root.query : ""
        onFinished: root.requestClose()
    }

    Rectangle {
        id: divider
        anchors.top: search.bottom
        anchors.topMargin: 8 * root.s
        anchors.left: parent.left
        anchors.right: parent.right
        height: 1
        color: Theme.hair
    }

    Item {
        id: calcRow
        visible: root.calcActive
        anchors.top: divider.bottom
        anchors.topMargin: 6 * root.s
        anchors.left: parent.left
        anchors.right: parent.right
        height: visible ? 44 * root.s : 0

        Rectangle {
            anchors.fill: parent
            radius: Theme.r.m * root.s
            color: calcArea.pressed ? Theme.hair : Theme.frameBg
            border.width: 1
            border.color: Theme.frameBorder
            Behavior on color { ColorAnimation { duration: 100; easing.type: Easing.OutCubic } }
        }

        MouseArea {
            id: calcArea
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: root.copyResult()
        }

        Item {
            anchors.fill: parent
            anchors.leftMargin: Theme.sp.m * root.s
            anchors.rightMargin: Theme.sp.m * root.s

            Column {
                anchors.left: parent.left
                anchors.right: copyHint.left
                anchors.rightMargin: 8 * root.s
                anchors.verticalCenter: parent.verticalCenter
                spacing: 1 * root.s

                Text {
                    width: parent.width
                    text: "= " + root.calc.display
                    color: Theme.bright
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.title * root.s
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                }
                Text {
                    width: parent.width
                    text: root.query
                    color: Theme.textFaint
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * root.s
                    elide: Text.ElideRight
                }
            }

            Text {
                id: copyHint
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: root.calcCopied ? "Copied" : "↵ Copy"
                color: root.calcCopied ? Theme.textFaint : Theme.vermLit
                font.family: Theme.font
                font.pixelSize: Theme.fs.meta * root.s
            }
        }
    }

    EmptyState {
        anchors.horizontalCenter: parent.horizontalCenter
        y: list.y + Theme.sp.l * root.s
        visible: root.results.length === 0 && !root.calcActive && !root.files
        s: root.s
        glyph: "app-window"
        text: root.query.length ? "No matches" : "No apps found"
    }

    ListView {
        id: list
        anchors.top: root.calcActive ? calcRow.bottom : divider.bottom
        anchors.topMargin: 6 * root.s
        anchors.left: parent.left
        anchors.right: parent.right
        height: root.rowsFit * root.rowH + Math.max(0, root.rowsFit - 1) * root.rowGap
        spacing: root.rowGap
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        snapMode: ListView.SnapToItem
        model: root.results.length

        delegate: Item {
            id: appRow
            required property int index
            width: list.width
            height: root.rowH

            readonly property var item: root.results[index]
            readonly property var entry: item ? item.app : null
            readonly property var action: item ? item.action : null
            readonly property bool hasActions: !!entry && !action && !root.calcActive && Fuzzy.actionsOf(entry).length > 0
            readonly property bool selected: index === root.selectedIndex
            readonly property bool isAppImage: !action && root.appimageSlug(entry) !== ""
            readonly property bool editing: root.editIndex === index && isAppImage
            property bool armed: false
            onEditingChanged: if (!editing) armed = false

            readonly property string secondary: {
                if (!entry)
                    return "";
                if (action)
                    return entry.name;
                if (entry.genericName && entry.genericName.length > 0)
                    return entry.genericName;
                if (entry.categories && entry.categories.length > 0)
                    return root.mapCategory(entry.categories);
                return "";
            }

            Rectangle {
                anchors.fill: parent
                radius: Theme.r.m * root.s
                visible: appRow.selected || rowArea.containsMouse
                color: rowArea.pressed ? Theme.hair : (appRow.selected ? Theme.frameBg : Qt.alpha(Theme.cream, 0.03))
                border.width: appRow.selected ? 1 : 0
                border.color: Theme.frameBorder
            }

            MouseArea {
                id: rowArea
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: (m) => {
                    var g = rowArea.mapToItem(null, m.x, m.y);
                    if (g.x !== root.lastPointer.x || g.y !== root.lastPointer.y) {
                        root.lastPointer = Qt.point(g.x, g.y);
                        root.selectedIndex = appRow.index;
                    }
                }
                onClicked: (m) => {
                    if (m.button === Qt.RightButton) {
                        if (appRow.isAppImage)
                            root.editIndex = appRow.editing ? -1 : appRow.index;
                        else if (!root.back())
                            root.openActions(appRow.index);
                        return;
                    }
                    if (appRow.editing)
                        return;
                    root.selectedIndex = appRow.index;
                    root.activate();
                }
            }

            Item {
                anchors.fill: parent
                anchors.leftMargin: Theme.sp.m * root.s
                anchors.rightMargin: Theme.sp.m * root.s

                Rectangle {
                    id: iconBg
                    anchors.verticalCenter: parent.verticalCenter
                    width: 22 * root.s
                    height: width
                    radius: Theme.r.xs * root.s
                    color: Theme.frameBg
                    visible: !(icon.status === Image.Ready && icon.source != "")
                }
                Image {
                    id: icon
                    anchors.fill: iconBg
                    sourceSize.width: Math.round(40 * root.s)
                    sourceSize.height: Math.round(40 * root.s)
                    fillMode: Image.PreserveAspectFit
                    asynchronous: true
                    smooth: true
                    visible: status === Image.Ready && source != ""
                    source: {
                        if (!appRow.entry || !appRow.entry.icon)
                            return "";
                        var ic = appRow.entry.icon;
                        if (root.appimageSlug(appRow.entry) !== "" && ic.indexOf("/") === 0)
                            return "file://" + ic;
                        return Quickshell.iconPath(ic, true);
                    }
                }

                TextMetrics {
                    id: retMetrics
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.body * root.s
                    text: "↵"
                }
                Text {
                    id: ret
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.right: parent.right
                    text: retMetrics.text
                    color: Theme.vermLit
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.body * root.s
                    visible: appRow.selected && !appRow.editing
                    width: visible ? retMetrics.advanceWidth + 6 * root.s : 0
                    horizontalAlignment: Text.AlignRight
                }

                /** Shows on the selected row that Tab has more to offer. */
                Row {
                    id: more
                    objectName: visible ? "launcherMore" : ""
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.right: ret.left
                    visible: appRow.selected && appRow.hasActions && !appRow.editing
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
                    onClicked: root.openActions(appRow.index)
                }

                GlyphIcon {
                    id: trashGlyph
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.right: parent.right
                    width: appRow.editing ? 16 * root.s : 0
                    height: 16 * root.s
                    visible: appRow.editing
                    stroke: 2
                    name: "trash"
                    color: appRow.armed ? Theme.danger : Theme.iconDim

                    MouseArea {
                        anchors.fill: parent
                        anchors.margins: -6 * root.s
                        enabled: appRow.editing
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (!appRow.armed) {
                                appRow.armed = true;
                                return;
                            }
                            var slug = root.appimageSlug(appRow.entry);
                            if (slug) {
                                appimageProc.command = ["bash", root.appimageScript, "remove", slug];
                                appimageProc.running = true;
                            }
                            root.editIndex = -1;
                        }
                    }
                }

                Column {
                    anchors.left: iconBg.right
                    anchors.leftMargin: 10 * root.s
                    anchors.right: appRow.editing ? trashGlyph.left : more.left
                    anchors.rightMargin: 8 * root.s
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 1 * root.s

                    Item {
                        width: parent.width
                        height: nameText.implicitHeight

                        Text {
                            id: nameText
                            anchors.fill: parent
                            visible: !appRow.editing
                            text: appRow.action ? appRow.action.name : appRow.entry ? appRow.entry.name : ""
                            textFormat: Text.PlainText
                            color: Theme.cream
                            font.family: Theme.font
                            font.pixelSize: Theme.fs.body * root.s
                            font.weight: appRow.selected ? Font.DemiBold : Font.Normal
                            elide: Text.ElideRight
                        }
                        TextInput {
                            id: nameEdit
                            anchors.fill: parent
                            visible: appRow.editing
                            text: appRow.entry ? appRow.entry.name : ""
                            color: Theme.bright
                            font.family: Theme.font
                            font.pixelSize: Theme.fs.body * root.s
                            selectByMouse: true
                            clip: true
                            onVisibleChanged: if (visible) {
                                selectAll();
                                forceActiveFocus();
                            }
                            onEditingFinished: {
                                var slug = root.appimageSlug(appRow.entry);
                                var nm = nameEdit.text.trim();
                                if (slug && nm.length > 0 && nm !== appRow.entry.name) {
                                    appimageProc.command = ["bash", root.appimageScript, "rename", slug, nm];
                                    appimageProc.running = true;
                                }
                                root.editIndex = -1;
                            }
                        }
                    }
                    Text {
                        id: sec
                        width: parent.width
                        visible: appRow.secondary.length > 0
                        text: appRow.secondary
                        textFormat: Text.PlainText
                        color: appRow.selected ? Theme.subtle : Theme.textFaint
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.meta * root.s
                        elide: Text.ElideRight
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

    /** Quiet nudge so the drag-to-install gesture is discoverable at all. */
    Row {
        id: hint
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Theme.sp.xxs * root.s
        spacing: 5 * root.s
        visible: !root.files && (root.openRows.length > 0 || (root.query.length === 0 && root.editIndex === -1))

        GlyphIcon {
            anchors.verticalCenter: parent.verticalCenter
            width: 12 * root.s
            height: 12 * root.s
            stroke: 1.7
            name: root.openRows.length ? "chevron-left" : "download"
            color: Theme.textFaint
        }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: root.openRows.length ? "Tab goes back" : "Drag an AppImage onto the pill"
            color: Theme.textFaint
            font.family: Theme.font
            font.pixelSize: Theme.fs.meta * root.s
        }
    }
}
