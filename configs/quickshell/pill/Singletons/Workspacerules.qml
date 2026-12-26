pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

/**
 * Workspace to monitor map from `hyprctl workspacerules`, so the dots show every workspace monitors.lua assigns before it is visited.
 */
Singleton {
    id: root

    property var byMonitor: ({})

    /** The numbered workspaces of one monitor in order: the ones ruled to it, the live ones and the active one. */
    function idsOn(monitor, activeId) {
        const out = (byMonitor[monitor] || []).slice();
        Hyprland.workspaces.values.forEach(w => {
            if (w.monitor && w.monitor.name === monitor)
                out.push(w.id);
        });
        out.push(activeId);
        return out.filter((id, i) => id >= 1 && out.indexOf(id) === i).sort((a, b) => a - b);
    }

    function refresh() {
        proc.running = true;
    }

    Process {
        id: proc
        command: ["hyprctl", "workspacerules", "-j"]
        stdout: StdioCollector {
            onStreamFinished: {
                var map = {};
                try {
                    var rules = JSON.parse(this.text);
                    for (var i = 0; i < rules.length; i++) {
                        var ws = parseInt(rules[i].workspaceString);
                        var mon = rules[i].monitor;
                        if (!mon || isNaN(ws))
                            continue;
                        if (!map[mon])
                            map[mon] = [];
                        map[mon].push(ws);
                    }
                } catch (e) {
                    return;
                }
                for (var k in map)
                    map[k].sort(function (a, b) { return a - b; });
                root.byMonitor = map;
            }
        }
    }

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event.name === "configreloaded")
                root.refresh();
        }
    }

    Component.onCompleted: refresh()
}
