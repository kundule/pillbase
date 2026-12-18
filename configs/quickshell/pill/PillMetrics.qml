import QtQuick
import "Singletons"

/**
 * Pill shape numbers from the shape flags, shared by the pill and its settings preview; hover height and open corners keep today's 58/38 and 22/18 ratios.
 */
QtObject {
    property real s: 1
    property string monName: ""
    readonly property bool alt: Screens.isAlt(monName)

    readonly property real baseH: Math.max(24, Math.min(64, alt && Flags.pillHeight2 >= 0 ? Flags.pillHeight2 : Flags.pillHeight))
    readonly property real restH: baseH * s
    readonly property real hoverH: restH * 58 / 38
    readonly property real restW: Math.max(0, alt && Flags.idleWidth2 >= 0 ? Flags.idleWidth2 : Flags.idleWidth) * s
    readonly property real restPad: 18 * s
    readonly property real hoverPad: 20 * s
    readonly property real restCorner: Math.max(0, Math.min(alt && Flags.pillRounding2 >= 0 ? Flags.pillRounding2 : Flags.pillRounding, baseH / 2)) * s
    readonly property real openCorner: restCorner * 22 / 18

    function restWidth(rowW) {
        return Math.max(restW, rowW + 2 * restPad);
    }

    function hoverWidth(rowW) {
        return rowW + 2 * hoverPad;
    }
}
