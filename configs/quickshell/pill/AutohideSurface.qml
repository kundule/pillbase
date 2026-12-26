pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Hyprland
import "Singletons"

/**
 * AUTO-HIDE surface: a master switch, then one switch per connected monitor so each pill can hide on its own.
 */
PillSurface {
    id: root

    mTop: Theme.inset.top
    mLeft: Theme.inset.side
    mRight: Theme.inset.side
    mBottom: Theme.inset.bottom

    implicitHeight: col.implicitHeight

    /** Monitor model text from Hyprland, e.g. "LG ULTRAGEAR", for the line under the output name. */
    function modelOf(name) {
        const m = Hyprland.monitors.values.find(x => x.name === name);
        const o = m ? m.lastIpcObject : null;
        return o && o.model ? String(o.model) : "";
    }

    component Switch: Rectangle {
        id: sw
        property bool on: false
        signal flipped()

        width: 34 * root.s
        height: 18 * root.s
        radius: height / 2
        color: on ? Theme.accentFill : Theme.hair

        Rectangle {
            width: parent.height - 4 * root.s
            height: width
            radius: width / 2
            anchors.verticalCenter: parent.verticalCenter
            x: sw.on ? parent.width - width - 2 * root.s : 2 * root.s
            color: Theme.bright
            Behavior on x { NumberAnimation { duration: Motion.fast; easing.type: Easing.OutQuad } }
        }

        MouseArea {
            anchors.fill: parent
            anchors.margins: -4 * root.s
            cursorShape: Qt.PointingHandCursor
            onClicked: sw.flipped()
        }
    }

    Column {
        id: col
        width: root.width
        spacing: Theme.sp.s * root.s

        Item {
            width: parent.width
            height: 22 * root.s

            Text {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: "AUTO-HIDE"
                color: Theme.subtle
                font.family: Theme.font
                font.pixelSize: Theme.fs.label * root.s
                font.weight: Font.DemiBold
                font.letterSpacing: Theme.labelTracking * root.s
            }

            Switch {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                on: Screens.anyHide
                onFlipped: Screens.setAllHide(!on)
            }
        }

        Repeater {
            model: Screens.names

            Rectangle {
                id: mon
                required property string modelData
                readonly property bool hides: Flags.pillAutoHide && Flags.pillHideSkip.indexOf(modelData) < 0
                readonly property string monModel: root.modelOf(modelData)

                width: col.width
                height: 44 * root.s
                radius: Theme.r.m * root.s
                color: area.containsMouse ? Theme.pressBg : Theme.frameBg
                border.width: 1
                border.color: Theme.frameBorder

                MouseArea {
                    id: area
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Screens.setHide(mon.modelData, !mon.hides)
                }

                Column {
                    anchors.left: parent.left
                    anchors.leftMargin: 12 * root.s
                    anchors.right: monSw.left
                    anchors.rightMargin: 8 * root.s
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2 * root.s

                    Text {
                        width: parent.width
                        elide: Text.ElideRight
                        text: mon.modelData + (mon.modelData === Screens.main ? "  ·  main" : "")
                            + (mon.modelData === root.screenName ? "  ·  this one" : "")
                        color: mon.hides ? Theme.onGlow : Theme.cream
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.body * root.s
                        font.weight: Font.DemiBold
                    }

                    Text {
                        width: parent.width
                        elide: Text.ElideRight
                        text: (mon.hides ? "Hides when idle" : "Always showing") + (mon.monModel.length > 0 ? "  ·  " + mon.monModel : "")
                        textFormat: Text.PlainText
                        color: Theme.textFaint
                        font.family: Theme.font
                        font.pixelSize: Theme.fs.meta * root.s
                    }
                }

                Switch {
                    id: monSw
                    anchors.right: parent.right
                    anchors.rightMargin: 10 * root.s
                    anchors.verticalCenter: parent.verticalCenter
                    on: mon.hides
                    onFlipped: Screens.setHide(mon.modelData, !on)
                }
            }
        }
    }
}
