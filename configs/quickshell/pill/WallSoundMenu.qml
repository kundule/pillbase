pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import "Singletons"

/** The wallpaper picker's sound list: a switch for each screen with a live wallpaper, and one for all of them. */
Item {
    id: menu

    property real s: 1
    property bool open: false
    /** Row the arrow keys are on, -1 until one is pressed */
    property int row: -1
    onOpenChanged: row = -1

    readonly property var walls: WallSound.live
    readonly property real rowH: 26 * s

    /** The first row is the switch for all; the others wait for it. */
    function flip(i) {
        if (i === 0)
            WallEngine.toggleSound();
        else if (WallEngine.sound && i <= walls.length)
            WallEngine.setMutedOn(walls[i - 1].path, walls[i - 1].output, !WallEngine.mutedOn(walls[i - 1].path, walls[i - 1].output));
    }

    function handleKey(e) {
        if (e.key === Qt.Key_Up || e.key === Qt.Key_Down) {
            const n = walls.length + 1;
            row = row < 0 ? (e.key === Qt.Key_Down ? 0 : n - 1) : (row + (e.key === Qt.Key_Down ? 1 : n - 1)) % n;
            list.positionViewAtIndex(row, ListView.Contain);
        } else if (e.key === Qt.Key_Return || e.key === Qt.Key_Enter || e.key === Qt.Key_Space) {
            if (row >= 0 && !e.isAutoRepeat)
                flip(row);
        } else {
            return false;
        }
        return true;
    }

    visible: opacity > 0.01
    enabled: open
    opacity: open ? 1 : 0
    scale: open || Motion.calm ? 1 : 0.97
    transformOrigin: Item.Top
    Behavior on opacity { NumberAnimation { duration: menu.open ? 180 : 100; easing.type: Easing.OutCubic } }
    Behavior on scale { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
    width: 350 * s
    height: panel.height

    /** The halo lives on a textless backing rect; a layer over the labels would rasterise and soften them. */
    Rectangle {
        anchors.fill: panel
        radius: panel.radius
        color: Theme.cardBot
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: Theme.shadow
            shadowBlur: 0.6
            shadowVerticalOffset: 4 * menu.s
        }
    }

    Rectangle {
        id: panel
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: Math.min((menu.walls.length + 1) * menu.rowH + 4 * menu.s, 125 * menu.s)
        clip: true
        radius: Theme.r.m * menu.s
        gradient: Gradient {
            GradientStop { position: 0.0; color: Theme.cardTop }
            GradientStop { position: 1.0; color: Theme.cardBot }
        }
        border.width: 1
        border.color: Theme.frameBorder

        /** Between the rows a click does nothing, rather than reach the pictures below. */
        MouseArea { anchors.fill: parent }

        ListView {
            id: list
            anchors.fill: parent
            anchors.margins: 2 * menu.s
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: menu.walls.length + 1

            delegate: Rectangle {
                id: line
                required property int index
                readonly property var wall: index > 0 ? menu.walls[index - 1] ?? null : null
                readonly property bool usable: index === 0 || WallEngine.sound
                readonly property bool on: index === 0 ? WallEngine.sound
                    : WallEngine.sound && !!wall && !WallEngine.mutedOn(wall.path, wall.output)
                readonly property string waiting: wall && on ? WallSound.waitText(wall.output) : ""

                width: ListView.view.width
                height: menu.rowH
                radius: Theme.r.s * menu.s
                color: usable && (area.containsMouse || menu.row === index) ? Theme.frameBg : "transparent"
                Behavior on color { ColorAnimation { duration: 100; easing.type: Easing.OutCubic } }

                MouseArea {
                    id: area
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: line.usable
                    cursorShape: Qt.PointingHandCursor
                    onClicked: menu.flip(line.index)
                }

                Text {
                    id: name
                    anchors.left: parent.left
                    anchors.leftMargin: Theme.sp.s * menu.s
                    anchors.verticalCenter: parent.verticalCenter
                    text: line.wall ? line.wall.output : "All wallpapers"
                    textFormat: Text.PlainText
                    color: line.on ? Theme.cream : Theme.subtle
                    opacity: line.usable ? 1 : 0.5
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * menu.s
                    font.weight: Font.DemiBold
                }

                Text {
                    anchors.left: name.right
                    anchors.leftMargin: Theme.sp.s * menu.s
                    anchors.right: wait.left
                    anchors.rightMargin: Theme.sp.s * menu.s
                    anchors.verticalCenter: parent.verticalCenter
                    text: line.wall ? WallEngine.titleFor(line.wall.path) : ""
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.subtle
                    opacity: line.usable ? 1 : 0.5
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * menu.s
                }

                Text {
                    id: wait
                    anchors.right: knob.left
                    anchors.rightMargin: Theme.sp.s * menu.s
                    anchors.verticalCenter: parent.verticalCenter
                    text: line.waiting
                    textFormat: Text.PlainText
                    color: Theme.textFaint
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * menu.s
                }

                LinkToggle {
                    id: knob
                    objectName: "wall-sound-" + line.index
                    anchors.right: parent.right
                    anchors.rightMargin: Theme.sp.s * menu.s
                    anchors.verticalCenter: parent.verticalCenter
                    s: menu.s
                    on: line.on
                    enabled: line.usable
                    opacity: line.usable ? 1 : 0.5
                    onToggled: menu.flip(line.index)
                }
            }
        }
    }
}
