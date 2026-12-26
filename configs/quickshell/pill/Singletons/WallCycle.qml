pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Wallpaper cycling (burn-in care, and variety): every Flags.wallCycleMinutes, a random wallpaper from the pool the user
 * picked in Settings > Desktop > Wallpaper cycling. "each" gives every monitor its own pick, "same" puts one on all.
 * A pick never repeats what that monitor already shows, and two monitors get different ones when the pool allows.
 * Applies through wallpaper.sh, one monitor at a time (it blocks for the transition), so it shares the strip's
 * transition, map, live-wallpaper sync and palette update.
 */
Singleton {
    id: root

    readonly property string setScript: Quickshell.env("HOME") + "/.config/hypr/scripts/wallpaper.sh"
    readonly property string mapFile: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/pillbase-wallpaper-map"

    /** Pool entries that still exist in the wallpaper list (a deleted file or unsubscribed item drops out). */
    readonly property var pool: {
        const chosen = Flags.wallCyclePool || [];
        const known = {};
        for (const e of Walls.entries)
            known[e.path] = true;
        return chosen.filter(p => known[p]);
    }
    readonly property int poolSize: pool.length
    readonly property bool canCycle: poolSize >= 1

    /** output name -> path, from wallpaper.sh's map */
    property var current: ({})

    FileView {
        id: map
        path: root.mapFile
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            const out = {};
            for (const line of map.text().split("\n")) {
                const tab = line.indexOf("\t");
                if (tab > 0)
                    out[line.substring(0, tab)] = line.substring(tab + 1);
            }
            root.current = out;
        }
    }

    function inPool(path) {
        return (Flags.wallCyclePool || []).indexOf(path) >= 0;
    }

    function setInPool(path, on) {
        const list = (Flags.wallCyclePool || []).filter(p => p !== path);
        if (on)
            list.push(path);
        Flags.wallCyclePool = list;
    }

    function setPool(paths) {
        Flags.wallCyclePool = paths.slice();
    }

    function pickFrom(candidates) {
        return candidates[Math.floor(Math.random() * candidates.length)];
    }

    /** Applies the next round now and restarts the wait. */
    function next() {
        if (!canCycle)
            return;
        // restart () on a stopped timer would set running and break its binding
        if (timer.running)
            timer.restart();
        const screens = Quickshell.screens.map(sc => sc.name);
        if (Flags.wallCycleMode === "same" || screens.length <= 1) {
            const shown = Object.values(current);
            const fresh = pool.filter(p => shown.indexOf(p) < 0);
            queue = [{ path: pickFrom(fresh.length > 0 ? fresh : pool), output: "" }];
        } else {
            const used = [];
            const jobs = [];
            for (const name of screens) {
                // not what this monitor shows, not what another monitor just got; relax when the pool is small
                let options = pool.filter(p => p !== current[name] && used.indexOf(p) < 0);
                if (options.length === 0)
                    options = pool.filter(p => p !== current[name]);
                if (options.length === 0)
                    continue;
                const pick = pickFrom(options);
                used.push(pick);
                jobs.push({ path: pick, output: name });
            }
            queue = jobs;
        }
        runQueue();
    }

    property var queue: []

    function runQueue() {
        if (proc.running || queue.length === 0)
            return;
        const job = queue[0];
        queue = queue.slice(1);
        proc.command = job.output.length > 0
            ? ["bash", root.setScript, "set", job.path, job.output]
            : ["bash", root.setScript, "set", job.path];
        proc.running = true;
    }

    Process {
        id: proc
        onExited: root.runQueue()
    }

    Timer {
        id: timer
        interval: Math.max(1, Flags.wallCycleMinutes) * 60 * 1000
        repeat: true
        running: Flags.wallCycle && root.canCycle
        onTriggered: root.next()
    }
}
