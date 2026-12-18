pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower

/**
 * Laptop power profile (saver, balanced, performance) through power-profiles-daemon, plus the optional drop to saver on unplug.
 * `current` and `set()` speak in "saver" / "balanced" / "performance" so the surface and Flags never handle the enum.
 */
Singleton {
    id: root

    /** power-profiles-daemon answers on the bus; false hides the row instead of showing a switch that does nothing. */
    property bool available: false

    readonly property string current: PowerProfiles.profile === PowerProfile.PowerSaver ? "saver"
        : (PowerProfiles.profile === PowerProfile.Performance ? "performance" : "balanced")
    readonly property bool hasPerformance: PowerProfiles.hasPerformanceProfile
    /** "lap" or "heat" while the firmware holds performance back, else "". */
    readonly property string degraded: PowerProfiles.degradationReason === PerformanceDegradationReason.LapDetected ? "lap"
        : (PowerProfiles.degradationReason === PerformanceDegradationReason.HighTemperature ? "heat" : "")

    function toEnum(name) {
        return name === "saver" ? PowerProfile.PowerSaver
            : (name === "performance" ? PowerProfile.Performance : PowerProfile.Balanced);
    }

    function set(name) {
        if (!root.available || name === root.current)
            return;
        if (name === "performance" && !root.hasPerformance)
            return;
        PowerProfiles.profile = root.toEnum(name);
        /** A pick by hand while unplugged means the user wants that, so plugging back in should not undo it. */
        if (UPower.onBattery)
            Flags.powerPrevProfile = "";
    }

    /**
     * Unplug: remember the profile and drop to saver. Plug back in: restore it, but only if we were the ones who switched
     * and nobody picked something else meanwhile. Runs on the edge only, so a restart on battery leaves the profile alone.
     */
    property bool lastOnBattery: false
    property bool primed: false

    function onPowerSource() {
        const onBat = UPower.onBattery;
        if (!root.primed) {
            root.primed = true;
            root.lastOnBattery = onBat;
            return;
        }
        if (onBat === root.lastOnBattery)
            return;
        root.lastOnBattery = onBat;
        if (!root.available || !Flags.powerAutoSaver)
            return;
        if (onBat) {
            if (root.current === "saver")
                return;
            Flags.powerPrevProfile = root.current;
            PowerProfiles.profile = PowerProfile.PowerSaver;
        } else {
            const prev = Flags.powerPrevProfile;
            Flags.powerPrevProfile = "";
            if (prev.length > 0 && root.current === "saver")
                PowerProfiles.profile = root.toEnum(prev);
        }
    }

    Connections {
        target: UPower
        function onOnBatteryChanged() { root.onPowerSource(); }
    }

    /** UPower settles a moment after start; prime from that settled value rather than the default. */
    Timer {
        interval: 1500
        running: true
        onTriggered: root.onPowerSource()
    }

    Process {
        running: true
        command: ["sh", "-c", "busctl --system --no-pager status net.hadess.PowerProfiles >/dev/null 2>&1 || busctl --system --no-pager status org.freedesktop.UPower.PowerProfiles >/dev/null 2>&1 || command -v powerprofilesctl >/dev/null"]
        onExited: (code) => root.available = code === 0
    }
}
