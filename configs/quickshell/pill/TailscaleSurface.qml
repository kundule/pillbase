pragma ComponentBehavior: Bound

import QtQuick
import "Singletons"

/**
 * TAILSCALE surface: the connection switch, the current exit node, and a searchable list of exit-node cities.
 */
PillSurface {
    id: root

    mTop: Theme.inset.top
    mLeft: Theme.inset.side
    mRight: Theme.inset.side
    mBottom: Theme.inset.bottom

    property string query: ""
    property bool searching: false
    holdsFocus: searching

    readonly property var rows: filtered(Tailscale.cities, query)

    implicitHeight: col.implicitHeight

    function filtered(all, q) {
        var needle = String(q).trim().toLowerCase();
        if (needle.length === 0)
            return all;
        return all.filter(function (c) {
            return (c.city + " " + c.country + " " + c.key).toLowerCase().indexOf(needle) >= 0;
        });
    }

    /** Esc steps back out of the search before the pill closes. */
    function back() {
        if (!searching)
            return false;
        searching = false;
        query = "";
        input.text = "";
        return true;
    }

    /** This surface's share of Tailscale.watchers while it is open. */
    property bool watching: false
    function syncWatch() {
        if (active !== watching) {
            Tailscale.watchers += active ? 1 : -1;
            watching = active;
        }
    }
    Component.onCompleted: syncWatch()
    Component.onDestruction: if (watching) Tailscale.watchers--

    /** The base owns onOpenChanged, so derived surfaces hook the mirrored `active` instead. */
    onActiveChanged: {
        syncWatch();
        if (active) {
            Tailscale.refreshNodes();
        } else {
            searching = false;
            query = "";
            input.text = "";
        }
    }
    onSearchingChanged: if (searching) Qt.callLater(function () { input.forceActiveFocus(); })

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
                text: "TAILSCALE"
                color: Theme.subtle
                font.family: Theme.font
                font.pixelSize: Theme.fs.label * root.s
                font.weight: Font.DemiBold
                font.letterSpacing: Theme.labelTracking * root.s
            }

            Text {
                anchors.right: sw.left
                anchors.rightMargin: 12 * root.s
                anchors.verticalCenter: parent.verticalCenter
                visible: Tailscale.up
                text: "Send files"
                color: sendArea.containsMouse ? Theme.cream : Theme.subtle
                font.family: Theme.font
                font.pixelSize: Theme.fs.meta * root.s
                font.weight: Font.Medium

                MouseArea {
                    id: sendArea
                    anchors.fill: parent
                    anchors.margins: -5 * root.s
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.requestSurface("sendfile")
                }
            }

            Rectangle {
                id: sw
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                width: 34 * root.s
                height: 18 * root.s
                radius: height / 2
                color: Tailscale.up ? Theme.accentFill : Theme.hair

                Rectangle {
                    width: parent.height - 4 * root.s
                    height: width
                    radius: width / 2
                    anchors.verticalCenter: parent.verticalCenter
                    x: Tailscale.up ? parent.width - width - 2 * root.s : 2 * root.s
                    color: Theme.bright
                    Behavior on x { NumberAnimation { duration: Motion.fast; easing.type: Easing.OutQuad } }
                }

                MouseArea {
                    anchors.fill: parent
                    anchors.margins: -4 * root.s
                    enabled: !Tailscale.busy
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Tailscale.setUp(!Tailscale.up)
                }
            }
        }

        Rectangle {
            width: parent.width
            height: 44 * root.s
            radius: Theme.r.m * root.s
            color: Theme.frameBg
            border.width: 1
            border.color: Theme.frameBorder

            Column {
                anchors.left: parent.left
                anchors.leftMargin: 12 * root.s
                anchors.right: disable.visible ? disable.left : parent.right
                anchors.rightMargin: 8 * root.s
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2 * root.s

                Text {
                    width: parent.width
                    elide: Text.ElideRight
                    text: Tailscale.on ? Tailscale.exitLabel : (Tailscale.up ? "No exit node" : Tailscale.stateText)
                    textFormat: Text.PlainText
                    color: Tailscale.on ? Theme.onGlow : Theme.cream
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.body * root.s
                    font.weight: Font.DemiBold
                }

                Text {
                    width: parent.width
                    elide: Text.ElideRight
                    text: Tailscale.on ? "Exit node" : (Tailscale.up ? "Traffic goes direct" : "Switch on to connect")
                    color: Theme.textFaint
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * root.s
                }
            }

            Rectangle {
                id: disable
                visible: Tailscale.on
                anchors.right: parent.right
                anchors.rightMargin: 10 * root.s
                anchors.verticalCenter: parent.verticalCenter
                width: offText.implicitWidth + 18 * root.s
                height: 22 * root.s
                radius: height / 2
                color: offArea.containsMouse ? Theme.pressBg : "transparent"
                border.width: 1
                border.color: Theme.hair

                Text {
                    id: offText
                    anchors.centerIn: parent
                    text: "Turn off"
                    color: Theme.cream
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * root.s
                    font.weight: Font.Medium
                }

                MouseArea {
                    id: offArea
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: !Tailscale.busy
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Tailscale.clearExit()
                }
            }
        }

        Text {
            visible: Tailscale.error.length > 0
            width: parent.width
            wrapMode: Text.Wrap
            text: Tailscale.error
            textFormat: Text.PlainText
            color: Theme.vermLit
            font.family: Theme.font
            font.pixelSize: Theme.fs.meta * root.s
        }

        Rectangle {
            width: parent.width
            height: 30 * root.s
            radius: Theme.r.s * root.s
            color: Theme.frameBg
            border.width: 1
            border.color: root.searching ? Theme.vermLit : Theme.frameBorder

            TextInput {
                id: input
                anchors.fill: parent
                anchors.leftMargin: 10 * root.s
                anchors.rightMargin: 10 * root.s
                verticalAlignment: TextInput.AlignVCenter
                clip: true
                color: Theme.cream
                selectionColor: Theme.vermDeep
                font.family: Theme.font
                font.pixelSize: Theme.fs.body * root.s
                onTextChanged: root.query = text
            }

            Text {
                anchors.left: parent.left
                anchors.leftMargin: 10 * root.s
                anchors.verticalCenter: parent.verticalCenter
                visible: input.text.length === 0
                text: "Search country or city"
                color: Theme.textFaint
                font.family: Theme.font
                font.pixelSize: Theme.fs.body * root.s
            }

            MouseArea {
                anchors.fill: parent
                visible: !root.searching
                cursorShape: Qt.IBeamCursor
                onClicked: root.searching = true
            }
        }

        ListView {
            id: list
            width: parent.width
            height: Math.min(contentHeight, 220 * root.s)
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: root.rows
            enabled: Tailscale.up && !Tailscale.busy
            opacity: Tailscale.up ? 1 : 0.4

            delegate: Rectangle {
                id: item
                required property var modelData

                width: list.width
                height: 28 * root.s
                radius: Theme.r.s * root.s
                color: area.containsMouse ? Theme.pressBg : "transparent"

                Rectangle {
                    visible: item.modelData.active
                    anchors.left: parent.left
                    anchors.leftMargin: 6 * root.s
                    anchors.verticalCenter: parent.verticalCenter
                    width: 6 * root.s
                    height: width
                    radius: width / 2
                    color: Theme.onGlow
                }

                Text {
                    id: cityText
                    anchors.left: parent.left
                    anchors.leftMargin: 18 * root.s
                    anchors.verticalCenter: parent.verticalCenter
                    text: item.modelData.city
                    textFormat: Text.PlainText
                    color: item.modelData.active ? Theme.onGlow : Theme.cream
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.body * root.s
                    font.weight: item.modelData.active ? Font.DemiBold : Font.Medium
                }

                Text {
                    anchors.left: cityText.right
                    anchors.leftMargin: 6 * root.s
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(0, Math.min(implicitWidth, item.width - cityText.width - 62 * root.s))
                    elide: Text.ElideRight
                    text: item.modelData.country
                    textFormat: Text.PlainText
                    color: Theme.textFaint
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * root.s
                }

                Text {
                    anchors.right: parent.right
                    anchors.rightMargin: 8 * root.s
                    anchors.verticalCenter: parent.verticalCenter
                    text: item.modelData.count
                    color: Theme.faint
                    font.family: Theme.font
                    font.pixelSize: Theme.fs.meta * root.s
                    font.features: { "tnum": 1 }
                }

                MouseArea {
                    id: area
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Tailscale.setExit(item.modelData.ip)
                }
            }
        }

        Text {
            visible: root.rows.length === 0
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: !Tailscale.nodesLoaded ? "Loading exit nodes" : (root.query.length > 0 ? "No match" : "No exit nodes available")
            color: Theme.textFaint
            font.family: Theme.font
            font.pixelSize: Theme.fs.meta * root.s
        }
    }
}
