pragma ComponentBehavior: Bound

import QtQuick
import "Singletons"

/**
 * Rest-pill spectrum in the clock-glyph slot; cava evens the heights out and sends 60 a second. Easing them here as
 * well would redraw the pill at the screen's full rate, for as long as music plays.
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
            objectName: "musicBar"

            width: 1.8 * root.s
            radius: width / 2
            anchors.bottom: parent.bottom
            /** Still while nobody sees them: moving them would redraw a hidden pill as well. */
            height: Math.max(2 * root.s, (root.wantsCava && Cava.levels[index] || 0) * root.span * root.s)

            gradient: Gradient {
                GradientStop { position: 0.0; color: Theme.flameGlow }
                GradientStop { position: 1.0; color: Theme.vermLit }
            }
        }
    }
}
