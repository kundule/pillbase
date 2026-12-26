pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io

/**
 * Pauses live wallpapers that windows hide. After any window or workspace change it reads Hyprland's clients and
 * monitors, and every monitor whose visible windows (its workspace, plus a shown special workspace) cover at least
 * `threshold` of it goes into the engine's pause file (wallpaper.sh passes it as --pause-file). The engine keeps the
 * last frame there and stops drawing, so a covered screen no longer wakes the GPU; it resumes as soon as the
 * desktop shows. Hyprland sends no event for a resize, so while something is paused the layout is checked again
 * every few seconds. Off (WallEngine "pauseCovered") empties the file.
 */
Singleton {
    id: root

    readonly property string pauseFile: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/pillbase-wallpaper-paused"
    readonly property bool enabled: WallEngine.pauseCovered
    readonly property real threshold: 0.9

    /** Monitor names paused now, as written to the file. */
    property var paused: []
    property string written: "-"

    readonly property var events: ({
        workspace: true, workspacev2: true, activespecial: true, activespecialv2: true,
        openwindow: true, closewindow: true, movewindow: true, movewindowv2: true,
        changefloatingmode: true, fullscreen: true, minimized: true,
        monitoradded: true, monitoraddedv2: true, monitorremoved: true, monitorremovedv2: true,
        moveworkspace: true, moveworkspacev2: true, destroyworkspace: true, destroyworkspacev2: true
    })

    onEnabledChanged: root.schedule()
    Component.onCompleted: root.schedule()

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (root.events[event.name])
                root.schedule();
        }
    }

    function schedule() {
        debounce.restart();
    }

    /** Lets a burst of events (a workspace switch moves several windows) settle into one check. */
    Timer {
        id: debounce
        interval: 150
        onTriggered: {
            if (!root.enabled) {
                root.write([]);
                return;
            }
            if (query.running)
                query.again = true;
            else
                query.running = true;
        }
    }

    /** Resizes and animations send no event: look again while a monitor is paused. */
    Timer {
        interval: 3000
        repeat: true
        running: root.enabled && root.paused.length > 0
        onTriggered: root.schedule()
    }

    Process {
        id: query
        property bool again: false
        command: ["sh", "-c", "printf '{\"clients\":'; hyprctl -j clients; printf ',\"monitors\":'; hyprctl -j monitors; printf '}'"]
        stdout: StdioCollector {
            onStreamFinished: {
                let j = null;
                try {
                    j = JSON.parse(text);
                } catch (e) {
                    return; // a half-written reply (Hyprland reloading): the next event tries again
                }
                root.write(root.covered(j.clients || [], j.monitors || []));
            }
        }
        onExited: {
            if (again) {
                again = false;
                running = true;
            }
        }
    }

    /** Names of the monitors whose visible windows cover at least `threshold` of their area. */
    function covered(clients, monitors) {
        const out = [];
        for (const m of monitors) {
            if (m.disabled)
                continue;
            const rot = (m.transform || 0) % 2 === 1;
            const scale = m.scale || 1;
            const mw = (rot ? m.height : m.width) / scale;
            const mh = (rot ? m.width : m.height) / scale;
            const box = [m.x, m.y, m.x + mw, m.y + mh];
            const ws = m.activeWorkspace ? m.activeWorkspace.id : null;
            const special = m.specialWorkspace && m.specialWorkspace.name ? m.specialWorkspace.id : null;
            const rects = [];
            for (const c of clients) {
                if (!c.mapped || c.hidden || !c.workspace)
                    continue;
                const id = c.workspace.id;
                if (id !== ws && (special === null || id !== special))
                    continue;
                const r = [Math.max(box[0], c.at[0]), Math.max(box[1], c.at[1]),
                    Math.min(box[2], c.at[0] + c.size[0]), Math.min(box[3], c.at[1] + c.size[1])];
                if (r[2] > r[0] && r[3] > r[1])
                    rects.push(r);
            }
            if (rects.length > 0 && root.unionArea(rects) >= root.threshold * mw * mh)
                out.push(m.name);
        }
        return out.sort();
    }

    /** Area of a union of rectangles [x1, y1, x2, y2], by slicing at every x edge. */
    function unionArea(rects) {
        const edges = {};
        for (const r of rects) {
            edges[r[0]] = r[0];
            edges[r[2]] = r[2];
        }
        const xs = Object.values(edges).sort((a, b) => a - b);
        let area = 0;
        for (let i = 0; i + 1 < xs.length; i++) {
            const x1 = xs[i], x2 = xs[i + 1];
            const spans = rects.filter(r => r[0] <= x1 && r[2] >= x2).map(r => [r[1], r[3]]).sort((a, b) => a[0] - b[0]);
            let covered = 0, start = null, end = null;
            for (const s of spans) {
                if (start === null || s[0] > end) {
                    if (start !== null)
                        covered += end - start;
                    start = s[0];
                    end = s[1];
                } else {
                    end = Math.max(end, s[1]);
                }
            }
            if (start !== null)
                covered += end - start;
            area += covered * (x2 - x1);
        }
        return area;
    }

    function write(names) {
        const text = names.length > 0 ? names.join("\n") + "\n" : "";
        root.paused = names;
        if (text === root.written)
            return;
        root.written = text;
        file.setText(text);
    }

    FileView {
        id: file
        path: root.pauseFile
        printErrors: false
        blockLoading: false
        atomicWrites: true
    }
}
