pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import "Singletons"

ShellRoot {
    id: root

    /**
     * Heartbeat for watchdog.sh, which restarts this shell when it stops beating.
     */
    FileView {
        id: heartbeat
        path: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/pillbase-lock-alive"
        printErrors: false
        blockLoading: false
    }
    Timer {
        interval: 2000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: heartbeat.setText(String(Date.now()))
    }

    readonly property string currentUser: Quickshell.env("USER") || Quickshell.env("LOGNAME") || ""

    /** Drives the pill-to-lock reveal. Kept off while the surface first mounts so the mask starts as the pill, then flipped on to grow it open; flipped back to collapse it before the session actually unlocks. */
    property bool revealed: false
    /** From the right password until the session is really unlocked. */
    property bool unlocking: false

    Auth {
        id: pamAuth
        user: root.currentUser
        onSucceeded: {
            root.unlocking = true;
            root.kickThen(1, () => {
                root.revealed = false;
                collapse.restart();
            });
        }
    }

    Timer {
        id: collapse
        interval: 720
        onTriggered: {
            sessionLock.locked = false;
            root.unlocking = false;
            Cava.enabled = false;
            Pw.text = "";
        }
    }

    /** Fires as soon as the event loop frees after the lock surfaces are built, which is the earliest the grow can start without the fresh output dropping its first frames. */
    Timer {
        id: reveal
        interval: 1
        onTriggered: root.revealed = true
    }

    /**
     * A lock request can come while already locked: the idle lock after Super+L, or a suspend. The reveal starts from the
     * picture of the desktop, so it must not play again then. One that comes during an unlock takes the unlock back.
     */
    function doLock(): void {
        if (sessionLock.locked) {
            if (root.unlocking) {
                root.unlocking = false;
                collapse.stop();
                renderKick.stop();
                renderKick.after = null;
                Pw.text = "";
                root.revealed = true;
            }
            return;
        }
        Pw.text = "";
        root.crashes = 0;
        root.revealed = false;
        sessionLock.locked = true;
        Cava.enabled = true;
        root.kickThen(2, () => reveal.restart());
    }

    /** How many locks in a row crashed or hung before this one; pillbase-locked carries it over as this number plus one. */
    property int crashes: 0

    /** Takes over from a lock that died while the session was locked: straight to the password, covered from the first frame. */
    function relock(): void {
        root.revealed = true;
        if (sessionLock.locked)
            return;
        lockedFlag.setText(String(root.crashes + 1));
        Pw.text = "";
        sessionLock.locked = true;
        Cava.enabled = true;
        root.kickThen(2, null);
    }

    /** A lock that stays up this long is healthy again, so only crashes in quick succession add up. */
    Timer {
        interval: 30000
        running: sessionLock.secure && root.crashes > 0
        onTriggered: {
            root.crashes = 0;
            lockedFlag.setText("1");
        }
    }

    /**
     * Hyprland has the last word on whether the session is still locked: the flag can be left over from an earlier login, or
     * still be empty when a lock died before it was confirmed. No clear answer is asked for again.
     */
    Process {
        id: stillLocked
        command: ["timeout", "3", "hyprctl", "locked"]
        stdout: StdioCollector {
            onStreamFinished: {
                const answer = this.text.trim();
                if (answer === "true")
                    root.relock();
                else if (answer !== "false")
                    askAgain.restart();
                else if (!sessionLock.secure)
                    lockedFlag.setText("");
            }
        }
    }
    Timer {
        id: askAgain
        interval: 2000
        onTriggered: if (!sessionLock.locked)
            stillLocked.running = true
    }

    /** Hyprland leaves the lock surface's frame callback unanswered (hyprwm/Hyprland#16105), so forced repaints run before an animation starts, never during it. */
    Timer {
        id: renderKick
        property int left: 0
        property var after: null
        interval: 80
        repeat: true
        onTriggered: {
            if (left-- > 0) {
                Quickshell.execDetached(["hyprctl", "dispatch", "hl.dsp.force_renderer_reload()"]);
                return;
            }
            stop();
            if (after)
                after();
        }
    }
    function kickThen(times: int, after: var): void {
        renderKick.left = times;
        renderKick.after = after;
        renderKick.restart();
    }

    /**
     * lock.sh just touches this file to skip the quarter second `qs ipc call` startup, and triggerPrimed gates out startup events so the daemon never locks itself on launch.
     */
    property bool triggerPrimed: false
    Timer {
        interval: 800
        running: true
        onTriggered: root.triggerPrimed = true
    }
    Timer {
        id: triggerFire
        interval: 60
        onTriggered: if (root.triggerPrimed)
            root.doLock()
    }
    /**
     * lock.sh reads this to confirm the compositor really locked; empty means unlocked. Still set at startup, it says how
     * many locks in a row died while locked. After three the next one waits for lock.sh, rather than crash for ever.
     */
    FileView {
        id: lockedFlag
        path: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/pillbase-locked"
        printErrors: false
        blockWrites: true
        property bool checked: false
        onLoadFailed: {
            if (!checked)
                stillLocked.running = true;
            checked = true;
        }
        onLoaded: {
            if (checked)
                return;
            checked = true;
            root.crashes = parseInt(text()) || 0;
            if (root.crashes > 3) {
                root.crashes = 0;
                setText("");
            } else {
                stillLocked.running = true;
            }
        }
    }
    FileView {
        path: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/pillbase-lock-trigger"
        watchChanges: true
        printErrors: false
        onLoadFailed: setText("0")
        onFileChanged: triggerFire.restart()
    }


    /** A changed file reloads this shell, and the fresh copy starts out unlocked: Quickshell would hand the desktop back without a password. */
    Binding {
        target: Quickshell
        property: "watchFiles"
        value: !sessionLock.locked
    }

    WlSessionLock {
        id: sessionLock
        locked: false
        onSecureStateChanged: lockedFlag.setText(secure ? String(root.crashes + 1) : "")

        WlSessionLockSurface {
            id: lockSurface
            color: "#160f0a"

            LockSurface {
                anchors.fill: parent
                s: lockSurface.screen ? lockSurface.screen.height / 1080 : 1
                screenName: lockSurface.screen ? lockSurface.screen.name : ""
                auth: pamAuth
                active: root.revealed
            }
        }
    }

    IpcHandler {
        target: "lock"
        function lock(): void {
            root.doLock();
        }
    }
}
