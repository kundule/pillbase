pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import "Singletons"

/**
 * Ask AI: acts on the text highlighted in the window below with a local model, or does what is typed: open a program, find
 * a file, read a log, look something up, set a timer. 1 to 6 run an action while the field is empty, Enter runs a typed
 * instruction, says yes to a command or puts the answer in place of the highlighted text, Ctrl+Enter asks Claude.
 */
PillSurface {
    id: root

    mTop: Theme.inset.top
    mLeft: Theme.inset.side
    mRight: Theme.inset.side
    mBottom: Theme.inset.bottom

    implicitHeight: col.implicitHeight

    readonly property var acts: [
        { key: "fix", label: "Fix" },
        { key: "rewrite", label: "Rewrite" },
        { key: "shorten", label: "Shorten" },
        { key: "summarise", label: "Summarise" },
        { key: "explain", label: "Explain" },
        { key: "translate", label: "To " + TextAi.language }
    ]
    readonly property bool hasText: TextAi.source.length > 0
    readonly property bool hasImage: TextAi.image.length > 0
    /** Reading a part of the screen in another language: no conversation, and nothing typed goes to the agent. */
    readonly property bool translating: TextAi.translating
    readonly property bool talked: TextAi.history.length > 0 || TextAi.result.length > 0
    readonly property bool asking: TextAi.confirm.length > 0
    readonly property bool picking: TextAi.picks.length > 0
    readonly property bool ready: !TextAi.busy && TextAi.result.length > 0 && TextAi.error.length === 0
    /** Summaries and explanations are for reading; pasting over the text they came from would lose it. */
    readonly property bool edits: hasText && TextAi.steps.length === 0 && TextAi.manual.length === 0 && TextAi.action !== "summarise" && TextAi.action !== "explain"
    readonly property string preview: TextAi.source.replace(/\s+/g, " ").trim()

    ameForm: "off"

    function accept() {
        const t = field.text.trim();
        if (asking) {
            if (t.length === 0)
                TextAi.answer(true);
        } else if (picking) {
            if (t.length > 0) {
                TextAi.pickByText(t);
                field.text = "";
            } else {
                TextAi.pick(0);
            }
        } else if (translating) {
            if (t.length > 0) {
                TextAi.translateInto(t);
                field.text = "";
            } else if (ready) {
                copy();
            }
        } else if (t.length > 0) {
            if (TextAi.start("custom", t))
                field.text = "";
        } else if (hasImage && !TextAi.busy && TextAi.action.length === 0) {
            TextAi.start("custom", "");
        } else if (ready) {
            edits ? replace() : copy();
        }
    }

    function replace() {
        TextAi.replace();
        root.requestClose();
        TextAi.startOver();
    }

    function copy() {
        TextAi.copy();
        root.requestClose();
    }

    function look() {
        root.requestClose();
        TextAi.look("region");
    }

    function translate() {
        root.requestClose();
        TextAi.look("translate");
    }

    function askClaude() {
        TextAi.askClaude(field.text.trim());
        root.requestClose();
    }

    /** Esc says no to a waiting command or list before it closes anything. */
    function back() {
        if (picking) {
            TextAi.pick(-1);
            return true;
        }
        if (!asking)
            return false;
        TextAi.answer(false);
        return true;
    }

    Connections {
        target: TextAi
        enabled: root.active
        function onFinished() { closeSoon.restart(); }
    }

    Timer {
        id: closeSoon
        interval: 900
        onTriggered: if (root.active && field.text.length === 0 && !TextAi.busy) root.requestClose()
    }

    onActiveChanged: {
        if (active) {
            TextAi.open();
            field.text = TextAi.draft;
            Qt.callLater(() => field.input.forceActiveFocus());
        } else {
            TextAi.close(field.text);
        }
    }

    Column {
        id: col
        width: root.width
        spacing: Theme.sp.m * root.s

        Item {
            width: parent.width
            height: head.height

            SurfaceHeader {
                id: head
                s: root.s
                glyph: "文"
                title: root.translating ? "Translate" : "Ask AI"
            }

            Text {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, parent.width * 0.6)
                elide: Text.ElideRight
                text: TextAi.model
                color: modelArea.containsMouse && TextAi.models.length > 1 ? Theme.cream : Theme.textFaint
                font.family: Theme.font
                font.pixelSize: Theme.fs.meta * root.s

                Tooltip {
                    s: root.s
                    placement: "below"
                    title: "Switch model"
                    show: modelArea.containsMouse && TextAi.models.length > 1
                }

                MouseArea {
                    id: modelArea
                    anchors.fill: parent
                    anchors.margins: -5 * root.s
                    enabled: !TextAi.busy
                    hoverEnabled: true
                    cursorShape: TextAi.models.length > 1 ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: TextAi.nextModel()
                }
            }
        }

        Text {
            width: parent.width - (root.hasText ? 24 * root.s : 0)
            visible: !root.hasImage && !root.translating
            text: TextAi.loading ? "Reading the highlighted text…"
                : root.hasText ? root.preview : "Ask something, or say what to do: open a program, find a file, check a log, set a timer."
            color: root.hasText ? Theme.subtle : Theme.textFaint
            wrapMode: Text.Wrap
            maximumLineCount: 2
            elide: Text.ElideRight
            textFormat: Text.PlainText
            font.family: Theme.font
            font.pixelSize: Theme.fs.meta * root.s

            GlyphIcon {
                visible: root.hasText
                x: col.width - width
                width: 11 * root.s
                height: width
                name: "close"
                stroke: 2
                color: dropArea.containsMouse ? Theme.vermLit : Theme.iconDim

                Tooltip {
                    s: root.s
                    placement: "below"
                    title: "Ask without this text"
                    show: dropArea.containsMouse
                }

                MouseArea {
                    id: dropArea
                    anchors.fill: parent
                    anchors.margins: -6 * root.s
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        TextAi.dropSource();
                        field.input.forceActiveFocus();
                    }
                }
            }
        }

        Item {
            width: parent.width
            height: 110 * root.s
            visible: root.hasImage

            Image {
                id: picture
                anchors.left: parent.left
                height: parent.height
                width: Math.min(parent.width - 24 * root.s, implicitHeight > 0 ? height * implicitWidth / implicitHeight : 0)
                source: root.hasImage ? "file://" + TextAi.image + "?" + TextAi.imageRev : ""
                sourceSize.height: 400
                fillMode: Image.PreserveAspectFit
                horizontalAlignment: Image.AlignLeft
                asynchronous: true
                cache: false
            }

            GlyphIcon {
                visible: !root.translating
                anchors.right: parent.right
                width: 11 * root.s
                height: width
                name: "close"
                stroke: 2
                color: dropPicture.containsMouse ? Theme.vermLit : Theme.iconDim

                MouseArea {
                    id: dropPicture
                    anchors.fill: parent
                    anchors.margins: -6 * root.s
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        TextAi.dropSource();
                        field.input.forceActiveFocus();
                    }
                }
            }
        }

        Flow {
            width: parent.width
            visible: root.hasText
            spacing: Theme.sp.xs * root.s

            Repeater {
                model: root.acts

                Button {
                    required property var modelData
                    required property int index
                    s: root.s
                    text: (index + 1) + "  " + modelData.label
                    lit: TextAi.action === modelData.key
                    enabled: !TextAi.busy && TextAi.model.length > 0
                    onClicked: TextAi.start(modelData.key)
                }
            }
        }

        SearchField {
            id: field
            width: parent.width
            s: root.s
            fontSize: Theme.fs.body
            showCursor: true
            restOpacity: 0.4
            catchEscape: false
            placeholder: root.translating ? "In " + TextAi.language + ". Type another language"
                : root.picking ? "Press a number, or say which one" : root.hasImage ? "Ask about it, or press Enter to have it explained"
                : root.hasText ? "Or say what to do with it" : TextAi.history.length > 0 ? "Ask a follow-up" : "Ask anything"
            onAccepted: root.accept()
            onKeyPressed: (e) => {
                const n = e.key - Qt.Key_1;
                if ((e.key === Qt.Key_Return || e.key === Qt.Key_Enter) && (e.modifiers & Qt.ControlModifier)) {
                    if (!root.translating)
                        root.askClaude();
                    e.accepted = true;
                } else if (field.text.length === 0 && root.picking && n >= 0 && n < TextAi.picks.length && !(e.modifiers & ~Qt.KeypadModifier)) {
                    TextAi.pick(n);
                    e.accepted = true;
                } else if (field.text.length === 0 && root.hasText && n >= 0 && n < root.acts.length && !(e.modifiers & ~Qt.KeypadModifier)) {
                    TextAi.start(root.acts[n].key);
                    e.accepted = true;
                } else if (e.key === Qt.Key_C && (e.modifiers & Qt.ControlModifier) && root.ready && field.input.selectedText.length === 0) {
                    root.copy();
                    e.accepted = true;
                }
            }
        }

        Flow {
            width: parent.width
            visible: !TextAi.busy
            spacing: Theme.sp.xs * root.s

            Button {
                s: root.s
                visible: root.talked && !root.translating
                kind: "ghost"
                text: "Start over"
                onClicked: {
                    TextAi.forget();
                    field.text = "";
                    field.input.forceActiveFocus();
                }
            }

            Button {
                s: root.s
                visible: !root.translating
                kind: "ghost"
                text: "Look at the screen"
                onClicked: root.look()
            }
            Button {
                s: root.s
                kind: "ghost"
                text: root.translating ? "Another area" : "Translate an area"
                onClicked: root.translate()
            }
            Button {
                s: root.s
                visible: TextAi.older.length > 0 && !root.hasText && !root.hasImage && !root.translating
                kind: "ghost"
                text: "Use last highlighted text"
                onClicked: {
                    TextAi.useOlder();
                    field.input.forceActiveFocus();
                }
            }
            Button {
                s: root.s
                visible: TextAi.imageCopied && !root.hasImage && !root.translating
                kind: "ghost"
                text: "Use copied image"
                onClicked: {
                    TextAi.look("copied");
                    field.input.forceActiveFocus();
                }
            }
            Button {
                s: root.s
                visible: !root.translating && (field.text.trim().length > 0 || root.hasText || root.hasImage || TextAi.instruction.length > 0)
                kind: "ghost"
                text: "Ask Claude online  ctrl ↵"
                onClicked: root.askClaude()
            }
        }

        Text {
            width: parent.width
            visible: TextAi.action === "custom" && TextAi.instruction.length > 0
            text: "›  " + TextAi.instruction
            color: Theme.subtle
            wrapMode: Text.Wrap
            maximumLineCount: 2
            elide: Text.ElideRight
            textFormat: Text.PlainText
            font.family: Theme.font
            font.pixelSize: Theme.fs.meta * root.s
        }

        Column {
            width: parent.width
            visible: TextAi.steps.length > 0
            spacing: Theme.sp.xxs * root.s

            Repeater {
                model: TextAi.steps

                Text {
                    required property string modelData
                    width: col.width
                    text: "✓  " + modelData
                    color: Theme.textFaint
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * root.s
                }
            }
        }

        Text {
            width: parent.width
            visible: text.length > 0
            text: TextAi.error.length > 0 ? TextAi.error
                : root.asking ? ""
                : root.picking ? "Which one?"
                : TextAi.busy && TextAi.steps.length > 0 && TextAi.result.length === 0 ? "Working…"
                : TextAi.busy && TextAi.result.length === 0 ? "Thinking… the first answer takes a few seconds while the model loads" : ""
            color: TextAi.error.length > 0 ? Theme.danger : Theme.textFaint
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            font.family: Theme.font
            font.pixelSize: Theme.fs.meta * root.s
        }

        Item {
            width: parent.width
            visible: TextAi.result.length > 0
            height: Math.min(answer.implicitHeight, 260 * root.s)

            Flickable {
                id: flick
                anchors.fill: parent
                contentHeight: answer.implicitHeight
                clip: true
                interactive: contentHeight > height
                boundsBehavior: Flickable.StopAtBounds

                Text {
                    id: answer
                    width: flick.width
                    text: TextAi.result
                    color: Theme.cream
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    lineHeight: 1.15
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.body * root.s
                }
            }

            WheelScroller {
                anchors.fill: parent
                s: root.s
                flick: flick
            }
        }

        Rectangle {
            readonly property string command: root.asking ? TextAi.confirm : TextAi.manual
            width: parent.width
            visible: command.length > 0
            height: ask.implicitHeight + 20 * root.s
            radius: Theme.r.m * root.s
            color: Theme.tileBg
            border.width: 1
            border.color: root.asking ? Theme.vermDim : Theme.border

            Column {
                id: ask
                x: 12 * root.s
                y: 10 * root.s
                width: parent.width - 24 * root.s
                spacing: Theme.sp.s * root.s

                Text {
                    width: parent.width
                    text: root.asking ? (TextAi.confirmTitle || "Run this?") : "Only you can run this one."
                    color: Theme.subtle
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * root.s
                }
                Text {
                    width: parent.width
                    text: ask.parent.command
                    color: Theme.cream
                    wrapMode: Text.WrapAnywhere
                    textFormat: Text.PlainText
                    font.family: "monospace"
                    font.pixelSize: Theme.fs.body * root.s
                }
                /** Written by the model, so it comes after the command and stays short: it must never push it out of sight. */
                Text {
                    width: parent.width
                    visible: text.length > 0
                    text: TextAi.why
                    color: Theme.subtle
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * root.s
                }
                Row {
                    spacing: Theme.sp.s * root.s

                    Button {
                        s: root.s
                        visible: root.asking
                        kind: "primary"
                        text: (TextAi.confirmGo || "Run") + "  ↵"
                        onClicked: TextAi.answer(true)
                    }
                    Button {
                        s: root.s
                        visible: root.asking
                        text: "No  esc"
                        onClicked: TextAi.answer(false)
                    }
                    Button {
                        s: root.s
                        visible: !root.asking
                        text: "Copy command"
                        onClicked: {
                            Quickshell.clipboardText = TextAi.manual;
                            root.requestClose();
                        }
                    }
                }
            }
        }

        Column {
            width: parent.width
            visible: root.picking
            spacing: Theme.sp.xxs * root.s

            Repeater {
                model: TextAi.picks

                Rectangle {
                    id: pickRow
                    required property var modelData
                    required property int index
                    width: col.width
                    height: 30 * root.s
                    radius: Theme.r.m * root.s
                    color: Theme.tileBg
                    border.width: 1
                    border.color: pickArea.containsMouse ? Theme.vermDim : Theme.border

                    Text {
                        id: pickName
                        x: 12 * root.s
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.min(implicitWidth, parent.width * 0.55)
                        text: (pickRow.index + 1) + "   " + pickRow.modelData.name
                        color: Theme.cream
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.body * root.s
                    }
                    Text {
                        anchors.left: pickName.right
                        anchors.leftMargin: 10 * root.s
                        anchors.right: parent.right
                        anchors.rightMargin: 12 * root.s
                        anchors.verticalCenter: parent.verticalCenter
                        horizontalAlignment: Text.AlignRight
                        text: (pickRow.modelData.by.length > 0 ? pickRow.modelData.by + "  ·  " : "") + pickRow.modelData.kind
                        color: Theme.subtle
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.meta * root.s
                    }
                    MouseArea {
                        id: pickArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            TextAi.pick(pickRow.index);
                            field.input.forceActiveFocus();
                        }
                    }
                }
            }

            Button {
                s: root.s
                kind: "ghost"
                text: "None of these  esc"
                onClicked: TextAi.pick(-1)
            }
        }

        Row {
            visible: (root.ready || TextAi.busy) && !root.asking && !root.picking
            spacing: Theme.sp.s * root.s

            Button {
                s: root.s
                visible: root.ready && root.edits
                kind: "primary"
                text: "Replace  ↵"
                onClicked: root.replace()
            }
            Button {
                s: root.s
                visible: root.ready
                kind: root.edits ? "secondary" : "primary"
                text: root.edits ? "Copy" : "Copy  ↵"
                onClicked: root.copy()
            }
            Button {
                s: root.s
                visible: root.ready
                kind: "ghost"
                text: "Try again"
                onClicked: TextAi.again()
            }
            Button {
                s: root.s
                visible: TextAi.busy
                kind: "ghost"
                text: "Stop"
                onClicked: TextAi.stop()
            }
        }

        Column {
            width: parent.width
            visible: Countdown.active
            spacing: Theme.sp.xs * root.s

            Repeater {
                model: Countdown.timers

                Item {
                    id: timerRow
                    required property var modelData
                    width: col.width
                    height: 20 * root.s

                    GlyphIcon {
                        id: timerIcon
                        anchors.verticalCenter: parent.verticalCenter
                        width: 13 * root.s
                        height: width
                        name: "stopwatch"
                        stroke: 2
                        color: Theme.vermLit
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: timerIcon.right
                        anchors.leftMargin: 8 * root.s
                        anchors.right: timerDrop.left
                        anchors.rightMargin: 8 * root.s
                        text: Countdown.remaining(timerRow.modelData) + "   " + (timerRow.modelData.name || "Timer")
                        color: Theme.subtle
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.meta * root.s
                        font.features: { "tnum": 1 }
                    }
                    GlyphIcon {
                        id: timerDrop
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        width: 11 * root.s
                        height: width
                        name: "close"
                        stroke: 2
                        color: timerArea.containsMouse ? Theme.vermLit : Theme.iconDim

                        MouseArea {
                            id: timerArea
                            anchors.fill: parent
                            anchors.margins: -5 * root.s
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: Countdown.remove(timerRow.modelData.endsAt)
                        }
                    }
                }
            }
        }
    }
}
