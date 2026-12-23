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

    /** Auto-hide is on for this output: the master switch is on and the output is not in Flags.pillHideSkip. */
    function hidesOn(name) {
        return Flags.pillAutoHide && Flags.pillHideSkip.indexOf(name) < 0;
    }
    /** Some connected pill hides: what lights the hover icon. */
    readonly property bool anyHide: Flags.pillAutoHide && names.some(n => Flags.pillHideSkip.indexOf(n) < 0)

    /**
     * One pill on or off. Turning one on while the master is off hides only that one; turning the last one off turns the master off and clears the list.
     */
    function setHide(name, on) {
        if (on) {
            if (!Flags.pillAutoHide) {
                Flags.pillHideSkip = names.filter(n => n !== name);
                Flags.pillAutoHide = true;
            } else {
                Flags.pillHideSkip = Flags.pillHideSkip.filter(n => n !== name);
            }
            return;
        }
        const skip = Flags.pillHideSkip.indexOf(name) < 0 ? Flags.pillHideSkip.concat([name]) : Flags.pillHideSkip;
        if (names.every(n => skip.indexOf(n) >= 0)) {
            Flags.pillAutoHide = false;
            Flags.pillHideSkip = [];
        } else {
            Flags.pillHideSkip = skip;
        }
    }

    /** Master on or off, keeping the per-pill picks; if they would hide nothing, on means every pill. */
    function setAllHide(on) {
        if (on && names.every(n => Flags.pillHideSkip.indexOf(n) >= 0))
            Flags.pillHideSkip = [];
        Flags.pillAutoHide = on;
    }
    function toggleHide() {
        setAllHide(!anyHide);
    }

    /** One-time move of the old single "Hide on" pick into the skip list. */
    function migrateHideOn() {
        if (Flags.pillHideOn.length === 0 || names.length === 0)
            return;
        Flags.pillHideSkip = names.filter(n => n !== Flags.pillHideOn);
        Flags.pillHideOn = "";
    }
    onNamesChanged: migrateHideOn()
    Component.onCompleted: migrateHideOn()
}
