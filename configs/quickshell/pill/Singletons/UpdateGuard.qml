pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Runs update-guard.py once at startup and after every pacman transaction, so a system update that breaks the
 * desktop is announced while this instance, which still holds the old libraries, is there to say it.
 */
Singleton {
    id: root

    /** Reading this from the shell creates the singleton, which is lazy otherwise. */
    readonly property bool watching: true
    readonly property string script: Quickshell.env("HOME") + "/.config/hypr/scripts/update-guard.py"

    /** From the last check: [{ id, title, detail, fix }], fix being the rebuild job's key or empty. */
    property var problems: []
    property real checkedAt: 0
    readonly property bool checking: checkProc.running

    function check() {
        checkProc.running = true;
    }

    /** Detached: the Quickshell rebuild restarts this shell and still has to report back. */
    function fix(key) {
        Quickshell.execDetached(["python3", script, "fix", key]);
    }

    Process {
        id: checkProc
        command: ["python3", root.script, "check"]
    }

    FileView {
        path: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/pillbase/update-guard.json"
        watchChanges: true
        printErrors: false
        onLoaded: {
            try {
                const d = JSON.parse(text());
                root.problems = d.problems || [];
                root.checkedAt = (d.at || 0) * 1000;
            } catch (e) {}
        }
        onFileChanged: reload()
    }

    /** pdeathsig: a crashed shell must not leave its watcher behind. */
    Process {
        running: true
        command: ["sh", "-c", "[ -f /var/log/pacman.log ] && exec setpriv --pdeathsig TERM tail -n0 -F /var/log/pacman.log 2>/dev/null"]
        stdout: SplitParser {
            onRead: (line) => {
                if (line.indexOf("[ALPM] transaction completed") >= 0)
                    settle.restart();
            }
        }
    }

    /** Also the startup check, late enough for the notification server to be up. An AUR helper's transactions share one. */
    Timer {
        id: settle
        interval: 5000
        running: true
        onTriggered: Quickshell.execDetached(["python3", root.script, "after"])
    }
}
