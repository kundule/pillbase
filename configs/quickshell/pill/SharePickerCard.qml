pragma ComponentBehavior: Bound

import QtQuick
import "Singletons"

/**
 * The share picker's card: screens, workspaces and windows out of sight by name, whether to remember, and the way out.
 */
Rectangle {
    id: card

    property real s: 1
    /** Width of the screen it is on. */
    property real room: 1920
    property var request: null
    property bool remember: false
    signal picked(var pick)
    signal remembered(bool on)
    /** The screen under the mouse in the list, or empty. */
    signal pointed(string name)

    readonly property var groups: {
        const r = request;
        if (!r)
            return [];
        const plain = name => name.replace(/^special:/, "");
        return [
            { label: "Screens", glyph: "monitor", items: r.outputs.map(o => ({ text: o.name, detail: o.w + " × " + o.h, screen: o.name, pick: { kind: "screen", name: o.name } })) },
            { label: "Workspaces", glyph: "layers", items: r.workspaces.map(w => ({ text: plain(w.name), detail: r.outputs.length > 1 ? w.outputs.join(", ") : "", screen: "", pick: { kind: "workspace", id: w.id } })) },
            { label: "Out of sight", glyph: "app-window", items: r.windows.filter(w => !w.box).map(w => ({ text: w.title || w.app, detail: w.workspace ? plain(w.workspace) : "", screen: "", pick: { kind: "window", id: w.id } })) }
        ].filter(g => g.items.length > 0);
    }

    width: Math.min(620 * s, room - 32 * s)
    height: body.y + body.height + Theme.sp.l * s
    radius: Theme.r.l * s
    gradient: Gradient {
        GradientStop { position: 0.0; color: Theme.cardTop }
        GradientStop { position: 1.0; color: Theme.cardBot }
    }
    border.width: 1
    border.color: Theme.border

    /** Clicks between the buttons share nothing. */
    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.AllButtons
    }

    component Label: Text {
        textFormat: Text.PlainText
        color: Theme.cream
        font.family: Theme.font
        font.pixelSize: Theme.fs.meta * card.s
    }

    component Choice: Rectangle {
        id: choice
        property string glyph: ""
        property string label: ""
        property string detail: ""
        readonly property alias hovered: hit.containsMouse
        signal clicked()

        width: line.width + 2 * Theme.sp.m * card.s
        height: 30 * card.s
        radius: Theme.r.m * card.s
        color: hit.containsMouse ? Qt.alpha(Theme.vermLit, 0.16) : Theme.tileBg
        border.width: 1
        border.color: hit.containsMouse ? Qt.alpha(Theme.vermLit, 0.5) : Theme.border
        scale: hit.pressed && !Motion.calm ? 0.97 : 1
        Behavior on color { ColorAnimation { duration: 100; easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: 100; easing.type: Easing.OutCubic } }

        Row {
            id: line
            anchors.centerIn: parent
            spacing: Theme.sp.s * card.s

            GlyphIcon {
                anchors.verticalCenter: parent.verticalCenter
                width: 14 * card.s
                height: 14 * card.s
                name: choice.glyph
                color: hit.containsMouse ? Theme.vermLit : Theme.iconDim
            }
            Label {
                objectName: "shareChoice"
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, 220 * card.s)
                elide: Text.ElideRight
                maximumLineCount: 1
                text: choice.label
                font.weight: Font.Bold
            }
            Label {
                anchors.verticalCenter: parent.verticalCenter
                visible: text.length > 0
                text: choice.detail
                color: Theme.textFaint
                font.features: { "tnum": 1 }
            }
        }

        MouseArea {
            id: hit
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: choice.clicked()
        }
    }

    Column {
        id: head
        x: Theme.inset.side * card.s
        y: Theme.inset.top * card.s
        spacing: Theme.sp.xxs * card.s

        Label {
            text: "An app wants to see your screen"
            font.pixelSize: Theme.fs.title * card.s
            font.weight: Font.Bold
        }
        Label {
            text: "Click a window or the desktop, or drag an area"
            color: Theme.subtle
        }
    }

    Row {
        anchors.right: parent.right
        anchors.rightMargin: Theme.inset.side * card.s
        anchors.verticalCenter: head.verticalCenter
        spacing: Theme.sp.s * card.s

        Label {
            anchors.verticalCenter: parent.verticalCenter
            text: "Don't ask this app again"
            color: Theme.subtle
        }
        LinkToggle {
            objectName: "shareRemember"
            anchors.verticalCenter: parent.verticalCenter
            s: card.s
            on: card.remember
            onToggled: card.remembered(!card.remember)
        }
        Choice {
            glyph: "close"
            label: "Cancel"
            detail: "Esc"
            onClicked: card.picked(null)
        }
    }

    Flickable {
        id: body
        x: Theme.inset.side * card.s
        y: head.y + head.height + Theme.sp.m * card.s
        width: card.width - 2 * x
        height: Math.min(contentHeight, 260 * card.s)
        contentHeight: list.height
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        Column {
            id: list
            width: body.width
            spacing: Theme.sp.m * card.s

            Repeater {
                model: card.groups

                Column {
                    id: group
                    required property var modelData
                    width: list.width
                    spacing: Theme.sp.xs * card.s

                    Label {
                        text: group.modelData.label
                        color: Theme.textFaint
                        font.weight: Font.Bold
                    }
                    Flow {
                        width: parent.width
                        spacing: Theme.sp.xs * card.s

                        Repeater {
                            model: group.modelData.items

                            Choice {
                                required property var modelData
                                glyph: group.modelData.glyph
                                label: modelData.text
                                detail: modelData.detail
                                onClicked: card.picked(modelData.pick)
                                onHoveredChanged: if (modelData.screen) card.pointed(hovered ? modelData.screen : "")
                            }
                        }
                    }
                }
            }
        }
    }

    WheelScroller {
        anchors.fill: body
        enabled: body.contentHeight > body.height
        flick: body
        s: card.s
    }
}
