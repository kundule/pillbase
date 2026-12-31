import QtQuick
import ".."
import "../Singletons"
import "../lib/keychord.js" as Chord
import "PageKeybindsNames.js" as Names
import "app.js" as App

/** Shows the key held for the pill (HoldKey); a click listens for another: a lone modifier counts once it is let go, so combos work too. */
Rectangle {
    id: root

    property real s: App.shell ? App.shell.s : 1
    property bool listening: false
    property string error: ""
    /** The modifier that went down alone and may turn out to be the choice. */
    property string lone: ""

    function listen() {
        error = "";
        lone = "";
        listening = true;
        forceActiveFocus();
    }

    function choose(combo) {
        const other = HoldKey.taken(combo);
        if (other) {
            error = Chord.pretty(combo) + " already runs " + Names.label(other);
            return;
        }
        listening = false;
        error = "";
        HoldKey.set(combo);
    }

    /** The window hands over the mouse's side buttons while this listens. Qt counts them in bits from Back on, Hyprland by number. */
    function takeSide(button, modifiers) {
        lone = "";
        choose(Chord.modNames(modifiers).concat(["mouse:" + (275 + Math.round(Math.log2(button / Qt.BackButton)))]).join(" + "));
    }

    onListeningChanged: {
        if (!App.shell)
            return;
        if (listening)
            App.shell.sideTaker = root;
        else if (App.shell.sideTaker === root)
            App.shell.sideTaker = null;
    }

    implicitWidth: Math.max(150 * s, text.implicitWidth + 24 * s)
    implicitHeight: 30 * s
    radius: 8 * s
    color: Theme.tileBg
    border.width: 1
    border.color: listening ? Qt.alpha(Theme.vermLit, 0.7) : activeFocus ? Qt.alpha(Theme.vermLit, 0.45) : area.containsMouse ? Theme.vermDim : Theme.border
    activeFocusOnTab: true

    onActiveFocusChanged: if (!activeFocus) {
        listening = false;
        error = "";
    }

    Keys.onPressed: (e) => {
        if (!listening) {
            if (e.key === Qt.Key_Space || e.key === Qt.Key_Return || e.key === Qt.Key_Enter) {
                listen();
                e.accepted = true;
            }
            return;
        }
        e.accepted = true;
        if (e.isAutoRepeat)
            return;
        error = "";
        if (e.key === Qt.Key_Escape) {
            listening = false;
            return;
        }
        const mod = Chord.loneModifier(e.key, e.nativeScanCode);
        if (mod !== null) {
            // a second modifier: neither is alone any more
            lone = lone.length > 0 ? "" : mod;
            return;
        }
        lone = "";
        const got = Chord.holdChord(e.key, e.modifiers, e.nativeScanCode);
        if (got.error)
            error = got.error;
        else
            choose(got.combo);
    }
    Keys.onReleased: (e) => {
        if (!listening || e.isAutoRepeat)
            return;
        e.accepted = true;
        const mod = Chord.loneModifier(e.key, e.nativeScanCode);
        if (mod !== null && mod === lone)
            choose(mod);
        lone = "";
    }

    Connections {
        target: HoldKey
        function onSaved() {
            App.toast("Hold " + HoldKey.label + " for the pill");
        }
        function onFailed() {
            App.toast("Could not write binds.lua", "error");
        }
    }

    Text {
        id: text
        anchors.centerIn: parent
        text: root.listening ? "Press a key…" : HoldKey.combo.length > 0 ? HoldKey.label : "Set key"
        color: root.listening || HoldKey.combo.length === 0 ? Theme.subtle : Theme.cream
        font.family: Theme.font
        font.pixelSize: 12.5 * root.s
        font.weight: Font.Medium
    }

    MouseArea {
        id: area
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.listen()
    }
}
