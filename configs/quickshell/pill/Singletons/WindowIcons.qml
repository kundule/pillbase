pragma Singleton
import QtQuick
import Quickshell

/**
 * The icon for a window class: its desktop entry's (the class often differs from the icon name), else a direct theme lookup.
 */
Singleton {
    function forClass(cls) {
        if (!cls)
            return "";
        const id = cls.toLowerCase();
        const entry = DesktopEntries.applications.values.find(e => e && e.id && e.id.toLowerCase() === id && e.icon);
        return Quickshell.iconPath(entry ? entry.icon : cls, "application-x-executable");
    }
}
