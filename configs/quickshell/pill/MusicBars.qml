pragma ComponentBehavior: Bound

import QtQuick
import "Singletons"

/**
 * Rest-pill spectrum in the clock-glyph slot; heights chase cava with a short ease so they never strobe.
 */
Row {
    id: root

    property real s: 1
    property real span: 18

    /** False while the pill it sits in is hidden. Cava runs only while some bars are on screen, even flat ones: they rise once it hears music. */
    property bool onScreen: true
    readonly property bool wantsCava: onScreen && Flags.musicViz
    property bool counted: false
    function syncCount() {
        if (wantsCava !== counted) {
            Cava.viewers += wantsCava ? 1 : -1;
            counted = wantsCava;
        }
    }
    onWantsCavaChanged: syncCount()
    Component.onCompleted: syncCount()
    Component.onDestruction: if (counted) Cava.viewers--

    height: span * s
    spacing: 1.2 * s

    Repeater {
        model: Cava.bars

        Rectangle {
            required property int index

            width: 1.8 * root.s
            radius: width / 2
            anchors.bottom: parent.bottom
            height: Math.max(2 * root.s, (Cava.levels[index] || 0) * root.span * root.s)

            gradient: Gradient {
                GradientStop { position: 0.0; color: Theme.flameGlow }
                GradientStop { position: 1.0; color: Theme.vermLit }
            }

            Behavior on height {
                NumberAnimation { duration: Motion.fast; easing.type: Easing.OutQuad }
            }
        }
    }
}
