pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Hyprland

/**
 * Which connected screen is the main one. Every other screen is "second" and uses the pill's second-monitor settings
 * (uiScale2, pillHeight2, ...). Main is Flags.mainScreen while that screen is connected, else Hyprland's lowest monitor id.
 */
Singleton {
    id: root

    readonly property var names: Quickshell.screens.map(sc => sc.name)
    readonly property bool hasSecond: names.length > 1
    readonly property string main: {
        if (Flags.mainScreen.length > 0 && names.indexOf(Flags.mainScreen) >= 0)
            return Flags.mainScreen;
        const mons = Hyprland.monitors.values.filter(m => names.indexOf(m.name) >= 0).sort((a, b) => a.id - b.id);
        return mons.length > 0 ? mons[0].name : (names.length > 0 ? names[0] : "");
    }
    /** The screens that use the second-monitor settings. */
    readonly property var others: names.filter(n => n !== main)

    function isAlt(name) {
        return hasSecond && !!name && name !== main;
    }
}
