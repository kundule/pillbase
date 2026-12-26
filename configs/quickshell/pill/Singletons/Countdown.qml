pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Countdowns that chime and notify at zero; the resting pill shows the one that ends first. They are kept in a file, so
 * a reminder survives a restart of the pill; one that ended meanwhile notifies as soon as the pill is back.
 */
Singleton {
    id: root

    /** [{ endsAt, total, name }], the one that ends first in front. */
    property var timers: []
    property double now: Date.now()

    readonly property bool active: timers.length > 0
    readonly property string label: active ? remaining(timers[0]) : ""

    function start(seconds, name) {
        const total = Math.max(1, Math.round(seconds));
        now = Date.now();
        keep(timers.concat([{ endsAt: now + total * 1000, total: total, name: name || "" }]));
    }

    function remove(endsAt) {
        keep(timers.filter(t => t.endsAt !== endsAt));
    }

    function cancel() {
        keep([]);
    }

    function remaining(t) {
        return fmt(Math.max(0, Math.ceil((t.endsAt - now) / 1000)));
    }

    function keep(list) {
        timers = list.slice().sort((a, b) => a.endsAt - b.endsAt);
        store.setText(JSON.stringify(timers));
    }

    function tick() {
        now = Date.now();
        const over = timers.filter(t => t.endsAt <= now);
        if (over.length === 0)
            return;
        keep(timers.filter(t => t.endsAt > now));
        Quickshell.execDetached(["pw-play", "/usr/share/sounds/freedesktop/stereo/alarm-clock-elapsed.oga"]);
        for (const t of over) {
            const mins = Math.round(t.total / 60);
            const length = mins > 0 ? mins + " min are up" : "Time is up";
            Quickshell.execDetached(["notify-send", "-a", "Pillbase", "-i", "alarm-clock", "--", t.name || "Timer done", length]);
        }
    }

    function fmt(sec) {
        const h = Math.floor(sec / 3600);
        const m = Math.floor(sec % 3600 / 60);
        const s = sec % 60;
        const ss = String(s).padStart(2, "0");
        return h > 0 ? h + ":" + String(m).padStart(2, "0") + ":" + ss : m + ":" + ss;
    }

    FileView {
        id: store
        path: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/pillbase/timers.json"
        blockLoading: true
        atomicWrites: true
        printErrors: false
    }

    Component.onCompleted: {
        try {
            const saved = JSON.parse(store.text() || "[]");
            if (Array.isArray(saved))
                timers = saved.filter(t => t && t.endsAt > 0);
        } catch (e) {}
    }

    Timer {
        interval: 500
        running: root.active
        repeat: true
        onTriggered: root.tick()
    }
}
